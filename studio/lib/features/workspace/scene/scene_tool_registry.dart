import 'scene_command.dart';
import 'scene_model.dart';

/// Local, transport-independent scene tool contract.
///
/// The definitions are JSON Schema objects rather than Flutter widgets or a
/// network server. A future MCP adapter can expose [toolDefinitions] directly
/// and call [execute] with decoded JSON arguments.
class SceneToolRegistry {
  SceneToolRegistry._();

  static const Map<String, Object?> _numberSchema = <String, Object?>{
    'type': 'number',
  };
  static const Map<String, Object?> _positiveNumberSchema =
      <String, Object?>{
    'type': 'number',
    'exclusiveMinimum': 0,
  };
  static const Map<String, Object?> _nonnegativeNumberSchema =
      <String, Object?>{
    'type': 'number',
    'minimum': 0,
  };
  static const Map<String, Object?> _idSchema = <String, Object?>{
    'type': 'string',
    'minLength': 1,
  };
  static const Map<String, Object?> _indexSchema = <String, Object?>{
    'type': 'integer',
    'minimum': 0,
  };
  static const Map<String, Object?> _colorSchema = <String, Object?>{
    'type': 'integer',
    'minimum': 0,
    'maximum': 0xFFFFFFFF,
  };
  static const Map<String, Object?> _fovSchema = <String, Object?>{
    'type': 'number',
    'minimum': 1,
    'maximum': 179,
  };
  static const Map<String, Object?> _roleSchema = <String, Object?>{
    'type': 'string',
    'enum': <String>[
      'automatic',
      'player',
      'solid',
      'trigger',
      'collectible',
      'hazard',
      'checkpoint',
      'respawn',
      'win',
      'decoration',
    ],
  };
  static const Map<String, Object?> _propertySchema = <String, Object?>{
    'type': 'string',
    'enum': <String>[
      'name',
      'color',
      'mesh',
      'sprite',
      'z',
      'zDepth',
      'fov',
      'near',
      'far',
    ],
  };
  static const Map<String, Object?> _propertyValueSchema =
      <String, Object?>{
    'anyOf': <Map<String, Object?>>[
      <String, Object?>{'type': 'string'},
      <String, Object?>{'type': 'integer'},
      _numberSchema,
    ],
  };
  static const Map<String, Object?> _pointSchema = <String, Object?>{
    'type': 'object',
    'additionalProperties': false,
    'required': <String>['x', 'y'],
    'properties': <String, Object?>{
      'x': _numberSchema,
      'y': _numberSchema,
    },
  };

  /// Strict node schema used by [add_node]. Optional fields have the same
  /// defaults as [SceneNode]; supplied values are never silently normalized
  /// into a different unsafe value by the registry.
  static const Map<String, Object?> _nodeSchema = <String, Object?>{
    'type': 'object',
    'additionalProperties': false,
    'required': <String>['id', 'type', 'name', 'x', 'y'],
    'properties': <String, Object?>{
      'id': _idSchema,
      'type': <String, Object?>{
        'type': 'string',
        'enum': <String>['sprite', 'camera'],
      },
      'name': _idSchema,
      'x': _numberSchema,
      'y': _numberSchema,
      'z': _numberSchema,
      'zDepth': _nonnegativeNumberSchema,
      'rx': _numberSchema,
      'ry': _numberSchema,
      'rz': _numberSchema,
      'w': _positiveNumberSchema,
      'h': _positiveNumberSchema,
      'color': _colorSchema,
      'points': <String, Object?>{
        'type': 'array',
        'minItems': 3,
        'items': _pointSchema,
      },
      'mesh': <String, Object?>{'type': 'string'},
      'sprite': <String, Object?>{'type': 'string'},
      'gameplayRole': _roleSchema,
      'fov': _fovSchema,
      'near': _positiveNumberSchema,
      'far': _numberSchema,
      'parentId': <String, Object?>{'type': 'string'},
    },
  };

  /// Self-describing MCP-style definitions. Every object schema has
  /// `additionalProperties: false`; required fields are listed explicitly.
  static const List<Map<String, Object?>> toolDefinitions =
      <Map<String, Object?>>[
    <String, Object?>{
      'name': 'add_node',
      'description':
          'Add a node at a zero-based index. Node numbers must be finite; size, camera, point, and color bounds are enforced.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'required': <String>['node', 'index'],
        'properties': <String, Object?>{
          'node': _nodeSchema,
          'index': _indexSchema,
        },
      },
    },
    <String, Object?>{
      'name': 'remove_node',
      'description': 'Remove a node by id. Nodes with children are rejected.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'required': <String>['id'],
        'properties': <String, Object?>{'id': _idSchema},
      },
    },
    <String, Object?>{
      'name': 'move_node',
      'description': 'Move a node to finite scene-space x/y coordinates.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'required': <String>['id', 'x', 'y'],
        'properties': <String, Object?>{
          'id': _idSchema,
          'x': _numberSchema,
          'y': _numberSchema,
        },
      },
    },
    <String, Object?>{
      'name': 'resize_node',
      'description':
          'Set a node origin and positive finite width/height.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'required': <String>['id', 'x', 'y', 'w', 'h'],
        'properties': <String, Object?>{
          'id': _idSchema,
          'x': _numberSchema,
          'y': _numberSchema,
          'w': _positiveNumberSchema,
          'h': _positiveNumberSchema,
        },
      },
    },
    <String, Object?>{
      'name': 'rotate_node',
      'description': 'Set finite pitch/yaw/roll angles in degrees.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'required': <String>['id', 'rx', 'ry', 'rz'],
        'properties': <String, Object?>{
          'id': _idSchema,
          'rx': _numberSchema,
          'ry': _numberSchema,
          'rz': _numberSchema,
        },
      },
    },
    <String, Object?>{
      'name': 'set_node_role',
      'description': 'Set the explicit gameplay role of a node.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'required': <String>['id', 'role'],
        'properties': <String, Object?>{
          'id': _idSchema,
          'role': _roleSchema,
        },
      },
    },
    <String, Object?>{
      'name': 'set_parent',
      'description':
          'Set a node parent id; an empty parentId makes it a root. Cycles and missing parents are rejected.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'required': <String>['id', 'parentId'],
        'properties': <String, Object?>{
          'id': _idSchema,
          'parentId': <String, Object?>{'type': 'string'},
        },
      },
    },
    <String, Object?>{
      'name': 'set_node_property',
      'description':
          'Set name, color, mesh, sprite, z, zDepth, fov, near, or far. The value type depends on property.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'required': <String>['id', 'property', 'value'],
        'properties': <String, Object?>{
          'id': _idSchema,
          'property': _propertySchema,
          'value': _propertyValueSchema,
        },
      },
    },
    <String, Object?>{
      'name': 'set_scene_lighting',
      'description':
          'Set the scene key-light direction (lightX/lightY/lightZ, finite) and ambient term (0..1).',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'required': <String>['lightX', 'lightY', 'lightZ', 'ambient'],
        'properties': <String, Object?>{
          'lightX': _numberSchema,
          'lightY': _numberSchema,
          'lightZ': _numberSchema,
          'ambient': <String, Object?>{'type': 'number', 'minimum': 0, 'maximum': 1},
        },
      },
    },
  ];

  /// Alias intended for adapters that call the definitions simply `tools`.
  static List<Map<String, Object?>> get tools => toolDefinitions;

  static List<Map<String, Object?>> listTools() => toolDefinitions;

  static const Map<String, String> _commandTypes = <String, String>{
    'add_node': 'addNode',
    'remove_node': 'removeNode',
    'move_node': 'moveNode',
    'resize_node': 'resizeNode',
    'rotate_node': 'rotateNode',
    'set_node_role': 'setNodeRole',
    'set_parent': 'setParent',
    'set_node_property': 'setNodeProperty',
    'set_scene_lighting': 'setSceneLighting',
  };

  /// Map either the public snake_case tool name or the existing camelCase
  /// SceneCommand `type` discriminator back to a registry tool name.
  static String? toolNameForCommandType(String type) {
    if (_commandTypes.containsKey(type)) return type;
    for (final entry in _commandTypes.entries) {
      if (entry.value == type) return entry.key;
    }
    return null;
  }

  static Map<String, Object?>? _schemaFor(String toolName) {
    for (final definition in toolDefinitions) {
      if (definition['name'] == toolName) {
        return definition['inputSchema'] as Map<String, Object?>;
      }
    }
    return null;
  }

  /// Decode and validate a tool call without applying it to a document.
  /// [execute] is the non-throwing public entrypoint; this method is useful
  /// to adapters that want to inspect the typed [SceneCommand] first.
  static SceneCommand decode(
      String toolName, Map<String, Object?> args) {
    final commandType = _commandTypes[toolName];
    final schema = _schemaFor(toolName);
    if (commandType == null || schema == null) {
      throw _ToolValidationException(
        'unknown_tool',
        'unknown scene tool: $toolName',
      );
    }
    _validateValue(args, schema, 'args', <Object>[]);
    if (toolName == 'add_node') {
      _validateAddedNode(args['node']);
    } else if (toolName == 'set_node_property') {
      _validatePropertyValue(args['property'], args['value']);
    } else if (toolName == 'set_parent' &&
        args['id'] == args['parentId']) {
      throw const _ToolValidationException(
        'parent_cycle',
        'node cannot parent itself',
      );
    }

    final json = <String, Object?>{'type': commandType};
    for (final entry in args.entries) {
      json[entry.key] = entry.value;
    }
    try {
      return SceneCommand.fromJson(json);
    } on FormatException catch (e) {
      throw _ToolValidationException('invalid_arguments', e.message);
    }
  }

  /// Apply a decoded tool call and return the existing typed atomic result.
  /// Like [execute], this method converts validation/execution failures into
  /// a result instead of throwing.
  static SceneCommandResult executeCommand(
    String toolName,
    Map<String, Object?> args,
    SceneDoc doc,
  ) {
    try {
      return SceneCommandExecutor.execute(doc, decode(toolName, args));
    } catch (e) {
      return SceneCommandResult.failure(_asCommandError(e));
    }
  }

  /// Validate and execute one tool call.
  ///
  /// Success values are JSON-ready maps: `doc` and `inverse` are JSON objects,
  /// and `result` contains the applied command plus the atomic result data.
  /// Failure is exactly `{ok: false, error: {code, message}}`. The input
  /// [doc] is never mutated, including when execution fails.
  static Map<String, Object?> execute(
    String toolName,
    Map<String, Object?> args,
    SceneDoc doc,
  ) {
    try {
      final command = decode(toolName, args);
      final result = SceneCommandExecutor.execute(doc, command);
      return responseFor(command, result);
    } catch (e) {
      return errorResponse(e);
    }
  }

  /// Convert a typed command result to the transport-safe response shape.
  /// The edit controller uses this when it commits a tool call.
  static Map<String, Object?> responseFor(
    SceneCommand command,
    SceneCommandResult result,
  ) {
    if (!result.succeeded) {
      return errorResponse(result.error);
    }
    final doc = result.doc;
    final inverse = result.inverse;
    if (doc == null || inverse == null) {
      return errorResponse(
        const SceneCommandError(
          'invalid_result',
          'successful command did not return a document and inverse',
        ),
      );
    }
    final docJson = doc.toJson();
    final inverseJson = inverse.toJson();
    return <String, Object?>{
      'ok': true,
      'doc': docJson,
      'inverse': inverseJson,
      'result': <String, Object?>{
        'ok': true,
        'succeeded': true,
        'command': command.toJson(),
        'doc': docJson,
        'inverse': inverseJson,
        'error': null,
      },
    };
  }

  static Map<String, Object?> errorResponse(Object? error) {
    final commandError = _asCommandError(error);
    return <String, Object?>{
      'ok': false,
      'error': <String, Object?>{
        'code': commandError.code,
        'message': commandError.message,
      },
    };
  }

  static SceneCommandError _asCommandError(Object? error) {
    if (error is SceneCommandError) return error;
    if (error is _ToolValidationException) {
      return SceneCommandError(error.code, error.message);
    }
    if (error is FormatException) {
      return SceneCommandError('invalid_arguments', error.message);
    }
    if (error is ArgumentError) {
      return SceneCommandError('invalid_arguments', error.message ?? '$error');
    }
    return SceneCommandError(
      'invalid_tool',
      error?.toString() ?? 'unknown tool error',
    );
  }

  static void _validateAddedNode(Object? rawNode) {
    if (rawNode is! Map) return; // The schema validator reports this first.
    final node = Map<String, Object?>.from(rawNode);
    for (final key in <String>['id', 'name']) {
      final value = node[key];
      if (value is String && value.trim().isEmpty) {
        throw const _ToolValidationException(
          'invalid_node',
          'node id and name must be non-empty',
        );
      }
    }
    final near = (node['near'] as num?)?.toDouble() ?? SceneNode.defaultNear;
    final far = (node['far'] as num?)?.toDouble() ?? SceneNode.defaultFar;
    if (!(near > 0) || !(far > near)) {
      throw const _ToolValidationException(
        'invalid_node',
        'camera near/far range must be positive and far must exceed near',
      );
    }
    for (final key in <String>['mesh', 'sprite']) {
      final value = node[key];
      if (value is! String || value.isEmpty) continue;
      final normalized = key == 'mesh'
          ? SceneMeshes.normalize(value)
          : SceneSprites.normalize(value);
      if (normalized.isEmpty) {
        throw _ToolValidationException(
          'invalid_node',
          '$key contains an unsafe or unsupported value',
        );
      }
    }
  }

  static void _validatePropertyValue(Object? property, Object? value) {
    if (property is! String) return; // The schema validator reports this first.
    switch (property) {
      case 'name':
        if (value is! String || value.trim().isEmpty) {
          throw const _ToolValidationException(
            'invalid_arguments',
            'name must be a non-empty string',
          );
        }
        break;
      case 'color':
        if (value is! int || value < 0 || value > 0xFFFFFFFF) {
          throw const _ToolValidationException(
            'invalid_arguments',
            'color must be an unsigned 32-bit integer',
          );
        }
        break;
      case 'mesh':
      case 'sprite':
        if (value is String && value.isNotEmpty) {
          final normalized = property == 'mesh'
              ? SceneMeshes.normalize(value)
              : SceneSprites.normalize(value);
          if (normalized.isEmpty) {
            throw _ToolValidationException(
              'invalid_arguments',
              '$property contains an unsafe or unsupported value',
            );
          }
        }
        break;
      case 'zDepth':
        if (value is num && value.toDouble() < 0) {
          throw const _ToolValidationException(
            'invalid_arguments',
            'zDepth must be non-negative',
          );
        }
        break;
      case 'fov':
        if (value is num &&
            (value.toDouble() < 1 || value.toDouble() > 179)) {
          throw const _ToolValidationException(
            'invalid_arguments',
            'fov must be between 1 and 179 degrees',
          );
        }
        break;
      case 'near':
        if (value is num && value.toDouble() <= 0) {
          throw const _ToolValidationException(
            'invalid_arguments',
            'near must be positive',
          );
        }
        break;
    }
  }

  /// A small strict JSON-Schema validator for the subset used by the public
  /// definitions. It also rejects non-JSON numbers and cyclic Dart containers
  /// before they can reach `SceneNode.fromJson` or the executor.
  static void _validateValue(
    Object? value,
    Object? rawSchema,
    String path,
    List<Object> ancestors,
  ) {
    if (rawSchema is! Map) {
      throw _ToolValidationException(
        'invalid_schema',
        'invalid schema at $path',
      );
    }
    final schema = Map<String, Object?>.from(rawSchema);
    final alternatives = schema['anyOf'];
    if (alternatives is List) {
      Object? lastError;
      for (final alternative in alternatives) {
        try {
          _validateValue(value, alternative, path, ancestors);
          return;
        } catch (e) {
          lastError = e;
        }
      }
      final finiteError = lastError;
      if (finiteError is _ToolValidationException &&
          finiteError.code == 'non_finite') {
        throw finiteError;
      }
      throw _ToolValidationException(
        'invalid_arguments',
        '$path does not match an allowed type',
      );
    }

    final isContainer = value is Map || value is List;
    if (isContainer) {
      if (ancestors.any((ancestor) => identical(ancestor, value))) {
        throw _ToolValidationException(
          'cyclic_payload',
          '$path contains a cyclic container',
        );
      }
      ancestors.add(value as Object);
    }

    try {
      final type = schema['type'];
      if (type is String) _checkType(value, type, path);

      final choices = schema['enum'];
      if (choices is List && !choices.contains(value)) {
        throw _ToolValidationException(
          'invalid_arguments',
          '$path must be one of the allowed values',
        );
      }

      if (value is num) {
        final number = value.toDouble();
        final minimum = schema['minimum'];
        final maximum = schema['maximum'];
        final exclusiveMinimum = schema['exclusiveMinimum'];
        if (minimum is num && number < minimum.toDouble()) {
          throw _ToolValidationException(
            'invalid_arguments',
            '$path is below its minimum',
          );
        }
        if (maximum is num && number > maximum.toDouble()) {
          throw _ToolValidationException(
            'invalid_arguments',
            '$path is above its maximum',
          );
        }
        if (exclusiveMinimum is num && number <= exclusiveMinimum.toDouble()) {
          throw _ToolValidationException(
            'invalid_arguments',
            '$path must be greater than its exclusive minimum',
          );
        }
        if (exclusiveMinimum == true &&
            minimum is num &&
            number <= minimum.toDouble()) {
          throw _ToolValidationException(
            'invalid_arguments',
            '$path must be greater than its minimum',
          );
        }
      }

      if (value is String) {
        final minLength = schema['minLength'];
        final maxLength = schema['maxLength'];
        if (minLength is int && value.length < minLength) {
          throw _ToolValidationException(
            'invalid_arguments',
            '$path is too short',
          );
        }
        if (maxLength is int && value.length > maxLength) {
          throw _ToolValidationException(
            'invalid_arguments',
            '$path is too long',
          );
        }
      }

      if (value is List) {
        final minItems = schema['minItems'];
        final maxItems = schema['maxItems'];
        if (minItems is int && value.length < minItems) {
          throw _ToolValidationException(
            'invalid_arguments',
            '$path has too few items',
          );
        }
        if (maxItems is int && value.length > maxItems) {
          throw _ToolValidationException(
            'invalid_arguments',
            '$path has too many items',
          );
        }
        final items = schema['items'];
        if (items != null) {
          for (var i = 0; i < value.length; i++) {
            _validateValue(value[i], items, '$path[$i]', ancestors);
          }
        }
      }

      if (value is Map) {
        final properties = schema['properties'];
        final required = schema['required'];
        if (required is List) {
          for (final key in required) {
            if (key is! String || !value.containsKey(key)) {
              throw _ToolValidationException(
                'invalid_arguments',
                '$path is missing required field $key',
              );
            }
          }
        }
        for (final entry in value.entries) {
          final key = entry.key;
          if (key is! String) {
            throw _ToolValidationException(
              'invalid_arguments',
              '$path contains a non-string field name',
            );
          }
          if (properties is Map && properties.containsKey(key)) {
            _validateValue(
              entry.value,
              properties[key],
              '$path.$key',
              ancestors,
            );
          } else if (schema['additionalProperties'] == false) {
            throw _ToolValidationException(
              'invalid_arguments',
              '$path contains unknown field $key',
            );
          } else if (schema['additionalProperties'] is Map) {
            _validateValue(
              entry.value,
              schema['additionalProperties'],
              '$path.$key',
              ancestors,
            );
          }
        }
      }
    } finally {
      if (isContainer) ancestors.removeLast();
    }
  }

  static void _checkType(Object? value, String type, String path) {
    final valid = switch (type) {
      'object' => value is Map,
      'array' => value is List,
      'string' => value is String,
      'number' => value is num && value.toDouble().isFinite,
      'integer' => value is int,
      'boolean' => value is bool,
      'null' => value == null,
      _ => false,
    };
    if (!valid) {
      final code = (type == 'number' || type == 'integer') &&
              value is num &&
              !value.toDouble().isFinite
          ? 'non_finite'
          : 'invalid_arguments';
      throw _ToolValidationException(
        code,
        '$path must be $type${type == 'number' ? ' with finite data' : ''}',
      );
    }
  }
}

class _ToolValidationException implements Exception {
  const _ToolValidationException(this.code, this.message);
  final String code;
  final String message;
}
