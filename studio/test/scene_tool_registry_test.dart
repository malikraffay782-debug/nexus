import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_command.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_tool_registry.dart';

SceneDoc registrySample() => const SceneDoc(
      name: 'registry',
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

SceneDoc responseDoc(Map<String, Object?> response) => SceneDoc.fromJson(
      Map<String, dynamic>.from(response['doc'] as Map),
    );

void main() {
  test('eight self-describing strict schemas are exposed', () {
    expect(
      SceneToolRegistry.toolDefinitions.map((d) => d['name']).toList(),
      <String>[
        'add_node',
        'remove_node',
        'move_node',
        'resize_node',
        'rotate_node',
        'set_node_role',
        'set_parent',
        'set_node_property',
        'set_scene_lighting',
      ],
    );
    for (final definition in SceneToolRegistry.toolDefinitions) {
      expect(definition['description'], isA<String>());
      final schema = definition['inputSchema'] as Map;
      expect(schema['type'], 'object');
      expect(schema['additionalProperties'], isFalse);
      expect(schema['required'], isA<List>());
      expect(schema['properties'], isA<Map>());
    }
    expect(
        () => jsonEncode(SceneToolRegistry.toolDefinitions), returnsNormally);
  });

  test('all eight tools execute and return exact JSON inverses', () {
    final calls = <(String, Map<String, Object?>)>[
      (
        'add_node',
        {
          'index': 2,
          'node': <String, Object?>{
            'id': 'new',
            'type': 'sprite',
            'name': 'New',
            'x': 1,
            'y': 2,
          },
        },
      ),
      ('remove_node', <String, Object?>{'id': 'child'}),
      (
        'move_node',
        <String, Object?>{'id': 'child', 'x': 50, 'y': 60},
      ),
      (
        'resize_node',
        <String, Object?>{'id': 'child', 'x': 1, 'y': 2, 'w': 90, 'h': 100},
      ),
      (
        'rotate_node',
        <String, Object?>{'id': 'child', 'rx': 10, 'ry': 20, 'rz': 30},
      ),
      (
        'set_node_role',
        <String, Object?>{'id': 'child', 'role': 'player'},
      ),
      ('set_parent', <String, Object?>{'id': 'child', 'parentId': ''}),
      (
        'set_node_property',
        <String, Object?>{
          'id': 'child',
          'property': 'name',
          'value': 'Renamed'
        },
      ),
      (
        'set_scene_lighting',
        <String, Object?>{
          'lightX': 0.2,
          'lightY': 0.5,
          'lightZ': -0.1,
          'ambient': 0.6,
        },
      ),
    ];

    for (final call in calls) {
      final original = registrySample();
      final before = original.toJson();
      final response = SceneToolRegistry.execute(call.$1, call.$2, original);
      expect(response['ok'], isTrue, reason: '${call.$1}: $response');
      expect(() => jsonEncode(response), returnsNormally);
      expect(response['doc'], isA<Map>());
      expect(response['inverse'], isA<Map>());
      expect(response['result'], isA<Map>());
      expect(original.toJson(), before);

      final inverse = SceneCommand.fromJson(
        Map<String, Object?>.from(response['inverse'] as Map),
      );
      final restored =
          SceneCommandExecutor.execute(responseDoc(response), inverse);
      expect(restored.succeeded, isTrue, reason: '${call.$1} inverse');
      expect(restored.doc!.toJson(), before, reason: call.$1);
    }
  });

  test(
      'unknown tools, extra/missing fields, and non-finite values fail cleanly',
      () {
    final original = registrySample();
    final before = original.toJson();
    final failures = <Map<String, Object?>>[
      SceneToolRegistry.execute('not_a_tool', const {}, original),
      SceneToolRegistry.execute(
        'move_node',
        <String, Object?>{'id': 'child', 'x': 1, 'y': 2, 'extra': true},
        original,
      ),
      SceneToolRegistry.execute(
        'move_node',
        <String, Object?>{'id': 'child', 'x': 1},
        original,
      ),
      for (final value in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity
      ])
        SceneToolRegistry.execute(
          'move_node',
          <String, Object?>{'id': 'child', 'x': value, 'y': 2},
          original,
        ),
    ];
    for (final response in failures) {
      expect(response['ok'], isFalse);
      expect(response['error'], isA<Map>());
      expect(response.containsKey('doc'), isFalse);
      expect(() => jsonEncode(response), returnsNormally);
    }
    expect(original.toJson(), before);
  });

  test('cyclic parent and invalid nested node data are atomic', () {
    final original = registrySample();
    final before = original.toJson();
    final cycle = SceneToolRegistry.execute(
      'set_parent',
      <String, Object?>{'id': 'parent', 'parentId': 'child'},
      original,
    );
    expect(cycle['ok'], isFalse);
    expect((cycle['error'] as Map)['code'], 'parent_cycle');
    final self = SceneToolRegistry.execute(
      'set_parent',
      <String, Object?>{'id': 'child', 'parentId': 'child'},
      original,
    );
    expect((self['error'] as Map)['code'], 'parent_cycle');

    final nested = SceneToolRegistry.execute(
      'add_node',
      <String, Object?>{
        'index': 2,
        'node': <String, Object?>{
          'id': 'bad',
          'type': 'sprite',
          'name': 'Bad',
          'x': 0,
          'y': 0,
          'points': <Object?>[
            <String, Object?>{'x': 0, 'y': 0, 'extra': true},
            <String, Object?>{'x': 10, 'y': 0},
            <String, Object?>{'x': 0, 'y': 10},
          ],
        },
      },
      original,
    );
    expect(nested['ok'], isFalse);
    expect(original.toJson(), before);
  });

  test('set_scene_lighting rejects non-finite light and out-of-range ambient',
      () {
    final original = registrySample();
    final before = original.toJson();
    final bad = <Map<String, Object?>>[
      SceneToolRegistry.execute(
        'set_scene_lighting',
        <String, Object?>{
          'lightX': double.nan,
          'lightY': 0.5,
          'lightZ': 0.2,
          'ambient': 0.6,
        },
        original,
      ),
      SceneToolRegistry.execute(
        'set_scene_lighting',
        <String, Object?>{
          'lightX': 0.2,
          'lightY': double.infinity,
          'lightZ': 0.2,
          'ambient': 0.6,
        },
        original,
      ),
      SceneToolRegistry.execute(
        'set_scene_lighting',
        <String, Object?>{
          'lightX': 0.2,
          'lightY': 0.5,
          'lightZ': 0.2,
          'ambient': 1.5,
        },
        original,
      ),
      SceneToolRegistry.execute(
        'set_scene_lighting',
        <String, Object?>{
          'lightX': 0.2,
          'lightY': 0.5,
          'lightZ': 0.2,
          'ambient': -0.1,
        },
        original,
      ),
    ];
    for (final response in bad) {
      expect(response['ok'], isFalse, reason: response.toString());
      expect(response['error'], isA<Map>());
      expect(response.containsKey('doc'), isFalse);
    }
    expect(original.toJson(), before);
  });
}
