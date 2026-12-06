import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_budget.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_frame.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

void main() {
  test('drawableCount skips cameras', () {
    final doc = SceneDoc(name: 't', nodes: [
      const SceneNode(
        id: 'c',
        type: SceneNodeTypes.camera,
        name: 'Cam',
        x: 0,
        y: 0,
      ),
      const SceneNode(
        id: 'a',
        type: SceneNodeTypes.sprite,
        name: 'A',
        x: 0,
        y: 0,
      ),
    ]);
    expect(SceneBudget.drawableCount(doc), 1);
    expect(SceneBudget.warningMessage(doc), isNull);
  });

  test('soft and hard budget messages', () {
    final soft = SceneDoc(
      name: 't',
      nodes: [
        for (var i = 0; i < SceneBudget.softNodeWarn; i++)
          SceneNode(
            id: 'n$i',
            type: SceneNodeTypes.sprite,
            name: 'N$i',
            x: 0,
            y: 0,
          ),
      ],
    );
    expect(SceneBudget.overSoftWarn(soft), isTrue);
    expect(SceneBudget.warningMessage(soft), contains('approaching'));

    final hard = SceneDoc(
      name: 't',
      nodes: [
        for (var i = 0; i < SceneBudget.hardNodeCap; i++)
          SceneNode(
            id: 'n$i',
            type: SceneNodeTypes.sprite,
            name: 'N$i',
            x: 0,
            y: 0,
          ),
      ],
    );
    expect(SceneBudget.atOrOverHardCap(hard), isTrue);
    expect(SceneBudget.warningMessage(hard), contains('first'));
  });

  test('LOD drops tiny far nodes from the packed frame', () {
    final cam = SceneGlFramePacker.fitStageCam(
      SceneDoc(name: 't', width: 800, height: 600),
    );
    // Huge depth + tiny size → below minLodStagePx after perspective scale.
    final tiny = SceneNode(
      id: 'tiny',
      type: SceneNodeTypes.sprite,
      name: 'T',
      x: 400,
      y: 300,
      z: 5000,
      w: 1,
      h: 1,
      zDepth: 1,
    );
    final normal = SceneNode(
      id: 'ok',
      type: SceneNodeTypes.sprite,
      name: 'O',
      x: 380,
      y: 280,
      z: 0,
      w: 40,
      h: 40,
    );
    final doc = SceneDoc(name: 't', width: 800, height: 600, nodes: [
      tiny,
      normal,
    ]);
    final f = SceneGlFramePacker().pack(
      cam: cam,
      doc: doc,
      play: ScenePlayState.fromDoc(doc),
    );
    // Far/tiny should be culled by LOD or frustum; at least one node remains.
    expect(f.nodeCount, greaterThanOrEqualTo(1));
    expect(f.nodeCount, lessThan(2));
  });

  test('LOD keeps a small node that is still >= 3 px on screen', () {
    // Stage-fit camera: a node on z = 0 is 1:1, so 10 px wide = 5 px radius.
    // The old soft-scale LOD measured ~2.7 px and wrongly dropped it.
    expect(_packedCount(10, 0), 1);
  });

  test('LOD drops a node under 3 px radius at the stage plane', () {
    expect(_packedCount(4, 0), 0); // 2 px radius
  });

  test('LOD depends on distance: same size kept near, dropped far', () {
    // 12 px: 6 px radius at depth ~520, ~1.8 px at depth ~1720. Both are inside
    // the frustum (far = 6 x the fit distance), so only LOD can drop it.
    expect(_packedCount(12, 0), 1);
    expect(_packedCount(12, 1200), 0);
  });
}

/// Packs one square sprite of [size] centred on an 800x600 stage at depth [z]
/// with the stage-fit camera; returns how many nodes survive cull + LOD.
int _packedCount(double size, double z) {
  final doc = SceneDoc(name: 't', width: 800, height: 600, nodes: [
    SceneNode(
      id: 's',
      type: SceneNodeTypes.sprite,
      name: 'S',
      x: 400 - size / 2,
      y: 300 - size / 2,
      z: z,
      w: size,
      h: size,
    ),
  ]);
  return SceneGlFramePacker()
      .pack(
        cam: SceneGlFramePacker.fitStageCam(doc),
        doc: doc,
        play: ScenePlayState.fromDoc(doc),
      )
      .nodeCount;
}
