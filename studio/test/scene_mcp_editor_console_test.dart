import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_code_bridge.dart';
import 'package:nexus_studio/features/workspace/scene/scene_edit_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mcp_adapter.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/widgets/bridge_diagnostics.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_mcp_console.dart';
import 'package:nexus_studio/features/workspace/widgets/workspace_scene_tab.dart';

Map<String, Object?> move(String id) => {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'move_node',
        'arguments': {'id': id, 'x': 50, 'y': 60}
      },
    };

Map<String, Object?> toolCall(String name, Map<String, Object?> args) => {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': name, 'arguments': args},
    };

Map<String, Object?> addNode(String id) => toolCall('add_node', {
      'index': 1,
      'node': <String, Object?>{
        'id': id,
        'type': 'sprite',
        'name': 'Node $id',
        'x': 10,
        'y': 20
      },
    });

/// True only for a protocol response whose tool result reports success.
bool toolSucceeded(Map<String, Object?>? response) {
  final result = response?['result'];
  return result is Map && result['isError'] == false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// SceneService does real file IO while widget tests run on the fake clock:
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

  test('bound MCP uses history and failures do not alter editor state', () {
    final edit = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'test', nodes: [
        SceneNode(id: 'a', type: 'sprite', name: 'A', x: 1, y: 2),
      ]));
    final adapter = SceneMcpAdapter(
        documentProvider: () => edit.doc, executeTool: edit.executeTool);
    final before = jsonEncode(edit.doc!.toJson());
    final revision = edit.revision;
    final response = adapter.handle(move('a'))!;
    expect((response['result'] as Map)['isError'], false);
    final after = jsonEncode(edit.doc!.toJson());
    expect(after, isNot(before));
    expect(edit.dirty, isTrue);
    expect(edit.undoCount, 1);
    expect(edit.revision, revision + 1);
    expect(edit.undo(), isTrue);
    expect(jsonEncode(edit.doc!.toJson()), before);
    edit.markClean();
    final failureRevision = edit.revision;
    final failed = adapter.handle(move('missing'))!;
    expect((failed['result'] as Map)['isError'], true);
    expect(jsonEncode(edit.doc!.toJson()), before);
    expect(edit.dirty, isFalse);
    expect(edit.undoCount, 0);
    expect(edit.redoCount, 1);
    expect(edit.revision, failureRevision);
    expect(edit.redo(), isTrue);
    expect(jsonEncode(edit.doc!.toJson()), after);
    edit.dispose();
  });

  testWidgets('MCP calls share the bounded Bridge diagnostics history',
      (tester) async {
    final edit = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'test', nodes: []));
    final store = BridgeDiagnosticsStore();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SceneMcpConsole(controller: edit, diagnostics: store))));
    await tester.enterText(find.byKey(const Key('mcp_request')),
        jsonEncode(toolCall('get_scene_summary', {})));
    await tester.tap(find.text('Send'));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('mcp_request')),
        jsonEncode(toolCall('add_node', {})));
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(store.entries, hasLength(2));
    expect(store.okCount, 1);
    expect(store.errorCount, 1);
    expect(store.entries.first.source, 'MCP');
    expect(store.entries.first.codeLabel, 'ok');
    expect(store.entries.last.source, 'MCP');
    expect(store.entries.last.ok, isFalse);
    expect(store.entries.last.codeLabel, 'invalid_arguments');
    expect(store.entries.last.message, contains('add_node'));
    store.clear();
    expect(store.entries, isEmpty);
    expect(store.okCount, 0);
    expect(store.errorCount, 0);
    await tester.pumpWidget(const SizedBox());
    store.dispose();
    edit.dispose();
  });

  testWidgets('console fits 360px phone with keyboard inset and short screen',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final edit = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'test', nodes: []));
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
      data: const MediaQueryData(
          size: Size(360, 200), viewInsets: EdgeInsets.only(bottom: 320)),
      child: Scaffold(body: SceneMcpConsole(controller: edit)),
    )));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    edit.dispose();
  });

  testWidgets('phone console samples, mutation, undo and disposal',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final edit = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'test', nodes: [
        SceneNode(id: 'a', type: 'sprite', name: 'A', x: 1, y: 2),
      ]));
    var open = false;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: StatefulBuilder(
      builder: (context, setState) => Column(children: [
        TextButton(
            onPressed: () => setState(() => open = !open),
            child: const Text('MCP console')),
        TextButton(onPressed: edit.undo, child: const Text('Undo')),
        if (open) Expanded(child: SceneMcpConsole(controller: edit)),
      ]),
    ))));
    await tester.tap(find.text('MCP console'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('tools/list'));
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(
        tester
            .widget<SelectableText>(find.byKey(const Key('mcp_transcript')))
            .data,
        contains('inputSchema'));
    await tester.tap(find.text('get_scene_summary'));
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(
        tester
            .widget<SelectableText>(find.byKey(const Key('mcp_transcript')))
            .data,
        contains('nodeCount'));
    await tester.enterText(
        find.byKey(const Key('mcp_request')), jsonEncode(move('a')));
    tester.testTextInput.hide();
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(edit.doc!.nodes.first.x, 50);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(edit.doc!.nodes.first.x, 1);
    await tester.tap(find.text('MCP console'));
    await tester.pumpAndSettle();
    expect(find.byType(SceneMcpConsole), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    edit.dispose();
  });

  test(
      'valid add_node and move_node via MCP commit history with exact undo and redo',
      () {
    final edit = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'test', nodes: [
        SceneNode(id: 'a', type: 'sprite', name: 'A', x: 1, y: 2),
      ]));
    final adapter = SceneMcpAdapter(
        documentProvider: () => edit.doc, executeTool: edit.executeTool);
    final before = jsonEncode(edit.doc!.toJson());
    final revision = edit.revision;
    expect(edit.dirty, isFalse);
    expect(edit.undoCount, 0);
    expect(edit.redoCount, 0);

    // (1) add_node via MCP: one history entry, dirty, revision bump.
    final addResponse = adapter.handle(addNode('b'))!;
    expect(toolSucceeded(addResponse), isTrue);
    expect(edit.doc!.nodes.length, 2);
    expect(edit.doc!.nodes[1].id, 'b');
    expect(edit.dirty, isTrue);
    expect(edit.undoCount, 1);
    expect(edit.redoCount, 0);
    expect(edit.revision, revision + 1);
    final afterAdd = jsonEncode(edit.doc!.toJson());

    // (2) move_node via MCP: second history entry.
    final moveResponse = adapter.handle(move('a'))!;
    expect(toolSucceeded(moveResponse), isTrue);
    expect(edit.doc!.nodes.first.x, 50);
    expect(edit.dirty, isTrue);
    expect(edit.undoCount, 2);
    expect(edit.revision, revision + 2);
    final afterMove = jsonEncode(edit.doc!.toJson());
    expect(afterMove, isNot(afterAdd));

    // (3) Undo restores the exact prior documents, step by step.
    expect(edit.undo(), isTrue);
    expect(jsonEncode(edit.doc!.toJson()), afterAdd);
    expect(edit.undo(), isTrue);
    expect(jsonEncode(edit.doc!.toJson()), before);

    // (4) Redo reapplies both mutations byte-for-byte.
    expect(edit.redo(), isTrue);
    expect(jsonEncode(edit.doc!.toJson()), afterAdd);
    expect(edit.redo(), isTrue);
    expect(jsonEncode(edit.doc!.toJson()), afterMove);
    expect(edit.dirty, isTrue);

    // (5) A fresh MCP edit after an undo clears the redo stack.
    expect(edit.undo(), isTrue);
    expect(edit.redoCount, 1);
    final third = adapter.handle(move('a'))!;
    expect(toolSucceeded(third), isTrue);
    expect(edit.redoCount, 0);
    expect(edit.undoCount, 2);
    expect(jsonEncode(edit.doc!.toJson()), afterMove);

    // (6) The MCP path respects the 100-deep history cap.
    for (var i = 0; i < SceneEditController.historyLimit + 5; i++) {
      final response = adapter.handle(move('a'))!;
      expect(toolSucceeded(response), isTrue, reason: 'move #$i');
    }
    expect(edit.undoCount, SceneEditController.historyLimit);
    expect(edit.dirty, isTrue);
    edit.dispose();
  });

  test('failed MCP calls leave doc, dirty flag and undo/redo stacks untouched',
      () {
    final edit = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'test', nodes: [
        SceneNode(id: 'a', type: 'sprite', name: 'A', x: 1, y: 2),
        SceneNode(id: 'b', type: 'sprite', name: 'B', x: 3, y: 4),
      ]));
    final adapter = SceneMcpAdapter(
        documentProvider: () => edit.doc, executeTool: edit.executeTool);

    // Non-trivial baseline: one real edit, undone, then marked clean — so
    // both history stacks and the dirty flag are populated (or deliberately
    // empty) and every failure below must leave ALL of it byte-identical.
    expect(toolSucceeded(adapter.handle(move('a'))), isTrue);
    expect(edit.undo(), isTrue);
    edit.markClean();
    expect(edit.dirty, isFalse);

    final docJson = jsonEncode(edit.doc!.toJson());
    final undoCount = edit.undoCount;
    final redoCount = edit.redoCount;
    final revision = edit.revision;

    // (1) Invalid JSON — protocol parse error, nothing decoded.
    final parseError = adapter.handleRaw('{oops');
    expect(parseError, isNotNull);
    expect(parseError, contains('-32700'));

    // (2) Schema error — missing required `y`.
    final schemaError = adapter
        .handle(toolCall('move_node', <String, Object?>{'id': 'a', 'x': 1}))!;
    expect(jsonEncode(schemaError), contains('-32602'));

    // (3) Unknown tool name.
    final unknownTool =
        adapter.handle(toolCall('ghost_tool', const <String, Object?>{}))!;
    expect(jsonEncode(unknownTool), contains('-32602'));

    // (4) Parent cycle — self-parent rejected at decode time.
    final cycle = adapter.handle(
        toolCall('set_parent', <String, Object?>{'id': 'a', 'parentId': 'a'}))!;
    expect(jsonEncode(cycle), contains('parent_cycle'));

    // (5) Document-dependent failure — missing node, reported as isError.
    final missing = adapter.handle(move('missing'))!;
    expect(toolSucceeded(missing), isFalse);
    expect(jsonEncode(missing), contains('missing_node'));

    // Every failure left the document, dirty flag and both stacks untouched.
    expect(jsonEncode(edit.doc!.toJson()), docJson);
    expect(edit.dirty, isFalse);
    expect(edit.undoCount, undoCount);
    expect(edit.redoCount, redoCount);
    expect(edit.revision, revision);

    // The controller is not wedged: a valid call still commits normally.
    final ok = adapter.handle(move('b'))!;
    expect(toolSucceeded(ok), isTrue);
    expect(edit.doc!.nodes[1].x, 50);
    expect(edit.dirty, isTrue);
    expect(edit.undoCount, undoCount + 1);
    expect(edit.redoCount, 0); // new edit clears redo
    edit.dispose();
  });

  testWidgets(
      'scene switch rebinds the console target without cross-scene edits',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final edit = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'sceneA', nodes: [
        SceneNode(id: 'a', type: 'sprite', name: 'A', x: 1, y: 2),
      ]));
    final sceneABefore = jsonEncode(edit.doc!.toJson());
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SceneMcpConsole(controller: edit))));

    Future<void> send(Map<String, Object?> request) async {
      await tester.enterText(
          find.byKey(const Key('mcp_request')), jsonEncode(request));
      tester.testTextInput.hide();
      await tester.tap(find.text('Send'));
      await tester.pump();
    }

    String transcript() =>
        tester
            .widget<SelectableText>(find.byKey(const Key('mcp_transcript')))
            .data ??
        '';

    // Edit scene A through the console.
    await send(move('a'));
    expect(edit.doc!.name, 'sceneA');
    expect(edit.doc!.nodes.first.x, 50);
    expect(edit.undoCount, 1);
    expect(edit.dirty, isTrue);
    final sceneAAfter = jsonEncode(edit.doc!.toJson());
    expect(sceneAAfter, isNot(sceneABefore));
    // The document actually bound when the switch happens — post-switch
    // calls must never mutate this object (guards in-place mutation too).
    final docA = edit.doc!;

    // Scene switch: the tab rebinds the SAME controller to the new document,
    // exactly like SceneEditController.bindDoc does after a scene load.
    edit.bindDoc(const SceneDoc(name: 'sceneB', nodes: [
      SceneNode(id: 'b', type: 'sprite', name: 'B', x: 7, y: 8),
    ]));
    expect(edit.undoCount, 0, reason: 'history must not leak across scenes');
    expect(edit.redoCount, 0);
    expect(edit.dirty, isFalse);
    final sceneBBefore = jsonEncode(edit.doc!.toJson());
    final docB = edit.doc!;

    // A stale request naming scene A's node must fail against scene B and
    // leave scene B byte-identical (no new document instance either).
    await send(move('a'));
    expect(transcript(), contains('missing_node'));
    expect(identical(edit.doc, docB), isTrue,
        reason: 'a failed call must not commit a new document');
    expect(jsonEncode(edit.doc!.toJson()), sceneBBefore);
    expect(edit.undoCount, 0);
    expect(edit.dirty, isFalse);

    // A fresh request edits scene B only.
    await send(move('b'));
    expect(edit.doc!.name, 'sceneB');
    expect(edit.doc!.nodes.first.x, 50);
    expect(edit.undoCount, 1);
    expect(edit.dirty, isTrue);

    // Scene A's document was never touched by post-switch calls, and undo
    // rolls back scene B only.
    expect(jsonEncode(docA.toJson()), sceneAAfter);
    expect(edit.undo(), isTrue);
    expect(edit.doc!.nodes.first.x, 7);
    expect(jsonEncode(docA.toJson()), sceneAAfter);

    await tester.pumpWidget(const SizedBox.shrink());
    edit.dispose();
  });

  testWidgets('console rebinds when its controller instance changes',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final first = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'first', nodes: [
        SceneNode(id: 'a', type: 'sprite', name: 'A', x: 1, y: 2),
      ]));
    final second = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'second', nodes: [
        SceneNode(id: 'a', type: 'sprite', name: 'A', x: 9, y: 9),
      ]));
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SceneMcpConsole(controller: first))));

    Future<void> send() async {
      await tester.enterText(
          find.byKey(const Key('mcp_request')), jsonEncode(move('a')));
      tester.testTextInput.hide();
      await tester.tap(find.text('Send'));
      await tester.pump();
    }

    await send();
    expect(first.doc!.nodes.first.x, 50);
    expect(first.undoCount, 1);
    expect(second.doc!.nodes.first.x, 9);

    // Same widget position, new controller: the State survives and
    // didUpdateWidget must rebind the adapter — otherwise the next call
    // would execute against the OLD controller.
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SceneMcpConsole(controller: second))));
    await send();
    expect(second.doc!.nodes.first.x, 50,
        reason: 'MCP edit must land on the newly bound controller');
    expect(second.undoCount, 1);
    expect(first.undoCount, 1, reason: 'old controller must not receive edits');
    expect(first.doc!.nodes.first.x, 50);

    await tester.pumpWidget(const SizedBox.shrink());
    first.dispose();
    second.dispose();
  });

  testWidgets('MCP edit and Undo each force a GPU resync', (tester) async {
    const channel = MethodChannel('com.nexus/gl_scene');
    final calls = <MethodCall>[];
    final projectDir = Directory.systemTemp.createTempSync('nexus_mcp_gpu_');
    addTearDown(() {
      try {
        projectDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    Directory('${projectDir.path}/scenes').createSync(recursive: true);
    File('${projectDir.path}/scenes/main.json')
        .writeAsStringSync(SceneDoc.starter('main').encodePretty());

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'create':
          return 7;
        case 'status':
          return <String, Object?>{'ready': true, 'error': null};
        default:
          return null;
      }
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    int syncCount() => calls.where((c) => c.method == 'syncFrame').length;

    // The tab's chrome targets phones: 360×800 logical like the app.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: WorkspaceSceneTab(
          projectPath: projectDir.path,
          initialRenderMode: 'gpu',
        ),
      ),
    ));
    // Load the scene and let the GPU auto-start finish (real file IO).
    await ioCycles(tester);
    expect(find.text('MCP console'), findsOneWidget,
        reason: 'scene must be loaded before the console can open');
    expect(syncCount(), greaterThan(0),
        reason: 'GPU auto-start synced the loaded scene');

    // Apply an MCP mutation through the console.
    await tester.tap(find.text('MCP console'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const Key('mcp_request')), jsonEncode(move('n_crate_a')));
    tester.testTextInput.hide();
    final afterLoad = syncCount();
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(
        tester
            .widget<SelectableText>(find.byKey(const Key('mcp_transcript')))
            .data,
        contains('move_node ok'),
        reason: 'the MCP mutation must have succeeded before measuring syncs');
    await ioCycles(tester, cycles: 10);
    expect(syncCount(), greaterThan(afterLoad),
        reason: 'MCP edit must force a GPU resync');

    // Undo from the stage toolbar must force a second resync — the revision
    // changes even though the restored content hash matches an earlier frame.
    await tester.tap(find.text('Close MCP console'));
    await tester.pumpAndSettle();
    final afterEdit = syncCount();
    await tester.tap(find.byKey(const ValueKey('scene-undo')));
    await tester.pump();
    await ioCycles(tester, cycles: 10);
    expect(syncCount(), greaterThan(afterEdit),
        reason: 'Undo must force a GPU resync');

    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('transcript stays bounded; Clear empties and Copy shares it',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final edit = SceneEditController()
      ..bindDoc(const SceneDoc(name: 'test', nodes: [
        SceneNode(id: 'a', type: 'sprite', name: 'A', x: 1, y: 2),
      ]));
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SceneMcpConsole(controller: edit))));

    String transcript() =>
        tester
            .widget<SelectableText>(find.byKey(const Key('mcp_transcript')))
            .data ??
        '';

    // A request/response pair far larger than the cap: the console truncates
    // each side on entry and drops old entries so the joined transcript can
    // never exceed the documented 24000-char cap.
    final big = jsonEncode(<String, Object?>{
      'jsonrpc': '2.0',
      'id': List<String>.filled(20000, 'z').join(),
      'method': 'tools/list',
      'params': <String, Object?>{},
    });
    for (var i = 0; i < 3; i++) {
      await tester.enterText(find.byKey(const Key('mcp_request')), big);
      tester.testTextInput.hide();
      await tester.tap(find.text('Send'));
      await tester.pump();
      expect(transcript().length, lessThanOrEqualTo(24000),
          reason: 'send #$i must stay within the transcript cap');
    }
    expect(transcript(), contains('truncated'));

    // Copy pushes exactly the visible transcript to the clipboard.
    final clipboardCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      clipboardCalls.add(call);
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    final visible = transcript();
    expect(visible, isNotEmpty);
    await tester.tap(find.text('Copy'));
    await tester.pump();
    final setData =
        clipboardCalls.where((c) => c.method == 'Clipboard.setData');
    expect(setData, hasLength(1));
    expect((setData.single.arguments as Map)['text'], visible);

    // Clear empties the transcript and disables Copy.
    await tester.tap(find.text('Clear'));
    await tester.pump();
    expect(transcript(), isEmpty);
    expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Copy'))
            .onPressed,
        isNull);

    // Empty input is handled cleanly: a transcript note, no adapter call,
    // and the document / history stay untouched.
    await tester.enterText(find.byKey(const Key('mcp_request')), '');
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(transcript(), contains('empty input'));
    expect(edit.dirty, isFalse);
    expect(edit.undoCount, 0);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
    edit.dispose();
  });

  testWidgets(
      'phone-width keyboard and short-screen layout stays overflow-free and disposes cleanly',
      (tester) async {
    final projectDir = Directory.systemTemp.createTempSync('nexus_mcp_layout_');
    addTearDown(() {
      try {
        projectDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    Directory('${projectDir.path}/scenes').createSync(recursive: true);
    File('${projectDir.path}/scenes/main.json')
        .writeAsStringSync(SceneDoc.starter('main').encodePretty());

    // Phone width, 360×640 logical — the app's normal chrome size.
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    Future<void> pumpTab(EdgeInsets viewInsets) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(viewInsets: viewInsets),
            child: Scaffold(
              body: WorkspaceSceneTab(
                projectPath: projectDir.path,
                initialRenderMode: 'soft',
              ),
            ),
          ),
        ),
      ));
    }

    await pumpTab(EdgeInsets.zero);
    await ioCycles(tester); // real file IO for the scene load
    expect(find.text('MCP console'), findsOneWidget);
    await tester.tap(find.text('MCP console'));
    await tester.pumpAndSettle();

    // One exchange so the transcript has real height.
    await tester.enterText(
        find.byKey(const Key('mcp_request')), jsonEncode(move('n_crate_a')));
    tester.testTextInput.hide();
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(tester.takeException(), isNull,
        reason: 'phone-width console must not overflow');
    expect(
        tester
            .widget<SelectableText>(find.byKey(const Key('mcp_transcript')))
            .data,
        contains('move_node ok'));

    // Keyboard open: Scaffold shrinks the body to 640−320 = 320 logical px.
    // The console (and its populated transcript) must reflow without a
    // RenderFlex overflow.
    await pumpTab(const EdgeInsets.only(bottom: 320));
    await tester.pump();
    expect(tester.takeException(), isNull,
        reason: 'keyboard-shrunk console must not overflow');
    expect(
        tester
            .widget<SelectableText>(find.byKey(const Key('mcp_transcript')))
            .data,
        contains('move_node ok'),
        reason: 'console state must survive the inset change');

    // Very short viewport (landscape / split-screen): still zero overflow.
    tester.view.physicalSize = const Size(1080, 600); // 360×200 logical
    await pumpTab(EdgeInsets.zero);
    await tester.pump();
    expect(tester.takeException(), isNull,
        reason: 'short-height console must not overflow');

    // Clean dispose of console + tab: nothing may throw on teardown.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'MCP mutation during an in-flight scene load fails busy and never corrupts the new scene',
      (tester) async {
    final projectDir = Directory.systemTemp.createTempSync('nexus_mcp_busy_');
    addTearDown(() {
      try {
        projectDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    Directory('${projectDir.path}/scenes').createSync(recursive: true);
    // Sorted listing loads a.json first — deterministic starting scene.
    final docA = SceneDoc(name: 'a', nodes: const [
      SceneNode(id: 'node_a', type: 'sprite', name: 'A', x: 1, y: 2),
    ]);
    final docB = SceneDoc(name: 'b', nodes: const [
      SceneNode(id: 'node_b', type: 'sprite', name: 'B', x: 3, y: 4),
    ]);
    File('${projectDir.path}/scenes/a.json')
        .writeAsStringSync(docA.encodePretty());
    File('${projectDir.path}/scenes/b.json')
        .writeAsStringSync(docB.encodePretty());

    // Phone chrome, like the other tab-level tests.
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WorkspaceSceneTab(
      projectPath: projectDir.path,
      bridge: bridge,
      initialRenderMode: 'soft',
    ))));
    await ioCycles(tester); // a.json loads first (sorted listing)
    expect(find.text('MCP console'), findsOneWidget);
    await tester.tap(find.text('MCP console'));
    await tester.pumpAndSettle();

    Future<void> send(Map<String, Object?> request) async {
      await tester.enterText(
          find.byKey(const Key('mcp_request')), jsonEncode(request));
      tester.testTextInput.hide();
      await tester.tap(find.text('Send'));
      await tester.pump();
    }

    String transcript() =>
        tester
            .widget<SelectableText>(find.byKey(const Key('mcp_transcript')))
            .data ??
        '';

    final epochBefore = bridge.epoch;

    // Switch scenes: the async load is now in flight (real I/O cannot
    // complete outside ioCycles) and the epoch advances at switch start.
    await tester.tap(find.widgetWithText(ChoiceChip, 'b'));
    await tester.pump();
    expect(bridge.epoch, epochBefore + 1,
        reason: 'scene switch must advance the bridge epoch');

    // An MCP mutation during the in-flight load fails loudly instead of
    // landing on scene a and being wiped by the trailing bindDoc.
    await send(move('node_a'));
    expect(transcript(), contains('scene_busy'));
    expect(transcript(), isNot(contains('move_node ok')));
    expect(find.byIcon(Icons.circle), findsNothing,
        reason: 'nothing may be applied to the stale document (no dirty dot)');

    // The load completes: scene b binds intact — node_a gone, node_b
    // untouched — and the lock is released (a follow-up mutation works).
    await ioCycles(tester);
    await tester.tap(find.text('Clear'));
    await tester.pump();
    expect(transcript(), isEmpty);
    await tester.tap(find.text('get_scene_summary'));
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(transcript(), contains('"name":"b"'));
    expect(transcript(), contains('"nodeCount":1'));
    expect(transcript(), contains('node_b'));
    expect(transcript(), isNot(contains('node_a')),
        reason: 'scene b must not contain scene a\'s node');

    // Lock released: the same mutation now succeeds and marks the doc dirty.
    await send(move('node_b'));
    expect(transcript(), contains('move_node ok'));
    expect(find.byIcon(Icons.circle), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
