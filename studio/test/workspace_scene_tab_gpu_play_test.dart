import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_code_bridge.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/widgets/workspace_scene_tab.dart';

/// Regression test for the Scene tab's GPU sync during play.
///
/// The renderer reads frames through `_syncGpu`, driven by two listeners:
/// `_onEdit` (editor changes) and `_onPlayTick` (registered on
/// `_play.playTime` in initState). The playTime listener was removed from
/// initState by commit 398cbad, so during play only the first sync after
/// `_onPlay` ever reached the GL surface — the preview froze while the
/// simulation kept running. This test starts a play session where the
/// Player actually moves every tick and asserts that syncFrame calls keep
/// flowing from the ticker.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.nexus/gl_scene');
  final calls = <MethodCall>[];
  late Directory projectDir;
  late SceneBridgeController bridge;
  Completer<int?>? pendingCreate;

  int syncCount() => calls.where((c) => c.method == 'syncFrame').length;

  setUp(() {
    calls.clear();
    pendingCreate = null;
    projectDir = Directory.systemTemp.createTempSync('nexus_scene_tab_gpu_');
    Directory('${projectDir.path}/scenes').createSync(recursive: true);
    File('${projectDir.path}/scenes/main.json')
        .writeAsStringSync(SceneDoc.starter('main').encodePretty());
    bridge = SceneBridgeController();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'create':
          return pendingCreate?.future ?? 7;
        case 'status':
          return <String, Object?>{'ready': true, 'error': null};
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    bridge.dispose();
    try {
      projectDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// SceneService reads real files while widget tests run on the fake clock:
  /// real I/O only completes while the real event loop turns (inside
  /// [WidgetTester.runAsync]), and its continuations only run when the fake
  /// microtask queue is flushed (a fake [WidgetTester.pump]). Alternate the
  /// two until the load / checkpoint I/O has had time to finish.
  Future<void> ioCycles(WidgetTester tester, {int cycles = 25}) async {
    for (var i = 0; i < cycles; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('playTime ticks keep syncing the GPU preview while playing',
      (tester) async {
    // The binding stores the first frame exception and replaces later ones
    // with an aggregate "Multiple exceptions (N)" string, hiding the real
    // messages (they only go to the log). Collect every FlutterError here
    // so an expect failure can print them into the CI annotation.
    final collected = <String>[];
    final innerOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      // Single-line entries prefixed with "Error" — the CI annotation greps
      // test.log for that keyword, and raw assertion texts do not contain it.
      final msg = details.exception.toString().split('\n').take(6).join(' ~ ');
      final top = details.stack?.toString().split('\n').first ?? '';
      collected.add('Error collected: $msg <<< $top');
      innerOnError?.call(details);
    };

    // Surface both stored frame exceptions and collected errors as expect
    // failures (Expected/Actual/Error lines are what the CI annotation greps).
    void checkNoErrors(String phase) {
      tester.takeException(); // keep the binding's aggregate from forming
      expect(collected, isEmpty, reason: 'Error during $phase');
    }

    // The tab's chrome targets phones: inside the app it lives in the
    // WorkspaceScreen Scaffold at ~360×800 logical. The default 800×600
    // test surface with no Material ancestor produces layout/Ink errors
    // that do not exist in the product.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    try {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: WorkspaceSceneTab(
            projectPath: projectDir.path,
            bridge: bridge,
            initialRenderMode: 'gpu',
          ),
        ),
      ));
      checkNoErrors('pumpWidget');
      // Load the scene, auto-start the GPU preview, and run its status poll.
      await ioCycles(tester);
      checkNoErrors('load + GPU auto-start');
      expect(syncCount(), greaterThan(0),
          reason: 'GPU auto-start synced the loaded scene');

      // Start play with gravity + steering through the Run → Scene bridge:
      // the Player falls AND moves sideways every fixed step, so its packed
      // content key changes on every tick.
      bridge.ingestOutput('@nexus:gravity 980\n@nexus:steer 1 0\n');
      // _togglePlay reads the (absent) play-checkpoint file — real I/O.
      await ioCycles(tester, cycles: 10);
      checkNoErrors('bridge play start');

      final afterPlayStart = syncCount();
      expect(afterPlayStart, greaterThan(0), reason: 'play start reached GL');

      // Fixed-step ticks advance the Player; without the playTime listener
      // registered in initState, no further syncFrame reaches the platform.
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      checkNoErrors('play ticks');
      expect(syncCount(), greaterThan(afterPlayStart),
          reason: 'playTime ticks must drive _syncGpu while playing');

      // Unmount first so the tab removes its bridge/playTime listeners.
      await tester.pumpWidget(const SizedBox());
      checkNoErrors('unmount');
    } catch (e, st) {
      // Keep expect failures in their native Expected/Actual shape (the CI
      // annotation greps those); only unexpected throws get reworded.
      if (e.runtimeType.toString() == 'TestFailure') rethrow;
      fail('Error in widget test body: $e\n$st');
    } finally {
      FlutterError.onError = innerOnError;
    }
  });

  testWidgets('switching to Soft invalidates a pending GPU startup',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    pendingCreate = Completer<int?>();

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: WorkspaceSceneTab(
          projectPath: projectDir.path,
          bridge: bridge,
          initialRenderMode: 'soft',
        ),
      ),
    ));
    await ioCycles(tester);

    await tester.tap(find.byKey(const ValueKey('scene-stage-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('scene-stage-mode-gpu')));
    await tester.pump();
    expect(calls.where((call) => call.method == 'create'), hasLength(1));

    await tester.tap(find.byKey(const ValueKey('scene-stage-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('scene-stage-mode-soft')));
    await tester.pumpAndSettle();
    pendingCreate!.complete(99);
    await tester.pumpAndSettle();

    expect(find.byTooltip('Stage mode: Soft'), findsOneWidget,
        reason:
            'late gl.initialize must not re-enable GPU after Soft was chosen');
    await tester.pumpWidget(const SizedBox());
  });
}
