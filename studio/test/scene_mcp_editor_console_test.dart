import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_edit_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mcp_adapter.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_mcp_console.dart';

Map<String, Object?> move(String id) => {
  'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call',
  'params': {'name': 'move_node', 'arguments': {'id': id, 'x': 50, 'y': 60}},
};

void main() {
  test('bound MCP uses history and failures do not alter editor state', () {
    final edit = SceneEditController()..bindDoc(const SceneDoc(name: 'test', nodes: [
      SceneNode(id: 'a', type: 'sprite', name: 'A', x: 1, y: 2),
    ]));
    final adapter = SceneMcpAdapter(documentProvider: () => edit.doc, executeTool: edit.executeTool);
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

  testWidgets('phone console samples, mutation, undo and disposal', (tester) async {
    try {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final edit = SceneEditController()..bindDoc(const SceneDoc(name: 'test', nodes: [
      SceneNode(id: 'a', type: 'sprite', name: 'A', x: 1, y: 2),
    ]));
    var open = false;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(
      builder: (context, setState) => Column(children: [
        TextButton(onPressed: () => setState(() => open = !open), child: const Text('MCP console')),
        TextButton(onPressed: edit.undo, child: const Text('Undo')),
        if (open) Expanded(child: SceneMcpConsole(controller: edit)),
      ]),
    ))));
    await tester.tap(find.text('MCP console')); await tester.pumpAndSettle();
    await tester.tap(find.text('tools/list')); await tester.tap(find.text('Send')); await tester.pump();
    expect(tester.widget<SelectableText>(find.byKey(const Key('mcp_transcript'))).data, contains('inputSchema'));
    await tester.tap(find.text('get_scene_summary')); await tester.tap(find.text('Send')); await tester.pump();
    expect(tester.widget<SelectableText>(find.byKey(const Key('mcp_transcript'))).data, contains('nodeCount'));
    await tester.enterText(find.byKey(const Key('mcp_request')), jsonEncode(move('a')));
    tester.testTextInput.hide();
    await tester.tap(find.text('Send')); await tester.pump();
    expect(edit.doc!.nodes.first.x, 50);
    await tester.tap(find.text('Undo')); await tester.pump();
    expect(edit.doc!.nodes.first.x, 1);
    await tester.tap(find.text('MCP console')); await tester.pumpAndSettle();
    expect(find.byType(SceneMcpConsole), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    edit.dispose();
    } catch (error, stack) {
      // Keep test diagnostics visible in the CI summary.
      print('Error details: $error $stack');
      rethrow;
    }
  });
}
