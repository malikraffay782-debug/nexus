import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mesh_cache.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_sprite_cache.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_stage_canvas.dart';

void main() {
  testWidgets(
      'SceneStageCanvas shows Score/Deaths/Gravity HUD and Jump button while playing',
      (tester) async {
    const player = SceneNode(
      id: 'p1',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 1180,
      w: 32,
      h: 32,
    );
    final doc =
        SceneDoc(name: 'hud', width: 720, height: 1280, nodes: const [player]);
    final play = ScenePlayController(tester);
    final sprites = SceneSpriteCache('/tmp');
    final meshes = SceneMeshCache('/tmp');

    addTearDown(() {
      play.dispose();
      sprites.dispose();
      meshes.dispose();
    });

    play.toggle(doc);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SceneStageCanvas(
            doc: doc,
            width: 480,
            height: 500,
            scaleX: 0.5,
            scaleY: 0.5,
            scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
            playing: play.playing,
            play: play,
            sprites: sprites,
            meshes: meshes,
            selectedNodeId: null,
            editPointIndex: null,
            poseDrag: false,
            onSelect: (_) {},
            onMove: (_, __, ___) {},
            onResize: (_,
                {required double w,
                required double h,
                double? x,
                double? y,
                bool lockCenter = false}) {},
            onSpinDegrees: (_, __) {},
            onBeginPoseDrag: () {},
            onEndPoseDrag: () {},
            onSelectPoint: (_) {},
            onMovePoint: (_, __, ___, ____) {},
            onAddPoint: () {},
            resolveNode: (_) => null,
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('play_hud_score')), findsOneWidget);
    expect(find.byKey(const ValueKey('play_hud_deaths')), findsOneWidget);
    expect(find.byKey(const ValueKey('play_hud_gravity')), findsOneWidget);
    expect(find.byKey(const ValueKey('play_jump_button')), findsOneWidget);
    expect(find.text('Score: 0'), findsOneWidget);
    expect(find.text('Deaths: 0'), findsOneWidget);
    expect(find.text('Grav: OFF'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('play_hud_gravity')));
    await tester.pump();
    expect(play.gravityEnabled, isTrue);
    expect(play.playState?.gravity, ScenePlayController.defaultGravity);
    expect(find.text('Grav: ON'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('play_jump_button')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(play.playing, isTrue);

    play.stop();
  });
}
