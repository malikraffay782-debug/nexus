import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/features/workspace/scene/scene_code_bridge.dart';
import 'package:nexus_studio/features/workspace/scene/scene_edit_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/widgets/workspace_scene_tab.dart';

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
  TestWidgetsFlutterBinding.ensureInitialized();

  /// SceneService reads real files while widget tests run on the fake clock:
  /// real I/O only completes while the real event loop turns (inside
  /// [WidgetTester.runAsync]), and its continuations only run when the fake
  /// microtask queue is flushed (a fake [WidgetTester.pump]). Alternate the
  /// two until the load has had time to finish.
  Future<void> ioCycles(WidgetTester tester, {int cycles = 25}) async {
    for (var i = 0; i < cycles; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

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

  test('malformed JSON is structured and does not drop the next valid line',
      () {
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
    const json = '{"tool":"move_node","args":{"id":"child","x":90,"y":100}}';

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

  test('legacy space-separated commands keep their original parser behavior',
      () {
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

  test(
      'requests queued for a previous project are dropped when the next editor binds',
      () {
    final editorA = SceneEditController();
    final bridge = SceneBridgeController(editor: editorA);
    final editorB = SceneEditController();
    addTearDown(() {
      bridge.dispose();
      editorA.dispose();
      editorB.dispose();
    });

    // Project A: no document bound yet — the request queues instead of
    // executing (the pre-Phase-4C contract: never execute early).
    bridge.ingestOutput(
      '@nexus:cmd {"tool":"move_node","args":{"id":"child","x":77,"y":88}}\n',
    );
    expect(bridge.drainToolResults(), isEmpty);
    expect(editorA.undoCount, 0);

    // Project B's tab binds a different editor (keyed tab recreation), which
    // advances the epoch, then its document binds. The queued A request must
    // be consumed as an explicit stale_epoch error — never executed against
    // B (where `child` exists, so a wrong apply would commit history and
    // report a different response entirely).
    bridge.bindSceneEditor(editorB);
    editorB.bindDoc(bridgeSample());
    expect(bridge.flushToolRequests(), isTrue);
    final results = bridge.drainToolResults();
    expect(results, hasLength(1));
    expect(results.single.ok, isFalse);
    final error = results.single.response['error'] as Map;
    expect(error['code'], 'stale_epoch');
    expect(editorB.doc!.nodes.last.x, 10, reason: 'B must be untouched');
    expect(editorB.undoCount, 0);
    expect(editorB.dirty, isFalse);

    // Explicit scene switch / output reset advances the epoch too.
    final before = bridge.epoch;
    bridge.advanceEpoch();
    expect(bridge.epoch, before + 1);
    bridge.resetOutputCursor();
    expect(bridge.epoch, before + 2);
  });

  test(
      'same-epoch requests still flush: split-chunk line queued pre-bind, fresh line after',
      () {
    final edit = SceneEditController();
    final bridge = SceneBridgeController(editor: edit);
    addTearDown(() {
      bridge.dispose();
      edit.dispose();
    });

    // B30-style split chunk while no document is bound: the request must
    // wait in the queue — not execute, not drop.
    const json = '{"tool":"move_node","args":{"id":"child","x":90,"y":100}}';
    bridge.ingestOutput('@nexus:cmd ${json.substring(0, 24)}');
    bridge.ingestOutput('${json.substring(24)}\n');
    expect(bridge.drainToolResults(), isEmpty);
    expect(edit.doc, isNull);

    // First document binds at the same epoch → the queued request applies.
    edit.bindDoc(bridgeSample());
    expect(bridge.flushToolRequests(), isTrue);
    final results = bridge.drainToolResults();
    expect(results, hasLength(1));
    expect(results.single.ok, isTrue, reason: '${results.single.response}');
    expect(edit.doc!.nodes.last.x, 90);
    expect(edit.doc!.nodes.last.y, 100);
    expect(edit.undoCount, 1);

    // A fresh same-epoch request applies immediately (ingest-time flush).
    bridge.ingestOutput(
      '@nexus:cmd {"tool":"move_node","args":{"id":"child","x":10,"y":20}}\n',
    );
    final next = bridge.drainToolResults();
    expect(next, hasLength(1));
    expect(next.single.ok, isTrue, reason: '${next.single.response}');
    expect(edit.doc!.nodes.last.x, 10);
    expect(edit.doc!.nodes.last.y, 20);
    expect(edit.undoCount, 2);
  });

  testWidgets(
      'project switch drops queued requests; same-epoch requests for the new project still apply',
      (tester) async {
    final dirA = Directory.systemTemp.createTempSync('nexus_bridge_proj_a_');
    final dirB = Directory.systemTemp.createTempSync('nexus_bridge_proj_b_');
    addTearDown(() {
      try {
        dirA.deleteSync(recursive: true);
      } catch (_) {}
      try {
        dirB.deleteSync(recursive: true);
      } catch (_) {}
    });
    // Project A has no scenes: its load can never bind a document, so a
    // request queued while it is active is deterministic to observe no
    // matter when the real I/O completes. Project B has one scene with a
    // distinctive node.
    Directory('${dirB.path}/scenes').createSync(recursive: true);
    final docB = SceneDoc(name: 'main', nodes: const [
      SceneNode(id: 'only_in_b', type: 'sprite', name: 'B node', x: 5, y: 6),
    ]);
    File('${dirB.path}/scenes/main.json')
        .writeAsStringSync(docB.encodePretty());

    // The tab's chrome targets phones: match the app's real ~360×800
    // logical surface (see workspace_scene_tab_gpu_play_test).
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    // Same shape as WorkspaceScreen builds it — including the per-project
    // key, which is what turns a project switch into a full tab recreation
    // (new State, new editor, bindSceneEditor replacement → epoch bump).
    Future<void> pumpTab(String projectPath) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkspaceSceneTab(
                key: ValueKey('scene-$projectPath'),
                projectPath: projectPath,
                bridge: bridge,
                initialRenderMode: 'soft',
              ),
            ),
          ),
        );

    await pumpTab(dirA.path);
    // First mount never bumps the epoch (the Scene tab mounts lazily, so a
    // run may legitimately queue before the tab exists) — this request
    // queues under epoch 0 with no document bound.
    expect(bridge.epoch, 0);
    bridge.ingestOutput(
      '@nexus:cmd {"tool":"move_node","args":{"id":"only_in_b","x":77,"y":88}}\n',
    );
    expect(bridge.drainToolResults(), isEmpty);

    // Project switch: the keyed tab is recreated, its initState binds a
    // different editor (epoch bump), and the queued A request must be
    // dropped when B's document binds — never applied to B (which contains
    // `only_in_b`, so a wrong apply would succeed loudly).
    await pumpTab(dirB.path);
    await ioCycles(tester);

    final drops = bridge.drainToolResults();
    expect(drops, hasLength(1));
    expect(drops.single.ok, isFalse);
    expect((drops.single.response['error'] as Map)['code'], 'stale_epoch');
    expect(bridge.epoch, greaterThan(0));

    // Same-epoch requests for project B still flush normally.
    bridge.ingestOutput(
      '@nexus:cmd {"tool":"move_node","args":{"id":"only_in_b","x":40,"y":50}}\n',
    );
    final applied = bridge.drainToolResults();
    expect(applied, hasLength(1));
    expect(applied.single.ok, isTrue, reason: '${applied.single.response}');
    final doc = applied.single.response['doc'] as Map;
    final nodes = (doc['nodes'] as List).cast<Map>();
    expect(nodes.first['id'], 'only_in_b');
    expect((nodes.first['x'] as num).toDouble(), 40);
    expect((nodes.first['y'] as num).toDouble(), 50);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
