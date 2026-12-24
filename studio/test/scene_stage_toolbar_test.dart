import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_budget.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_stage_toolbar.dart';

/// Soft / NDC / GPU stage mode selector: one tap target, default stays Soft.
void main() {
  SceneDoc doc({bool showGrid = false}) => SceneDoc(
        name: 'main',
        width: 720,
        height: 1280,
        showGrid: showGrid,
        nodes: const [
          SceneNode(
            id: 'n1',
            type: SceneNodeTypes.sprite,
            name: 'Hero',
            x: 10,
            y: 10,
          ),
        ],
      );

  Widget host({
    SceneProjectMode projectMode = SceneProjectMode.soft,
    bool gpuEnabled = false,
    bool showGrid = false,
    double width = 360,
    bool canUndo = false,
    bool canRedo = false,
    bool playing = false,
    VoidCallback? onUndo,
    VoidCallback? onRedo,
    VoidCallback? onCapture,
    VoidCallback? onCaptureTransparent,
    required ValueChanged<SceneStageMode> onSelectMode,
    VoidCallback? onToggleGrid,
    ValueNotifier<FrameTelemetrySnapshot?>? frameStats,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            child: SceneStageToolbar(
              doc: doc(showGrid: showGrid),
              dirty: false,
              playing: playing,
              projectMode: projectMode,
              scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
              onTogglePlay: () {},
              onSelectMode: onSelectMode,
              onToggleGrid: onToggleGrid ?? () {},
              gpuEnabled: gpuEnabled,
              frameStats: frameStats,
              canUndo: canUndo,
              canRedo: canRedo,
              onUndo: onUndo,
              onRedo: onRedo,
              onCapture: onCapture,
              onCaptureTransparent: onCaptureTransparent,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('defaults to Soft and never starts on GPU', (tester) async {
    await tester.pumpWidget(host(onSelectMode: (_) {}));

    expect(find.text('Soft'), findsOneWidget);
    expect(find.text('GPU'), findsNothing);
    expect(find.text('NDC'), findsNothing);
  });

  testWidgets('GPU on shows GPU as the active mode', (tester) async {
    await tester.pumpWidget(host(
      gpuEnabled: true,
      onSelectMode: (_) {},
    ));

    expect(find.text('GPU'), findsOneWidget);
    expect(find.text('Soft'), findsNothing);
  });

  testWidgets('menu offers Soft, NDC and GPU and reports the pick',
      (tester) async {
    final picks = <SceneStageMode>[];
    await tester.pumpWidget(host(onSelectMode: picks.add));

    await tester.tap(find.byKey(const ValueKey('scene-stage-mode')));
    await tester.pumpAndSettle();

    expect(find.text('Soft depth — default, cheapest for 2 GB phones'),
        findsOneWidget);
    expect(find.text('NDC perspective — matrix camera, still CPU'),
        findsOneWidget);
    expect(find.text('GPU preview — native GLES2, falls back to Soft'),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('scene-stage-mode-ndc')));
    await tester.pumpAndSettle();

    expect(picks, [SceneStageMode.ndc]);
  });

  testWidgets('grid is disabled while the GPU preview is active',
      (tester) async {
    await tester.pumpWidget(host(
      gpuEnabled: true,
      onSelectMode: (_) {},
      onToggleGrid: () {},
    ));

    final grid = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.grid_off),
    );
    expect(grid.onPressed, isNull);
  });

  testWidgets('grid works on the CPU Soft path', (tester) async {
    var toggles = 0;
    await tester.pumpWidget(host(
      onSelectMode: (_) {},
      onToggleGrid: () => toggles++,
    ));

    await tester.tap(find.widgetWithIcon(IconButton, Icons.grid_off));
    await tester.pump();

    expect(toggles, 1);
  });

  testWidgets('undo and redo buttons follow history availability',
      (tester) async {
    var undos = 0;
    var redos = 0;
    await tester.pumpWidget(host(
      width: 320,
      canUndo: false,
      canRedo: true,
      onUndo: () => undos++,
      onRedo: () => redos++,
      onSelectMode: (_) {},
    ));

    final undo = tester.widget<IconButton>(
      find.byKey(const ValueKey('scene-undo')),
    );
    final redo = tester.widget<IconButton>(
      find.byKey(const ValueKey('scene-redo')),
    );
    expect(undo.onPressed, isNull);
    expect(redo.onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey('scene-redo')));
    expect(redos, 1);
    expect(undos, 0);

    await tester.pumpWidget(host(
      width: 320,
      canUndo: true,
      canRedo: false,
      onUndo: () => undos++,
      onRedo: () => redos++,
      onSelectMode: (_) {},
    ));
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('scene-undo')))
          .onPressed,
      isNotNull,
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('scene-redo')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const ValueKey('scene-undo')));
    expect(undos, 1);
  });

  testWidgets('phone-width toolbar wraps without RenderFlex overflow',
      (tester) async {
    await tester.pumpWidget(host(
      width: 280,
      canUndo: true,
      canRedo: true,
      onUndo: () {},
      onRedo: () {},
      onSelectMode: (_) {},
    ));

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('scene-undo')), findsOneWidget);
    expect(find.byKey(const ValueKey('scene-redo')), findsOneWidget);
  });

  testWidgets('capture button appears and fires when onCapture is provided',
      (tester) async {
    var captures = 0;
    await tester.pumpWidget(host(
      gpuEnabled: true,
      onSelectMode: (_) {},
      onCapture: () => captures++,
    ));

    final button = find.byKey(const ValueKey('scene-stage-capture'));
    expect(button, findsOneWidget);
    await tester.tap(button);
    expect(captures, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('capture button is hidden without a live renderer',
      (tester) async {
    await tester.pumpWidget(host(onSelectMode: (_) {}));

    expect(find.byKey(const ValueKey('scene-stage-capture')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('capture button is disabled while playing', (tester) async {
    var captures = 0;
    await tester.pumpWidget(host(
      playing: true,
      onSelectMode: (_) {},
      onCapture: () => captures++,
    ));

    final button = tester.widget<IconButton>(
      find.byKey(const ValueKey('scene-stage-capture')),
    );
    expect(button.onPressed, isNull);
    expect(captures, 0);
  });

  testWidgets('frame telemetry line renders live and stays hidden without it',
      (tester) async {
    void noop(SceneStageMode mode) {}
    final notifier = ValueNotifier<FrameTelemetrySnapshot?>(null);

    // No notifier at all (editor default): no frame line.
    await tester.pumpWidget(host(onSelectMode: noop));
    expect(find.textContaining(' ms'), findsNothing);

    // Notifier present but no window consumed yet: still no line.
    await tester.pumpWidget(host(onSelectMode: noop, frameStats: notifier));
    expect(find.textContaining(' ms'), findsNothing);

    // A slow window appears with the error color; a healthy one is plain.
    notifier.value = const FrameTelemetrySnapshot(
      frames: 2,
      avgMicros: 40000,
      maxMicros: 45000,
    );
    await tester.pump();
    final slow = find.textContaining('40 ms · slow');
    expect(slow, findsOneWidget);
    expect(
      tester.widget<Text>(slow).style?.color,
      ColorScheme.fromSeed(seedColor: Colors.indigo).error,
      reason: 'slow frames share the budget warning color',
    );

    notifier.value = const FrameTelemetrySnapshot(
      frames: 2,
      avgMicros: 14000,
      maxMicros: 16000,
    );
    await tester.pump();
    expect(find.textContaining('14 ms'), findsOneWidget);
    expect(find.textContaining('slow'), findsNothing);

    notifier.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('long-press captures a transparent background', (tester) async {
    var captures = 0;
    var transparentCaptures = 0;
    await tester.pumpWidget(host(
      gpuEnabled: true,
      onSelectMode: (_) {},
      onCapture: () => captures++,
      onCaptureTransparent: () => transparentCaptures++,
    ));

    await tester.longPress(find.byKey(const ValueKey('scene-stage-capture')));
    await tester.pumpAndSettle();

    expect(transparentCaptures, 1);
    expect(captures, 0, reason: 'long-press must not also fire the tap');
    expect(tester.takeException(), isNull);
  });

  testWidgets('without a transparent handler the long-press does nothing',
      (tester) async {
    var captures = 0;
    await tester.pumpWidget(host(
      onSelectMode: (_) {},
      onCapture: () => captures++,
    ));

    await tester.longPress(find.byKey(const ValueKey('scene-stage-capture')));
    await tester.pumpAndSettle();

    expect(captures, 0);
    expect(tester.takeException(), isNull);
  });
}
