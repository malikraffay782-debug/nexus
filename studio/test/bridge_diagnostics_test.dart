import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:nexus_studio/features/workspace/run/run_session.dart';
import 'package:nexus_studio/features/workspace/scene/scene_code_bridge.dart';
import 'package:nexus_studio/features/workspace/scene/scene_edit_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/widgets/bridge_diagnostics.dart';
import 'package:nexus_studio/features/workspace/widgets/workspace_output_tab.dart';

/// Deterministic coverage for the structured Bridge diagnostics section:
/// rendering with accurate counts/codes, bounded memory (entry caps),
/// Clear/reset, 360 px + keyboard-inset layout safety, clean dispose, and
/// the legacy `@nexus:` cross-project drop on the keyed-switch seam.

SceneDoc diagDoc() => const SceneDoc(
      name: 'diagnostics',
      nodes: [
        SceneNode(id: 'child', type: 'sprite', name: 'Child', x: 10, y: 20),
      ],
    );

const RunSessionState finishedState = RunSessionState(
  phase: RunPhase.finished,
  stdout: 'run output',
);

/// Pumps the Output tab under a phone viewport with explicit view insets
/// (the same injection pattern as scene_mcp_editor_console_test).
Widget outputApp({
  EdgeInsets viewInsets = EdgeInsets.zero,
  BridgeDiagnosticsStore? diagnostics,
}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(viewInsets: viewInsets),
        child: Scaffold(
          body: WorkspaceOutputTab(
            state: finishedState,
            diagnostics: diagnostics,
            onStop: () {},
            onClear: () {},
          ),
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BridgeDiagnosticsStore', () {
    test('entry cap drops the oldest entries and keeps counts accurate', () {
      final bridge = SceneBridgeController();
      final store = BridgeDiagnosticsStore(maxEntries: 3);
      // Attached with NO widget mounted: the consumer drains on the bridge
      // notification alone, so the controller queue stays empty even while
      // the Output tab page is inactive.
      store.attach(bridge);
      addTearDown(() {
        store.dispose();
        bridge.dispose();
      });

      // Two parse errors first, then three envelope errors. With a cap of
      // three the two parse errors must be gone (oldest dropped first).
      bridge.ingestOutput(
        '@nexus:cmd {first\n'
        '@nexus:cmd {second\n'
        '@nexus:cmd {"a":1}\n'
        '@nexus:cmd {"a":2}\n'
        '@nexus:cmd {"a":3}\n',
      );

      expect(store.entries, hasLength(3));
      expect(store.okCount, 0);
      expect(store.errorCount, 3);
      expect(
        store.entries.every((e) => e.codeLabel == 'invalid_envelope'),
        isTrue,
        reason: 'the two oldest (invalid_json) entries must have been dropped',
      );
      // The controller-side queue was drained into the store: nothing leaks
      // in the bridge even though no widget was ever pumped.
      expect(bridge.drainToolResults(), isEmpty);
    });

    test('controller queue is bounded even with no consumer attached', () {
      final bridge = SceneBridgeController();
      addTearDown(bridge.dispose);

      // Line 0 is invalid_json; lines 1..149 are invalid_envelope. Without
      // a consumer the queue must still cap at maxPendingToolResults and
      // drop the oldest — line 0 is the proof.
      final lines = StringBuffer('@nexus:cmd {broken\n');
      for (var i = 1; i < 150; i++) {
        lines.write('@nexus:cmd {"a":$i}\n');
      }
      bridge.ingestOutput(lines.toString());

      final results = bridge.drainToolResults();
      expect(results, hasLength(SceneBridgeController.maxPendingToolResults));
      expect(results.first.codeLabel, 'invalid_envelope');
      expect(
        results.any((r) => r.codeLabel == 'invalid_json'),
        isFalse,
        reason: 'the oldest entry (line 0) must have been dropped at the cap',
      );
      expect(bridge.drainToolResults(), isEmpty);
    });
  });

  test('legacy @nexus: lines queued for one project never drain into the next',
      () {
    final editorA = SceneEditController();
    final editorB = SceneEditController();
    final bridge = SceneBridgeController(editor: editorA);
    addTearDown(() {
      bridge.dispose();
      editorA.dispose();
      editorB.dispose();
    });

    // No document bound and no consumer draining: the legacy lines queue.
    bridge.ingestOutput('@nexus:gravity 680\n@nexus:jump\n');

    // Keyed project switch: project B's tab binds while A's editor is still
    // bound (the new tab's initState runs before the old tab's dispose).
    bridge.bindSceneEditor(editorB);

    expect(
      bridge.drain(),
      isEmpty,
      reason: 'legacy lines from project A must not reach project B',
    );
    expect(bridge.epoch, greaterThan(0));

    // A rebind to the SAME editor (no project change) keeps queued lines:
    // only a real editor replacement drops them.
    bridge.ingestOutput('@nexus:score 5\n');
    bridge.bindSceneEditor(editorB);
    final kept = bridge.drain();
    expect(kept, hasLength(1));
    expect(kept.single.kind, SceneBridgeKind.addScore);
    expect(kept.single.intValue, 5);
  });

  testWidgets(
      'ok, stale_epoch, and parse-error results render with accurate counts and codes',
      (tester) async {
    final edit = SceneEditController();
    final bridge = SceneBridgeController(editor: edit);
    final store = BridgeDiagnosticsStore();
    store.attach(bridge);
    addTearDown(() {
      store.dispose();
      bridge.dispose();
      edit.dispose();
    });

    await tester.pumpWidget(outputApp(diagnostics: store));
    expect(
      find.text('Bridge'),
      findsNothing,
      reason: 'the section stays hidden while there are no entries',
    );

    // stale_epoch: queued with no document under epoch 0, the epoch then
    // advances, and the flush after the document binds drops it explicitly.
    bridge.ingestOutput(
      '@nexus:cmd {"tool":"move_node","args":{"id":"child","x":1,"y":2}}\n',
    );
    expect(store.isEmpty, isTrue, reason: 'queued, not yet executed');
    bridge.advanceEpoch();
    edit.bindDoc(diagDoc());
    bridge.flushToolRequests();

    // ok: a fresh same-epoch request executes against the bound document.
    bridge.ingestOutput(
      '@nexus:cmd {"tool":"move_node","args":{"id":"child","x":9,"y":9}}\n',
    );

    // Parse error: malformed JSON payload.
    bridge.ingestOutput('@nexus:cmd {not-json\n');

    expect(store.okCount, 1);
    expect(store.errorCount, 2);

    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Bridge'), findsOneWidget);
    expect(find.text('1 ok · 2 error'), findsOneWidget);
    expect(find.text('stale_epoch'), findsOneWidget);
    expect(find.text('invalid_json'), findsOneWidget);
    expect(find.text('ok'), findsOneWidget);
    expect(
      find.text('move_node'),
      findsOneWidget,
      reason: 'the ok entry shows its tool name',
    );
    expect(
      find.textContaining('dropped: queued in epoch 0'),
      findsOneWidget,
      reason: 'the stale entry shows its concise structured message',
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Clear empties the section and the loop keeps working',
      (tester) async {
    final bridge = SceneBridgeController();
    final store = BridgeDiagnosticsStore();
    store.attach(bridge);
    addTearDown(() {
      store.dispose();
      bridge.dispose();
    });

    bridge.ingestOutput('@nexus:cmd {boom\n');
    await tester.pumpWidget(outputApp(diagnostics: store));
    await tester.pump();
    expect(find.text('Bridge'), findsOneWidget);
    expect(store.isEmpty, isFalse);

    await tester.tap(find.text('Clear'));
    await tester.pump();

    expect(store.isEmpty, isTrue);
    expect(find.text('Bridge'), findsNothing);
    expect(find.text('Clear'), findsNothing);
    expect(tester.takeException(), isNull);

    // The consumer stays attached after Clear: new results reopen the
    // section, so the drain loop was reset — not broken.
    bridge.ingestOutput('@nexus:cmd {again\n');
    await tester.pump();
    expect(find.text('Bridge'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('zero overflow at 360px with keyboard insets; dispose is clean',
      (tester) async {
    // 360×640 logical phone.
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final bridge = SceneBridgeController();
    final store = BridgeDiagnosticsStore();
    store.attach(bridge);
    var storeDisposed = false;
    addTearDown(() {
      if (!storeDisposed) store.dispose();
      bridge.dispose();
    });

    // Enough entries to outgrow the keyboard-shrunk viewport, plus a header
    // at maximum width (Stop + exit + duration + both icon buttons).
    final noisy = StringBuffer();
    for (var i = 0; i < 12; i++) {
      noisy.write('@nexus:cmd {"a":$i}\n');
    }
    bridge.ingestOutput(noisy.toString());
    expect(store.errorCount, 12);

    final stressState = RunSessionState(
      phase: RunPhase.stopping,
      stdout: 'line\n',
      stderr: 'warn\n',
      exitCode: 9,
      startedAt: DateTime(2026, 1, 1),
      endedAt: DateTime(2026, 1, 1, 0, 0, 1),
    );
    Widget app(EdgeInsets insets) => MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(viewInsets: insets),
              child: Scaffold(
                body: WorkspaceOutputTab(
                  state: stressState,
                  diagnostics: store,
                  onStop: () {},
                  onClear: () {},
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(app(EdgeInsets.zero));
    await tester.pump();
    expect(tester.takeException(), isNull,
        reason: '360px layout with populated diagnostics must not overflow');

    // Keyboard open: Scaffold shrinks the body by 320 logical px.
    await tester.pumpWidget(app(const EdgeInsets.only(bottom: 320)));
    await tester.pump();
    expect(tester.takeException(), isNull,
        reason: 'keyboard-shrunk layout must not overflow');

    // Scroll through every entry row inside the shrunk viewport.
    await tester.drag(
        find.byType(SingleChildScrollView), const Offset(0, -300));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Very short viewport (landscape / split-screen): still zero overflow.
    tester.view.physicalSize = const Size(1080, 600); // 360×200 logical
    await tester.pumpWidget(app(EdgeInsets.zero));
    await tester.pump();
    expect(tester.takeException(), isNull,
        reason: 'short-height layout must not overflow');

    // Clean unmount: the section drops its store listener without error.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);

    // dispose() detaches from the bridge: later results never touch the
    // disposed store (a leaked listener would throw here).
    store.dispose();
    storeDisposed = true;
    bridge.ingestOutput('@nexus:cmd {after-dispose\n');
    expect(store.entries, hasLength(12));
    expect(tester.takeException(), isNull);
  });
}
