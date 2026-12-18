import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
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
    required ValueChanged<SceneStageMode> onSelectMode,
    VoidCallback? onToggleGrid,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 360,
            child: SceneStageToolbar(
              doc: doc(showGrid: showGrid),
              dirty: false,
              playing: false,
              projectMode: projectMode,
              scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
              onTogglePlay: () {},
              onSelectMode: onSelectMode,
              onToggleGrid: onToggleGrid ?? () {},
              gpuEnabled: gpuEnabled,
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
}
