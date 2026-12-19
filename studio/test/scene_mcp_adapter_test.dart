import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mcp_adapter.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_tool_registry.dart';

SceneDoc sampleDoc() => const SceneDoc(
      name: 'mcp',
      nodes: [
        SceneNode(id: 'parent', type: 'sprite', name: 'Parent', x: 10, y: 20),
        SceneNode(
          id: 'child',
          type: 'sprite',
          name: 'Child',
          x: 30,
          y: 40,
          parentId: 'parent',
          gameplayRole: SceneGameplayRole.solid,
        ),
      ],
    );

Map<String, Object?> request(int id, String method, [Object? params]) =>
    <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      if (params != null) 'params': params,
    };

void main() {
  group('MCP lifecycle', () {
    test('initialize -> notifications/initialized -> tools/list', () {
      final adapter = SceneMcpAdapter(document: sampleDoc());

      final init = adapter.handle(request(1, 'initialize', <String, Object?>{
        'protocolVersion': '2025-06-18',
        'capabilities': <String, Object?>{},
      }));
      expect(init, isNotNull);
      expect(init!['jsonrpc'], '2.0');
      expect(init['id'], 1);
      final initResult = init['result'] as Map;
      expect(initResult['protocolVersion'], '2025-06-18');
      expect((initResult['serverInfo'] as Map)['name'], 'nexus-scene-mcp');
      expect((initResult['serverInfo'] as Map)['version'], isA<String>());
      final capabilities = initResult['capabilities'] as Map;
      expect(capabilities.containsKey('tools'), isTrue);
      expect((capabilities['tools'] as Map)['listChanged'], isFalse);

      // Supported older version is echoed; unknown versions fall back.
      final echoed = adapter.handle(request(2, 'initialize', <String, Object?>{
        'protocolVersion': '2024-11-05',
      }));
      expect(((echoed!['result'] as Map)['protocolVersion']), '2024-11-05');
      final fallback =
          adapter.handle(request(3, 'initialize', <String, Object?>{
        'protocolVersion': '1999-01-01',
      }));
      expect(((fallback!['result'] as Map)['protocolVersion']), '2025-06-18');

      // A notification is accepted cleanly with no response body.
      expect(
          adapter.handle(<String, Object?>{
            'jsonrpc': '2.0',
            'method': 'notifications/initialized',
          }),
          isNull);
      expect(
          adapter.handleRaw(
              '{"jsonrpc":"2.0","method":"notifications/initialized"}'),
          isNull);
      // An id-carrying form still gets an empty result object.
      final acked = adapter.handle(request(4, 'notifications/initialized'));
      expect(acked!['result'], equals(<String, Object?>{}));

      final list = adapter.handle(request(5, 'tools/list'));
      expect(list!['jsonrpc'], '2.0');
      expect(list['id'], 5);
      final tools = ((list['result'] as Map)['tools']) as List;
      expect(tools.length, 10);
      final names =
          tools.map((tool) => (tool as Map)['name']).toList(growable: false);
      expect(
        names,
        <Object?>[
          ...SceneToolRegistry.toolDefinitions
              .map((definition) => definition['name']),
          'get_scene_summary',
        ],
      );
      // The eight registry schemas are exposed exactly as published.
      for (var i = 0; i < SceneToolRegistry.toolDefinitions.length; i++) {
        expect(tools[i], SceneToolRegistry.toolDefinitions[i],
            reason: 'registry tool $i must match exactly');
      }
      final summarySchema =
          (tools.last as Map)['inputSchema'] as Map<String, Object?>;
      expect(summarySchema['type'], 'object');
      expect(summarySchema['additionalProperties'], isFalse);
      expect(summarySchema['properties'], isEmpty);
    });

    test('initialize rejects non-object params', () {
      final adapter = SceneMcpAdapter(document: sampleDoc());
      final resp = adapter.handle(request(1, 'initialize', <Object?>[1]));
      expect((resp!['error'] as Map)['code'], SceneMcpAdapter.invalidParams);
      expect(((resp['error'] as Map)['data'] as Map)['code'], 'invalid_params');
    });
  });

  group('JSON-RPC framing', () {
    test('parse error, wrong version, and invalid requests are rejected', () {
      final adapter = SceneMcpAdapter(document: sampleDoc());

      final parse = jsonDecode(adapter.handleRaw('{not json')!) as Map;
      expect((parse['error'] as Map)['code'], SceneMcpAdapter.parseError);
      expect(parse['id'], isNull);

      // Wrong jsonrpc version: invalid request, answered with a null id.
      final version = adapter.handle(
          <String, Object?>{'jsonrpc': '1.0', 'id': 7, 'method': 'tools/list'});
      expect(
          (version!['error'] as Map)['code'], SceneMcpAdapter.invalidRequest);
      expect(version['id'], isNull);

      final missingVersion =
          adapter.handle(<String, Object?>{'id': 1, 'method': 'tools/list'});
      expect((missingVersion!['error'] as Map)['code'],
          SceneMcpAdapter.invalidRequest);

      for (final bad in <Object?>[
        null,
        42,
        'str',
        <Object?>[1, 2],
        true
      ]) {
        final resp = adapter.handle(bad);
        expect((resp!['error'] as Map)['code'], SceneMcpAdapter.invalidRequest,
            reason: 'non-object request: $bad');
      }

      for (final badId in <Object?>[
        true,
        <String, Object?>{},
        <Object?>[1],
        double.nan,
        double.infinity,
      ]) {
        final resp = adapter.handle(<String, Object?>{
          'jsonrpc': '2.0',
          'id': badId,
          'method': 'tools/list',
        });
        expect((resp!['error'] as Map)['code'], SceneMcpAdapter.invalidRequest,
            reason: 'invalid id: $badId');
        expect(resp['id'], isNull);
      }

      final missingMethod =
          adapter.handle(<String, Object?>{'jsonrpc': '2.0', 'id': 1});
      expect((missingMethod!['error'] as Map)['code'],
          SceneMcpAdapter.invalidRequest);

      final nonStringMethod = adapter.handle(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 42,
      });
      expect((nonStringMethod!['error'] as Map)['code'],
          SceneMcpAdapter.invalidRequest);

      // A request id of explicit null is a valid JSON-RPC request.
      final nullId = adapter.handle(<String, Object?>{
        'jsonrpc': '2.0',
        'id': null,
        'method': 'tools/list',
      });
      expect(nullId!.containsKey('id'), isTrue);
      expect(nullId['id'], isNull);
      expect(nullId.containsKey('result'), isTrue);
    });

    test('unknown methods answer -32601 with the id echoed', () {
      final adapter = SceneMcpAdapter(document: sampleDoc());
      final resp = adapter.handle(request(9, 'no/such/method'));
      expect((resp!['error'] as Map)['code'], SceneMcpAdapter.methodNotFound);
      expect(resp['id'], 9);
      expect(
          ((resp['error'] as Map)['data'] as Map)['code'], 'method_not_found');

      // Notifications are never answered, not even for unknown methods.
      expect(
          adapter.handle(<String, Object?>{
            'jsonrpc': '2.0',
            'method': 'no/such/method',
          }),
          isNull);
    });

    test('non-finite numbers are rejected wherever they appear', () {
      final adapter = SceneMcpAdapter(document: sampleDoc());

      // Inside params: invalid params (-32602).
      final inParams = adapter.handle(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': <String, Object?>{
          'name': 'move_node',
          'arguments': <String, Object?>{
            'id': 'child',
            'x': double.nan,
            'y': 1
          },
        },
      });
      expect(
          (inParams!['error'] as Map)['code'], SceneMcpAdapter.invalidParams);
      expect(((inParams['error'] as Map)['data'] as Map)['code'], 'non_finite');

      final infinity = adapter.handle(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'tools/call',
        'params': <String, Object?>{
          'name': 'move_node',
          'arguments': <String, Object?>{
            'id': 'child',
            'x': 1,
            'y': double.negativeInfinity,
          },
        },
      });
      expect(
          (infinity!['error'] as Map)['code'], SceneMcpAdapter.invalidParams);

      // Outside params: invalid request (-32600) with a null id.
      final outside = adapter.handle(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 5,
        'method': 'tools/list',
        'extra': double.infinity,
      });
      expect(
          (outside!['error'] as Map)['code'], SceneMcpAdapter.invalidRequest);
      expect(outside['id'], isNull);
    });

    test('cyclic containers passed programmatically are rejected', () {
      final adapter = SceneMcpAdapter(document: sampleDoc());
      final cyclicArgs = <String, Object?>{'id': 'child', 'x': 1, 'y': 2};
      cyclicArgs['self'] = cyclicArgs;
      final resp = adapter.handle(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 6,
        'method': 'tools/call',
        'params': <String, Object?>{
          'name': 'move_node',
          'arguments': cyclicArgs,
        },
      });
      expect((resp!['error'] as Map)['code'], SceneMcpAdapter.invalidParams);
      expect(((resp['error'] as Map)['data'] as Map)['code'], 'cyclic_payload');
      expect(adapter.document!.toJson(), sampleDoc().toJson());
    });
  });

  group('tools/call contract', () {
    test('malformed params and unknown tools answer -32602', () {
      final adapter = SceneMcpAdapter(document: sampleDoc());

      Map<Object?, Object?> errorFor(Object? params) {
        final resp = adapter.handle(<String, Object?>{
          'jsonrpc': '2.0',
          'id': 5,
          'method': 'tools/call',
          'params': params,
        });
        expect(resp, isNotNull);
        expect(resp!.containsKey('error'), isTrue, reason: '$params');
        return resp['error'] as Map<Object?, Object?>;
      }

      // params missing or not an object.
      expect(errorFor(null)['code'], SceneMcpAdapter.invalidParams);
      expect(errorFor(<Object?>[1])['code'], SceneMcpAdapter.invalidParams);

      // Unknown tool name.
      final unknown = errorFor(<String, Object?>{
        'name': 'warp_drive',
        'arguments': <String, Object?>{},
      });
      expect(unknown['code'], SceneMcpAdapter.invalidParams);
      expect((unknown['data'] as Map)['code'], 'unknown_tool');

      // Missing or non-string name.
      expect(
          errorFor(<String, Object?>{
            'arguments': <String, Object?>{},
          })['code'],
          SceneMcpAdapter.invalidParams);
      expect(
          errorFor(<String, Object?>{
            'name': 42,
            'arguments': <String, Object?>{},
          })['code'],
          SceneMcpAdapter.invalidParams);

      // arguments must be an object.
      expect(
          errorFor(<String, Object?>{
            'name': 'move_node',
            'arguments': 'nope',
          })['code'],
          SceneMcpAdapter.invalidParams);

      // Unknown envelope fields are rejected.
      expect(
          errorFor(<String, Object?>{
            'name': 'move_node',
            'arguments': <String, Object?>{},
            'verbose': true,
          })['code'],
          SceneMcpAdapter.invalidParams);

      // Schema-invalid tool arguments carry the registry's structured code.
      final extraField = errorFor(<String, Object?>{
        'name': 'move_node',
        'arguments': <String, Object?>{
          'id': 'child',
          'x': 1,
          'y': 2,
          'extra': true
        },
      });
      expect((extraField['data'] as Map)['code'], 'invalid_arguments');

      final wrongType = errorFor(<String, Object?>{
        'name': 'move_node',
        'arguments': <String, Object?>{'id': 'child', 'x': 'nope', 'y': 2},
      });
      expect((wrongType['data'] as Map)['code'], 'invalid_arguments');

      final missingField = errorFor(<String, Object?>{
        'name': 'move_node',
        'arguments': <String, Object?>{'id': 'child', 'x': 1},
      });
      expect((missingField['data'] as Map)['code'], 'invalid_arguments');

      // Nothing above may touch the document.
      expect(adapter.document!.toJson(), sampleDoc().toJson());
    });

    test('no bound scene answers -32603 without mutating anything', () {
      final adapter = SceneMcpAdapter();
      final resp = adapter.handle(request(1, 'tools/call', <String, Object?>{
        'name': 'move_node',
        'arguments': <String, Object?>{'id': 'child', 'x': 1, 'y': 2},
      }));
      expect((resp!['error'] as Map)['code'], SceneMcpAdapter.internalError);
      expect(((resp['error'] as Map)['data'] as Map)['code'], 'no_scene');
      expect(adapter.document, isNull);
    });
  });

  group('execution failures', () {
    test('document-dependent failures are isError results and atomic', () {
      var changes = 0;
      final adapter = SceneMcpAdapter(
        document: sampleDoc(),
        onDocumentChanged: (_) => changes++,
      );
      final before = adapter.document!.toJson();

      Map<String, Object?> resultFor(String tool, Map<String, Object?> args) {
        final resp = adapter.handle(request(1, 'tools/call', <String, Object?>{
          'name': tool,
          'arguments': args,
        }));
        expect(resp, isNotNull, reason: tool);
        expect(resp!.containsKey('result'), isTrue,
            reason:
                '$tool $args should be a tool result, got ${resp['error']}');
        return resp['result'] as Map<String, Object?>;
      }

      Map<String, Object?> errorOf(Map<String, Object?> result) =>
          ((result['structuredContent'] as Map)['error']
              as Map<String, Object?>);

      // Missing node.
      final missing = resultFor(
          'move_node', <String, Object?>{'id': 'ghost', 'x': 1, 'y': 2});
      expect(missing['isError'], isTrue);
      expect(errorOf(missing)['code'], 'missing_node');
      expect(adapter.document!.toJson(), before);

      // Index out of range.
      final badIndex = resultFor('add_node', <String, Object?>{
        'index': 99,
        'node': <String, Object?>{
          'id': 'x',
          'type': 'sprite',
          'name': 'X',
          'x': 0,
          'y': 0,
        },
      });
      expect(badIndex['isError'], isTrue);
      expect(errorOf(badIndex)['code'], 'index');
      expect(adapter.document!.toJson(), before);

      // Removing a node that still has children.
      final hasChildren = resultFor('remove_node', <String, Object?>{
        'id': 'parent',
      });
      expect(hasChildren['isError'], isTrue);
      expect(errorOf(hasChildren)['code'], 'has_children');
      expect(adapter.document!.toJson(), before);

      // Graph parent cycle (parent reparented under its own child).
      final cycle = resultFor('set_parent', <String, Object?>{
        'id': 'parent',
        'parentId': 'child',
      });
      expect(cycle['isError'], isTrue);
      expect(errorOf(cycle)['code'], 'parent_cycle');
      expect(adapter.document!.toJson(), before);

      // Self-parent is caught at decode time: invalid params instead.
      final self = adapter.handle(request(2, 'tools/call', <String, Object?>{
        'name': 'set_parent',
        'arguments': <String, Object?>{'id': 'child', 'parentId': 'child'},
      }));
      expect((self!['error'] as Map)['code'], SceneMcpAdapter.invalidParams);
      expect(((self['error'] as Map)['data'] as Map)['code'], 'parent_cycle');
      expect(adapter.document!.toJson(), before);

      // Every failed call above left the scene byte-for-byte identical and
      // never fired the change callback.
      expect(changes, 0);
    });

    test('every failed call keeps the SceneDoc unchanged', () {
      var changes = 0;
      final adapter = SceneMcpAdapter(
        document: sampleDoc(),
        onDocumentChanged: (_) => changes++,
      );
      final before = adapter.document!.toJson();

      final rawFailures = <String>[
        '{not json',
        '[1,2,3]',
        '"just a string"',
      ];
      for (final raw in rawFailures) {
        final resp = jsonDecode(adapter.handleRaw(raw)!) as Map;
        expect(resp.containsKey('error'), isTrue, reason: raw);
        expect(adapter.document!.toJson(), before, reason: raw);
      }

      final requestFailures = <Object?>[
        <String, Object?>{'jsonrpc': '1.0', 'id': 1, 'method': 'tools/list'},
        <String, Object?>{'id': 1, 'method': 'tools/list'},
        <String, Object?>{'jsonrpc': '2.0', 'id': true, 'method': 'tools/list'},
        <String, Object?>{'jsonrpc': '2.0', 'method': 'tools/list'},
        request(1, 'no/such/method'),
        request(1, 'tools/call', <Object?>[1]),
        request(1, 'tools/call', <String, Object?>{
          'name': 'warp_drive',
          'arguments': <String, Object?>{},
        }),
        request(1, 'tools/call', <String, Object?>{
          'name': 'move_node',
          'arguments': <String, Object?>{
            'id': 'child',
            'x': 1,
            'y': 2,
            'extra': true,
          },
        }),
        request(1, 'tools/call', <String, Object?>{
          'name': 'set_parent',
          'arguments': <String, Object?>{'id': 'parent', 'parentId': 'child'},
        }),
        request(1, 'tools/call', <String, Object?>{
          'name': 'move_node',
          'arguments': <String, Object?>{'id': 'ghost', 'x': 1, 'y': 2},
        }),
      ];
      for (final req in requestFailures) {
        final resp = adapter.handle(req);
        if (resp == null) {
          // Only well-formed notifications may go unanswered.
          expect((req as Map).containsKey('id'), isFalse, reason: '$req');
        } else {
          final protocolError = resp.containsKey('error');
          final isErrorResult = resp.containsKey('result') &&
              ((resp['result'] as Map)['isError'] == true);
          expect(protocolError || isErrorResult, isTrue,
              reason: '$req must not succeed: $resp');
        }
        expect(adapter.document!.toJson(), before, reason: '$req');
      }

      expect(changes, 0);
    });
  });

  group('bounded messages', () {
    test('oversized messages answer -32603 without parsing', () {
      final small = SceneMcpAdapter(document: sampleDoc(), maxMessageBytes: 50);

      // Character overflow.
      final charOverflow = small.handleRaw('x' * 51)!;
      final charError = (jsonDecode(charOverflow) as Map)['error'] as Map;
      expect(charError['code'], SceneMcpAdapter.internalError);
      expect((charError['data'] as Map)['code'], 'message_too_large');

      // Byte overflow (multibyte characters within the character budget).
      final byteOverflow =
          small.handleRaw('{"jsonrpc":"2.0","method":"${'é' * 12}"}')!;
      final byteError = (jsonDecode(byteOverflow) as Map)['error'] as Map;
      expect(byteError['code'], SceneMcpAdapter.internalError);
      expect((byteError['data'] as Map)['code'], 'message_too_large');
      expect(((byteError['data'] as Map)['message']), contains('50'));

      // The default budget still accepts ordinary messages.
      final normal = SceneMcpAdapter(document: sampleDoc());
      final list =
          normal.handleRaw('{"jsonrpc":"2.0","id":1,"method":"tools/list"}');
      expect(list, isNotNull);
      expect(((jsonDecode(list!) as Map)).containsKey('result'), isTrue);
    });
  });

  group('get_scene_summary', () {
    test('is read-only and reports the current scene', () {
      var changes = 0;
      final adapter = SceneMcpAdapter(
        document: sampleDoc(),
        onDocumentChanged: (_) => changes++,
      );
      final before = adapter.document!.toJson();

      final resp = adapter.handle(request(1, 'tools/call', <String, Object?>{
        'name': 'get_scene_summary',
        'arguments': <String, Object?>{},
      }));
      expect(resp, isNotNull);
      final result = resp!['result'] as Map;
      expect(result['isError'], isFalse);
      expect((result['content'] as List).first, <String, Object?>{
        'type': 'text',
        'text': 'scene "mcp" 720x1280, 2 nodes'
      });
      final summary = result['structuredContent'] as Map;
      expect(summary['ok'], isTrue);
      expect(summary['name'], 'mcp');
      expect(summary['width'], 720);
      expect(summary['height'], 1280);
      expect(summary['nodeCount'], 2);
      expect(
        (summary['nodes'] as List)
            .map((node) => (node as Map)['id'])
            .toList(growable: false),
        <Object?>['parent', 'child'],
      );
      expect(adapter.document!.toJson(), before);
      expect(changes, 0);

      // arguments may be omitted entirely.
      final noArgs = adapter.handle(request(
          2, 'tools/call', <String, Object?>{'name': 'get_scene_summary'}));
      expect(((noArgs!['result'] as Map)['isError']), isFalse);
      expect(adapter.document!.toJson(), before);

      // Any argument is rejected as invalid params.
      final withArg = adapter.handle(request(3, 'tools/call', <String, Object?>{
        'name': 'get_scene_summary',
        'arguments': <String, Object?>{'bogus': 1},
      }));
      expect((withArg!['error'] as Map)['code'], SceneMcpAdapter.invalidParams);
      expect(adapter.document!.toJson(), before);
      expect(changes, 0);
    });
  });

  group('end-to-end game building', () {
    test('all nine registry tools build, edit, and light a scene in order', () {
      var changes = 0;
      final adapter = SceneMcpAdapter(
        document: sampleDoc(),
        onDocumentChanged: (_) => changes++,
      );
      final initialJson = adapter.document!.toJson();
      var nextId = 0;

      Map<String, Object?> call(String tool, Map<String, Object?> args) {
        final resp =
            adapter.handle(request(++nextId, 'tools/call', <String, Object?>{
          'name': tool,
          'arguments': args,
        }));
        expect(resp, isNotNull, reason: tool);
        expect(resp!['jsonrpc'], '2.0');
        expect(resp['id'], nextId);
        if (resp.containsKey('error')) {
          fail('$tool failed: ${resp['error']}');
        }
        final result = resp['result'] as Map<String, Object?>;
        expect(result['isError'], isFalse, reason: tool);
        final structured = result['structuredContent'] as Map;
        expect(structured['ok'], isTrue, reason: tool);
        expect(structured['doc'], adapter.document!.toJson(), reason: tool);
        return result;
      }

      // 1. add_node
      call('add_node', <String, Object?>{
        'index': 2,
        'node': <String, Object?>{
          'id': 'enemy',
          'type': 'sprite',
          'name': 'Enemy',
          'x': 500,
          'y': 200,
        },
      });
      expect(adapter.document!.nodes.length, 3);
      expect(adapter.document!.nodes[2].id, 'enemy');

      // 2. move_node
      call('move_node', <String, Object?>{'id': 'enemy', 'x': 100, 'y': 150});
      expect(adapter.document!.nodes[2].x, 100);
      expect(adapter.document!.nodes[2].y, 150);

      // 3. resize_node
      call('resize_node', <String, Object?>{
        'id': 'enemy',
        'x': 90,
        'y': 140,
        'w': 48,
        'h': 72,
      });
      expect(adapter.document!.nodes[2].w, 48);
      expect(adapter.document!.nodes[2].h, 72);

      // 4. rotate_node
      call('rotate_node',
          <String, Object?>{'id': 'enemy', 'rx': 0, 'ry': 0, 'rz': 45});
      expect(adapter.document!.nodes[2].rz, 45);

      // 5. set_node_role
      call('set_node_role', <String, Object?>{'id': 'enemy', 'role': 'hazard'});
      expect(adapter.document!.nodes[2].gameplayRole, SceneGameplayRole.hazard);

      // 6. set_parent
      call(
          'set_parent', <String, Object?>{'id': 'enemy', 'parentId': 'parent'});
      expect(adapter.document!.nodes[2].parentId, 'parent');

      // 7. set_node_property
      call('set_node_property', <String, Object?>{
        'id': 'enemy',
        'property': 'name',
        'value': 'Goomba',
      });
      expect(adapter.document!.nodes[2].name, 'Goomba');

      // 8. remove_node
      call('remove_node', <String, Object?>{'id': 'enemy'});
      expect(adapter.document!.nodes.length, 2);
      expect(adapter.document!.toJson(), initialJson);

      // 9. set_scene_lighting (scene-level; applies without node selection).
      call('set_scene_lighting', <String, Object?>{
        'lightX': 0.1,
        'lightY': 0.2,
        'lightZ': 0.3,
        'ambient': 0.9,
      });
      expect(adapter.document!.lightX, 0.1);
      expect(adapter.document!.lightY, 0.2);
      expect(adapter.document!.lightZ, 0.3);
      expect(adapter.document!.ambient, 0.9);

      // Exactly one state commit per successful mutating call.
      expect(changes, 9);
    });
  });

  group('stdio runner', () {
    test('answers requests and skips blank lines and notifications', () async {
      final adapter = SceneMcpAdapter(document: sampleDoc());
      final output = <String>[];
      final runner = SceneMcpStdioRunner(adapter, writeLine: output.add);

      await runner.run(Stream<String>.fromIterable(<String>[
        '',
        '   ',
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
        '{"jsonrpc":"2.0","method":"notifications/initialized"}',
        'this is not json',
        '{"jsonrpc":"2.0","id":2,"method":"tools/list"}',
      ]));

      expect(output.length, 3);

      final first = jsonDecode(output[0]) as Map;
      expect(first['id'], 1);
      expect((first['result'] as Map)['serverInfo'], isA<Map>());

      final second = jsonDecode(output[1]) as Map;
      expect((second['error'] as Map)['code'], SceneMcpAdapter.parseError);

      final third = jsonDecode(output[2]) as Map;
      expect(third['id'], 2);
      expect((((third['result'] as Map)['tools']) as List).length, 10);

      // Every emitted line is single-line valid JSON.
      for (final line in output) {
        expect(line.contains('\n'), isFalse);
        expect(() => jsonDecode(line), returnsNormally);
      }
    });
  });
}
