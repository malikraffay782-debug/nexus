import 'dart:convert';

import 'scene_model.dart';
import 'scene_tool_registry.dart';

/// Local, transport-agnostic MCP (Model Context Protocol) adapter that speaks
/// JSON-RPC 2.0 over plain Dart values.
///
/// The adapter is pure Dart: it never opens sockets, never touches `dart:io`,
/// and never modifies any Android app runtime behavior. It wraps
/// [SceneToolRegistry] so a client can drive the current [SceneDoc] through
/// the four standard MCP methods:
///
/// * `initialize` — protocol version, `nexus-scene-mcp` server info, and the
///   `tools` capability.
/// * `notifications/initialized` — accepted cleanly; a notification (no `id`)
///   produces no response body, per the JSON-RPC notification rule.
/// * `tools/list` — the nine strict [SceneToolRegistry.toolDefinitions]
///   schemas plus the read-only `get_scene_summary` tool.
/// * `tools/call` — validates `name`/`arguments`, executes atomically via
///   [SceneToolRegistry.execute] against the current document, and commits
///   the new document **only** when the call succeeds.
///
/// JSON-RPC error contract (all responses carry `jsonrpc: "2.0"`):
///
/// | Code | When |
/// | ---- | ---- |
/// | `-32700` | unparseable JSON text |
/// | `-32600` | not an object, wrong/missing `jsonrpc`, missing/non-string `method`, invalid `id` type, non-finite numbers or cyclic containers outside `params` |
/// | `-32601` | unknown method (requests only; notifications are never answered) |
/// | `-32602` | non-object `params`, malformed `tools/call` envelope, unknown tool, schema-invalid arguments, non-finite/cyclic data inside `params` |
/// | `-32603` | bounded rejections (oversized message), no scene bound, or an unexpected internal failure |
///
/// Tool *execution* failures that pass schema validation (missing node, index
/// out of range, graph parent cycles, ...) are not protocol errors: they are
/// reported as an MCP tool result with `isError: true` and structured error
/// details. Every failed call leaves the bound document untouched.
class SceneMcpAdapter {
  SceneMcpAdapter({
    SceneDoc? document,
    this.maxMessageBytes = defaultMaxMessageBytes,
    this.onDocumentChanged,
    this.documentProvider,
    this.executeTool,
  }) : _document = document;

  /// JSON-RPC 2.0 parse error.
  static const int parseError = -32700;

  /// JSON-RPC 2.0 invalid request.
  static const int invalidRequest = -32600;

  /// JSON-RPC 2.0 method not found.
  static const int methodNotFound = -32601;

  /// JSON-RPC 2.0 invalid params.
  static const int invalidParams = -32602;

  /// JSON-RPC 2.0 internal error / bounded rejection.
  static const int internalError = -32603;

  static const String jsonrpcVersion = '2.0';

  /// Version returned when the client does not request a supported one.
  static const String defaultProtocolVersion = '2025-06-18';

  /// Protocol versions this adapter answers with verbatim.
  static const List<String> supportedProtocolVersions = <String>[
    '2024-11-05',
    '2025-03-26',
    '2025-06-18',
  ];

  static const String serverName = 'nexus-scene-mcp';
  static const String serverVersion = '0.1.0';

  /// Name of the adapter-provided read-only summary tool.
  static const String summaryToolName = 'get_scene_summary';

  /// Inbound messages are bounded before parsing; deep `params` payloads are
  /// bounded again during the envelope scan so no request can exhaust the
  /// stack or memory.
  static const int defaultMaxMessageBytes = 1024 * 1024;
  static const int _maxNestingDepth = 128;

  /// Maximum accepted encoded size of one inbound message.
  final int maxMessageBytes;

  /// Fired after a successful mutating `tools/call` with the new document.
  /// Never fired for failed calls or read-only summaries.
  final void Function(SceneDoc document)? onDocumentChanged;

  /// Optional live binding; mutations must be committed atomically by this callback.
  final SceneDoc? Function()? documentProvider;
  final Map<String, Object?> Function(String, Map<String, Object?>)?
      executeTool;

  SceneDoc? _document;

  /// The scene the adapter currently edits, or null when none is bound.
  SceneDoc? get document =>
      documentProvider != null ? documentProvider!() : _document;

  /// Rebind the scene (for example when the editor loads a new file).
  void setDocument(SceneDoc? document) {
    _document = document;
  }

  /// Read-only summary tool definition. It is deliberately not registered in
  /// [SceneToolRegistry], whose nine tools stay exactly as published.
  static const Map<String, Object?> summaryToolDefinition = <String, Object?>{
    'name': summaryToolName,
    'description':
        'Read-only summary of the current scene: name, size, node count, and node ids. Never modifies the scene.',
    'inputSchema': <String, Object?>{
      'type': 'object',
      'additionalProperties': false,
      'properties': <String, Object?>{},
    },
  };

  /// Full MCP tool list: the nine strict registry tools in their published
  /// order, followed by [summaryToolName].
  static List<Map<String, Object?>> get toolDefinitions =>
      <Map<String, Object?>>[
        ...SceneToolRegistry.toolDefinitions,
        summaryToolDefinition,
      ];

  // ---------------------------------------------------------------------
  // Public entry points.
  // ---------------------------------------------------------------------

  /// Process one newline-delimited message. Blank/whitespace-only lines are
  /// skipped (no response). Returns the encoded response, or null when the
  /// line produces no response (blank line or notification).
  String? handleLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return null;
    return handleRaw(trimmed);
  }

  /// Parse and handle one raw JSON text message. Returns the encoded JSON-RPC
  /// response, or null for a valid notification. Never throws: parse failures
  /// become `-32700` and oversized messages become `-32603`.
  String? handleRaw(String raw) {
    // `length` counts UTF-16 code units and is always <= the UTF-8 byte
    // length, so the cheap check can skip encoding obviously huge inputs.
    final size =
        raw.length > maxMessageBytes ? raw.length : utf8.encode(raw).length;
    if (size > maxMessageBytes) {
      return _encode(_error(
        null,
        internalError,
        'message exceeds maxMessageBytes ($maxMessageBytes)',
        code: 'message_too_large',
      ));
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      return _encode(_error(
        null,
        parseError,
        'parse error: ${error.message}',
        code: 'parse_error',
      ));
    } catch (error) {
      // Defensive: pathological inputs (e.g. extreme nesting) must still be
      // answered instead of thrown at the caller.
      return _encode(_error(
        null,
        internalError,
        'parse failure: $error',
        code: 'parse_error',
      ));
    }
    return _encode(handle(decoded));
  }

  /// Handle an already-decoded JSON-RPC request. Returns the response object,
  /// or null when the request is a valid JSON-RPC notification (no `id`), for
  /// which the specification forbids a reply. Never throws.
  Map<String, Object?>? handle(Object? request) {
    try {
      return _handle(request);
    } catch (error) {
      return _error(
        null,
        internalError,
        'internal error: $error',
        code: 'internal_error',
      );
    }
  }

  // ---------------------------------------------------------------------
  // Envelope validation and dispatch.
  // ---------------------------------------------------------------------

  Map<String, Object?>? _handle(Object? request) {
    if (request is! Map) {
      return _error(
          null, invalidRequest, 'invalid request: expected a JSON object',
          code: 'invalid_request');
    }
    if (request.keys.any((key) => key is! String)) {
      return _error(
          null, invalidRequest, 'invalid request: members must be strings',
          code: 'invalid_request');
    }
    if (request['jsonrpc'] != jsonrpcVersion) {
      return _error(null, invalidRequest,
          'invalid request: jsonrpc must be "$jsonrpcVersion"',
          code: 'invalid_request');
    }
    final Object? method = request['method'];
    if (method is! String) {
      return _error(
          null, invalidRequest, 'invalid request: method must be a string',
          code: 'invalid_request');
    }
    final hasId = request.containsKey('id');
    final id = hasId ? request['id'] : null;
    if (hasId && !_isValidId(id)) {
      return _error(null, invalidRequest,
          'invalid request: id must be a string, a finite number, or null',
          code: 'invalid_request');
    }
    if (!hasId) {
      // Valid notification: process nothing, answer nothing. Envelope
      // failures above still answer, matching the JSON-RPC invalid-request
      // examples; a well-formed notification is simply dropped.
      return null;
    }
    final failure =
        _scan(request, inParams: false, depth: 0, ancestors: <Object?>[]);
    if (failure != null) {
      final (rpcCode, machineCode, message) = failure;
      // Invalid-request failures answer with a null id per JSON-RPC 2.0;
      // invalid-params failures echo the (valid) request id.
      final errorId = rpcCode == invalidRequest ? null : id;
      return _error(errorId, rpcCode, message, code: machineCode);
    }
    return _dispatch(method, request, id);
  }

  Map<String, Object?> _dispatch(String method, Map request, Object? id) {
    final Object? params = request['params'];
    switch (method) {
      case 'initialize':
        if (params != null && params is! Map) {
          return _error(
              id, invalidParams, 'initialize params must be an object',
              code: 'invalid_params');
        }
        return _result(id, _initializeResult(params));
      case 'notifications/initialized':
        // Accepted cleanly. The id-less form was already answered with no
        // body above; an id-carrying form gets an empty result object.
        return _result(id, <String, Object?>{});
      case 'tools/list':
        if (params != null && params is! Map) {
          return _error(
              id, invalidParams, 'tools/list params must be an object',
              code: 'invalid_params');
        }
        return _result(id, <String, Object?>{'tools': toolDefinitions});
      case 'tools/call':
        return _callTool(request, id);
      default:
        return _error(id, methodNotFound, 'method not found: $method',
            code: 'method_not_found');
    }
  }

  Map<String, Object?> _initializeResult(Object? params) {
    var version = defaultProtocolVersion;
    if (params is Map) {
      final requested = params['protocolVersion'];
      if (requested is String &&
          supportedProtocolVersions.contains(requested)) {
        version = requested;
      }
    }
    return <String, Object?>{
      'protocolVersion': version,
      'capabilities': <String, Object?>{
        'tools': <String, Object?>{'listChanged': false},
      },
      'serverInfo': <String, Object?>{
        'name': serverName,
        'version': serverVersion,
      },
    };
  }

  // ---------------------------------------------------------------------
  // tools/call.
  // ---------------------------------------------------------------------

  Map<String, Object?> _callTool(Map request, Object? id) {
    final Object? params = request['params'];
    if (params is! Map) {
      return _error(id, invalidParams,
          'tools/call requires an object params with name and arguments',
          code: 'invalid_params');
    }
    if (params.keys.any((key) => key is! String)) {
      return _error(
          id, invalidParams, 'tools/call params members must be strings',
          code: 'invalid_params');
    }
    for (final key in params.keys) {
      if (key != 'name' && key != 'arguments') {
        return _error(
            id, invalidParams, 'unknown tools/call params field: $key',
            code: 'invalid_params');
      }
    }
    final Object? name = params['name'];
    if (name is! String || name.isEmpty) {
      return _error(
          id, invalidParams, 'tools/call requires a non-empty string name',
          code: 'invalid_params');
    }
    final Object? rawArgs = params['arguments'];
    final Map<String, Object?> args;
    if (rawArgs == null) {
      args = const <String, Object?>{};
    } else if (rawArgs is! Map) {
      return _error(id, invalidParams, 'tools/call arguments must be an object',
          code: 'invalid_params');
    } else if (rawArgs.keys.any((key) => key is! String)) {
      return _error(
          id, invalidParams, 'tools/call arguments members must be strings',
          code: 'invalid_params');
    } else {
      args = Map<String, Object?>.from(rawArgs);
    }

    if (name == summaryToolName) return _summaryCall(id, args);

    // Request-level validation first so schema problems answer as -32602
    // even before the document state is considered.
    Map<String, Object?>? commandJson;
    try {
      commandJson = SceneToolRegistry.decode(name, args).toJson();
    } catch (error) {
      final detail = SceneToolRegistry.errorResponse(error)['error'];
      final message = detail is Map && detail['message'] is String
          ? detail['message'] as String
          : 'invalid params';
      final code = detail is Map && detail['code'] is String
          ? detail['code'] as String
          : 'invalid_arguments';
      return _error(id, invalidParams, message, code: code);
    }

    final doc = document;
    if (doc == null) {
      return _error(id, internalError, 'no scene is bound', code: 'no_scene');
    }

    final response = executeTool != null
        ? executeTool!(name, args)
        : SceneToolRegistry.execute(name, args, doc);
    if (response['ok'] != true) {
      // Document-dependent execution failure: MCP reports these inside the
      // tool result with isError: true, not as a protocol error.
      return _result(id, _toolErrorResult(response['error']));
    }
    final docJson = response['doc'];
    if (docJson is! Map) {
      return _result(
          id,
          _toolErrorResult(const <String, Object?>{
            'code': 'invalid_result',
            'message': 'successful call returned no document',
          }));
    }
    final newDoc = SceneDoc.fromJson(Map<String, dynamic>.from(docJson));
    if (executeTool == null) _document = newDoc;
    onDocumentChanged?.call(newDoc);
    return _result(id, <String, Object?>{
      'content': <Object?>[
        <String, Object?>{'type': 'text', 'text': '$name ok'},
      ],
      'isError': false,
      'structuredContent': <String, Object?>{
        'ok': true,
        'command': commandJson,
        'doc': docJson,
      },
    });
  }

  Map<String, Object?> _summaryCall(Object? id, Map<String, Object?> args) {
    if (args.isNotEmpty) {
      final key = args.keys.first;
      return _error(id, invalidParams,
          'get_scene_summary accepts no arguments (unknown field: $key)',
          code: 'invalid_arguments');
    }
    final doc = document;
    if (doc == null) {
      return _error(id, internalError, 'no scene is bound', code: 'no_scene');
    }
    final count = doc.nodes.length;
    final nodes = <Object?>[
      for (final node in doc.nodes)
        <String, Object?>{
          'id': node.id,
          'type': node.type,
          'name': node.name,
          'parentId': node.parentId,
        },
    ];
    return _result(id, <String, Object?>{
      'content': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text':
              'scene "${doc.name}" ${doc.width}x${doc.height}, $count node${count == 1 ? '' : 's'}',
        },
      ],
      'isError': false,
      'structuredContent': <String, Object?>{
        'ok': true,
        'name': doc.name,
        'width': doc.width,
        'height': doc.height,
        'nodeCount': count,
        'nodes': nodes,
      },
    });
  }

  Map<String, Object?> _toolErrorResult(Object? detail) {
    var code = 'invalid_tool';
    var message = 'tool execution failed';
    if (detail is Map) {
      if (detail['code'] is String) code = detail['code'] as String;
      if (detail['message'] is String) message = detail['message'] as String;
    }
    return <String, Object?>{
      'content': <Object?>[
        <String, Object?>{'type': 'text', 'text': '$code: $message'},
      ],
      'isError': true,
      'structuredContent': <String, Object?>{
        'ok': false,
        'error': <String, Object?>{'code': code, 'message': message},
      },
    };
  }

  // ---------------------------------------------------------------------
  // Envelope safety scan.
  // ---------------------------------------------------------------------

  static bool _isValidId(Object? id) =>
      id == null || id is String || (id is num && id.isFinite);

  /// Deep scan for non-finite numbers, cyclic containers, and runaway
  /// nesting. Returns `(rpcCode, machineCode, message)` or null when clean.
  /// Failures inside `params` map to `-32602`; everything else to `-32600`.
  static (int, String, String)? _scan(
    Object? value, {
    required bool inParams,
    required int depth,
    required List<Object?> ancestors,
  }) {
    if (depth > _maxNestingDepth) {
      return (
        inParams ? invalidParams : invalidRequest,
        'too_deep',
        'request nesting exceeds $_maxNestingDepth levels',
      );
    }
    if (value is double && !value.isFinite) {
      return (
        inParams ? invalidParams : invalidRequest,
        'non_finite',
        inParams
            ? 'params contain a non-finite number'
            : 'request contains a non-finite number',
      );
    }
    if (value is Map || value is List) {
      for (final ancestor in ancestors) {
        if (identical(ancestor, value)) {
          return (
            inParams ? invalidParams : invalidRequest,
            'cyclic_payload',
            'request contains a cyclic container',
          );
        }
      }
      ancestors.add(value);
      try {
        if (value is Map) {
          for (final entry in value.entries) {
            final childInParams =
                inParams || (depth == 0 && entry.key == 'params');
            final failure = _scan(entry.value,
                inParams: childInParams,
                depth: depth + 1,
                ancestors: ancestors);
            if (failure != null) return failure;
          }
        } else {
          for (final element in value as List) {
            final failure = _scan(element,
                inParams: inParams, depth: depth + 1, ancestors: ancestors);
            if (failure != null) return failure;
          }
        }
      } finally {
        ancestors.removeLast();
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------
  // Response helpers.
  // ---------------------------------------------------------------------

  Map<String, Object?> _result(Object? id, Map<String, Object?> result) =>
      <String, Object?>{'jsonrpc': jsonrpcVersion, 'id': id, 'result': result};

  Map<String, Object?> _error(
    Object? id,
    int rpcCode,
    String message, {
    required String code,
  }) =>
      <String, Object?>{
        'jsonrpc': jsonrpcVersion,
        'id': id,
        'error': <String, Object?>{
          'code': rpcCode,
          'message': message,
          'data': <String, Object?>{'code': code, 'message': message},
        },
      };

  String? _encode(Map<String, Object?>? response) {
    if (response == null) return null;
    try {
      return jsonEncode(response);
    } catch (error) {
      return jsonEncode(_error(
        null,
        internalError,
        'failed to encode response: $error',
        code: 'internal_error',
      ));
    }
  }
}

/// Newline-delimited JSON runner for [SceneMcpAdapter].
///
/// The runner is transport-agnostic: it consumes complete message lines from
/// a [Stream<String>] and writes zero or one encoded response line per input
/// line through [writeLine]. Blank lines and notifications produce no output,
/// and a malformed line produces its `-32700` response line like any other
/// JSON-RPC server. It never opens sockets or imports `dart:io`; a local CLI
/// can pipe real stdio by wiring the platform streams at the call site:
///
/// ```dart
/// final runner = SceneMcpStdioRunner(adapter, writeLine: stdout.writeln);
/// await runner.run(
///   stdin.transform(utf8.decoder).transform(const LineSplitter()),
/// );
/// ```
class SceneMcpStdioRunner {
  SceneMcpStdioRunner(this.adapter, {required this.writeLine});

  final SceneMcpAdapter adapter;
  final void Function(String line) writeLine;

  /// Process one input line, writing a response only when one is produced.
  void handleLine(String line) {
    final response = adapter.handleLine(line);
    if (response != null) writeLine(response);
  }

  /// Consume [lines] in order until the stream closes.
  Future<void> run(Stream<String> lines) async {
    await for (final line in lines) {
      handleLine(line);
    }
  }
}
