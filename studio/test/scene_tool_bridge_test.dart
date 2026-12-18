import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_code_bridge.dart';
import 'package:nexus_studio/features/workspace/scene/scene_edit_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';

SceneDoc bridgeSample() => const SceneDoc(
      name: 'bridge-tools',
      nodes: [
        SceneNode(id: 'parent', type: 'sprite', name: 'Parent', x: 0, y: 0),
        SceneNode(
          id: 'child',
          type: 'sprite',
          name: 'Child',
          x: 10,
          y: 20,
          parentId: 'parent',
        ),
      ],
    );

void main() {
  test('JSON cmd executes through the registry and records editor history', () {
    final edit = SceneEditController()..bindDoc(bridgeSample());
    final bridge = SceneBridgeController(editor: edit);
    addTearDown(() {
      bridge.dispose();
      edit.dispose();
    });

    bridge.ingestOutput(
      '@nexus:cmd {"tool":"move_node","args":{"id":"child","x":70,"y":80}}\n',
    );

    expect(edit.doc!.nodes.last.x, 70);
    expect(edit.doc!.nodes.last.y, 80);
    expect(edit.canUndo, isTrue);
    final results = bridge.drainToolResults();
    expect(results, hasLength(1));
    expect(results.single.ok, isTrue);
    expect(results.single.response['doc'], isA<Map>());

    expect(edit.undo(), isTrue);
    expect(edit.doc!.nodes.last.x, 10);
    expect(edit.redo(), isTrue);
    expect(edit.doc!.nodes.last.x, 70);
  });

  test('malformed JSON is structured and does not drop the next valid line', () {
    final edit = SceneEditController()..bindDoc(bridgeSample());
    final bridge = SceneBridgeController(editor: edit);
    addTearDown(() {
      bridge.dispose();
      edit.dispose();
    });

    bridge.ingestOutput(
      '@nexus:cmd {"tool":\n'
      '@nexus:add_score 4\n'
      '@nexus:cmd {"tool":"remove_node","args":{"id":"child"}}\n',
    );

    final results = bridge.drainToolResults();
    expect(results, hasLength(2));
    expect(results.first.ok, isFalse);
    expect(results.first.response['error'], isA<Map>());
    expect(results.last.ok, isTrue);
    expect(edit.doc!.nodes.where((n) => n.id == 'child'), isEmpty);
    final legacy = bridge.drain();
    expect(legacy, hasLength(1));
    expect(legacy.single.kind, SceneBridgeKind.addScore);
    expect(legacy.single.intValue, 4);
  });

  test('JSON command split across chunks is carried without duplication', () {
    final edit = SceneEditController()..bindDoc(bridgeSample());
    final bridge = SceneBridgeController(editor: edit);
    addTearDown(() {
      bridge.dispose();
      edit.dispose();
    });
    const json =
        '{"tool":"move_node","args":{"id":"child","x":90,"y":100}}';

    bridge.ingestOutput('@nexus:cmd ${json.substring(0, 24)}');
    expect(bridge.drainToolResults(), isEmpty);
    expect(edit.doc!.nodes.last.x, 10);

    bridge.ingestOutput('${json.substring(24)}\n');
    expect(bridge.drainToolResults(), hasLength(1));
    expect(edit.doc!.nodes.last.x, 90);
    expect(edit.doc!.nodes.last.y, 100);

    bridge.ingestOutput('');
    expect(bridge.drainToolResults(), isEmpty);
  });

  test('large JSON payloads survive the legacy carry bound', () {
    final edit = SceneEditController()..bindDoc(bridgeSample());
    final bridge = SceneBridgeController(editor: edit);
    addTearDown(() {
      bridge.dispose();
      edit.dispose();
    });
    final json = jsonEncode(<String, Object?>{
      'tool': 'add_node',
      'args': <String, Object?>{
        'index': 2,
        'node': <String, Object?>{
          'id': 'large',
          'type': 'sprite',
          'name': 'x' * 5000,
          'x': 1,
          'y': 2,
        },
      },
    });

    bridge.ingestOutput('@nexus:cmd ${json.substring(0, 5000)}');
    bridge.ingestOutput('${json.substring(5000)}\n');

    final results = bridge.drainToolResults();
    expect(results, hasLength(1));
    expect(results.single.ok, isTrue, reason: '${results.single.response}');
    expect(edit.doc!.nodes.where((n) => n.id == 'large'), hasLength(1));
  });

  test('existing SceneCommand JSON is accepted through the same validator', () {
    final event = SceneBridgeParser.parseLineEvent(
      '@nexus:cmd {"type":"moveNode","id":"child","x":70,"y":80}',
    );
    expect(event.error, isNull);
    expect(event.tool?.toolName, 'move_node');
    expect(event.tool?.args['x'], 70);
  });

  test('legacy space-separated commands keep their original parser behavior', () {
    final commands = SceneBridgeParser.parseLines(
      '@nexus:gravity 680\n'
      '@nexus:steer 0.5 -0.25 1\n'
      '@nexus:move Player 120 340 12\n'
      '@nexus:add_score 3\n',
    );
    expect(commands, hasLength(4));
    expect(commands[0].kind, SceneBridgeKind.gravity);
    expect(commands[1].kind, SceneBridgeKind.steer);
    expect(commands[2].target, 'Player');
    expect(commands[3].intValue, 3);
  });
}
