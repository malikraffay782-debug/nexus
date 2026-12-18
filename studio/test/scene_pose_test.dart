import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_frame.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';
import 'package:nexus_studio/features/workspace/scene/scene_pose.dart';
import 'package:nexus_studio/features/workspace/scene/scene_renderer.dart';

/// One shared hierarchy implementation ([ScenePose]) feeds both renderers:
/// the GL packer (`SceneGlFramePacker`) and the CPU painter
/// (`SceneStagePainter`). These tests pin the pose itself and prove the two
/// renderers read the *same* world centre and rotation for a parented child,
/// instead of the painter drawing local coordinates while the GPU draws world
/// coordinates.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SceneNode node(
    String id, {
    required String type,
    String? name,
    required double x,
    required double y,
    double z = 0,
    double w = 20,
    double h = 20,
    double zDepth = 0,
    double rx = 0,
    double ry = 0,
    double rz = 0,
    String parentId = '',
    SceneGameplayRole role = SceneGameplayRole.automatic,
  }) =>
      SceneNode(
        id: id,
        type: type,
        name: name ?? id,
        x: x,
        y: y,
        z: z,
        w: w,
        h: h,
        zDepth: zDepth,
        rx: rx,
        ry: ry,
        rz: rz,
        parentId: parentId,
        gameplayRole: role,
      );

  /// Stage-sized doc (no camera node: `cameraFor` frames the whole stage, so
  /// nothing is frustum- or LOD-culled out of the packed frame).
  SceneDoc docOf(List<SceneNode> nodes) =>
      SceneDoc(name: 'pose', width: 800, height: 600, nodes: nodes);

  /// The packed record of [id] inside one GL frame.
  int packedIndex(SceneGlFrame frame, String id) {
    final i = frame.nodeIds.indexOf(id);
    expect(i, isNonNegative, reason: 'node $id missing from the packed frame');
    return i;
  }

  int recordOffset(int i) =>
      SceneGlFramePacker.vpFloats + i * SceneGlFramePacker.nodeStride;

  group('ScenePose.resolve', () {
    test('a root node keeps the authored stage pose (no behaviour change)', () {
      final root = node(
        'root',
        type: SceneNodeTypes.sprite,
        x: 40,
        y: -10,
        z: 25,
        w: 20,
        h: 20,
        rz: 30,
      );
      final doc = docOf([root]);
      final pose = ScenePose.resolve(root, byId: ScenePose.index(doc.nodes));

      expect(pose.cx, 50, reason: 'x + w/2');
      expect(pose.cy, 0, reason: 'y + h/2');
      expect(pose.cz, 25);
      expect(pose.composed, isFalse);
      expect(pose.screenRzDeg, closeTo(30, 1e-9));
      expect(pose.screenForeshorten.$1, closeTo(1, 1e-9));
      expect(pose.screenForeshorten.$2, closeTo(1, 1e-9));
    });

    test('parent rotation and centre compose onto the child', () {
      final parent = node(
        'p1',
        type: SceneNodeTypes.sprite,
        x: 100,
        y: 100,
        w: 100,
        h: 100,
        rz: 90,
      );
      // Child local centre (+50, 0) from parent centre (150, 150):
      // +90 deg about Z maps (+50, 0) → (0, +50) ⇒ world (150, 200).
      final child = node(
        'c1',
        type: SceneNodeTypes.sprite,
        x: 40,
        y: -10,
        w: 20,
        h: 20,
        parentId: 'p1',
      );
      final doc = docOf([parent, child]);
      final pose = ScenePose.resolve(child, byId: ScenePose.index(doc.nodes));

      expect(pose.composed, isTrue);
      expect(pose.cx, closeTo(150, 0.05));
      expect(pose.cy, closeTo(200, 0.05));
      // Inherited roll: child 0 + parent 90.
      expect(pose.screenRzDeg, closeTo(90, 1e-6));
    });

    test('a dangling parentId falls back to the authored pose', () {
      final orphan = node(
        'c',
        type: SceneNodeTypes.sprite,
        x: 40,
        y: 50,
        w: 20,
        h: 20,
        parentId: 'missing',
      );
      final doc = docOf([orphan]);
      final pose = ScenePose.resolve(orphan, byId: ScenePose.index(doc.nodes));
      expect(pose.composed, isFalse);
      expect(pose.cx, 50);
      expect(pose.cy, 60);
    });

    test('a parentId cycle resolves without throwing', () {
      final a = node(
        'a',
        type: SceneNodeTypes.sprite,
        x: 10,
        y: 10,
        parentId: 'b',
      );
      final b = node(
        'b',
        type: SceneNodeTypes.sprite,
        x: 20,
        y: 20,
        parentId: 'a',
      );
      final byId = ScenePose.index([a, b]);
      expect(() => ScenePose.resolve(a, byId: byId), returnsNormally);
      expect(() => ScenePose.resolve(b, byId: byId), returnsNormally);
    });

    test('play runtime pose of the parent carries the child', () {
      final player = node(
        'p',
        type: SceneNodeTypes.sprite,
        name: 'Player',
        x: 100,
        y: 200,
        z: 30,
        w: 100,
        h: 80,
        role: SceneGameplayRole.player,
      );
      final child = node(
        'c',
        type: SceneNodeTypes.sprite,
        x: 40,
        y: -10,
        z: 5,
        w: 20,
        h: 16,
        parentId: 'p',
      );
      final doc = docOf([player, child]);
      final byId = ScenePose.index(doc.nodes);
      final play = ScenePlayState.fromDoc(doc);

      final authored = ScenePose.resolve(child, byId: byId);
      final runtime = ScenePose.resolve(child, byId: byId, play: play);
      expect(runtime.cx, authored.cx, reason: 'no motion yet');

      // Steer + gravity move the parent in X and Z; the child rides along.
      for (var i = 0; i < 10; i++) {
        play.update(1 / 60.0, const Offset(1, 0), 1.0, doc);
      }
      final moved = ScenePose.resolve(child, byId: byId, play: play);
      expect(moved.cx, isNot(closeTo(authored.cx, 1e-6)));
      expect(moved.cz, isNot(closeTo(authored.cz, 1e-6)));
      // Child centre = parent runtime centre + parent rotation · local centre.
      final parentPose = ScenePose.resolve(player, byId: byId, play: play);
      final localX = child.x + child.w * 0.5;
      final localY = child.y + child.h * 0.5;
      expect(
        moved.cx,
        closeTo(parentPose.cx + localX, 1e-9),
        reason: 'parent has no rotation here',
      );
      expect(moved.cy, closeTo(parentPose.cy + localY, 1e-9));
      expect(moved.cz, closeTo(parentPose.cz + child.z, 1e-9));
    });

    test('a self-parented node resolves as a root without hanging', () {
      final selfish = node(
        'me',
        type: SceneNodeTypes.sprite,
        x: 10,
        y: 20,
        parentId: 'me',
      );
      final pose = ScenePose.resolve(
        selfish,
        byId: ScenePose.index([selfish]),
      );
      expect(pose.composed, isFalse);
      expect(pose.cx, 20); // x + w/2
      expect(pose.cy, 30);
      expect(pose.r00, 1);
      expect(pose.r11, 1);
    });

    test('a chain deeper than maxDepth terminates and stays finite', () {
      // 20 nodes, each parented to the previous one: the walk must stop at
      // ScenePose.maxDepth (16) instead of looping or throwing.
      final nodes = <SceneNode>[
        node('n0', type: SceneNodeTypes.sprite, x: 0, y: 0),
      ];
      for (var i = 1; i < 20; i++) {
        nodes.add(node(
          'n$i',
          type: SceneNodeTypes.sprite,
          x: 5,
          y: 5,
          parentId: 'n${i - 1}',
        ));
      }
      final byId = ScenePose.index(nodes);
      final leaf = ScenePose.resolve(nodes.last, byId: byId);
      expect(leaf.composed, isTrue);
      expect(leaf.cx.isFinite, isTrue);
      expect(leaf.cy.isFinite, isTrue);
      expect(leaf.cz.isFinite, isTrue);
      for (final v in [
        leaf.r00,
        leaf.r01,
        leaf.r02,
        leaf.r10,
        leaf.r11,
        leaf.r12,
        leaf.r20,
        leaf.r21,
        leaf.r22,
      ]) {
        expect(v.isFinite, isTrue);
      }
    });

    test('a dangling grandparent truncates to the outermost real ancestor', () {
      final root = node(
        'root',
        type: SceneNodeTypes.sprite,
        x: 100,
        y: 100,
        w: 50,
        h: 50,
      );
      // Mid node exists but points at a parent that does not.
      final mid = node(
        'mid',
        type: SceneNodeTypes.sprite,
        x: 0,
        y: 0,
        parentId: 'ghost',
      );
      final leaf = node(
        'leaf',
        type: SceneNodeTypes.sprite,
        x: 10,
        y: 10,
        parentId: 'mid',
      );
      final pose = ScenePose.resolve(
        leaf,
        byId: ScenePose.index([root, mid, leaf]),
      );
      expect(pose.composed, isTrue);
      expect(pose.cx.isFinite, isTrue);
      expect(pose.cy.isFinite, isTrue);
      // 'mid' became the (world-space) root, so the leaf rides on mid's pose.
      expect(
          pose.cx, closeTo(mid.x + mid.w * 0.5 + leaf.x + leaf.w * 0.5, 1e-9));
    });

    test('NaN node coordinates and rotations degrade to a finite pose', () {
      final broken = SceneNode(
        id: 'bad',
        type: SceneNodeTypes.sprite,
        name: 'bad',
        x: double.nan,
        y: double.infinity,
        z: double.negativeInfinity,
        w: double.nan,
        h: double.nan,
        rx: double.nan,
        ry: double.infinity,
        rz: double.nan,
      );
      final pose = ScenePose.resolve(
        broken,
        byId: ScenePose.index([broken]),
      );
      expect(pose.cx.isFinite, isTrue);
      expect(pose.cy.isFinite, isTrue);
      expect(pose.cz.isFinite, isTrue);
      for (final v in [
        pose.r00,
        pose.r01,
        pose.r02,
        pose.r10,
        pose.r11,
        pose.r12,
        pose.r20,
        pose.r21,
        pose.r22,
      ]) {
        expect(v.isFinite, isTrue);
      }
      // Non-finite rotation degrades to identity, not to NaN rows.
      expect(pose.r00, 1);
      expect(pose.r11, 1);
      expect(pose.r22, 1);
    });

    test('a parented child of a NaN parent still resolves finite', () {
      final badParent = SceneNode(
        id: 'p',
        type: SceneNodeTypes.sprite,
        name: 'p',
        x: double.nan,
        y: double.nan,
        w: 40,
        h: 40,
        rz: double.nan,
      );
      final child = node(
        'c',
        type: SceneNodeTypes.sprite,
        x: 10,
        y: 10,
        parentId: 'p',
      );
      final pose = ScenePose.resolve(
        child,
        byId: ScenePose.index([badParent, child]),
      );
      expect(pose.composed, isTrue);
      expect(pose.cx.isFinite, isTrue);
      expect(pose.cy.isFinite, isTrue);
      expect(pose.cz.isFinite, isTrue);
    });

    test('size() guards zero, negative and non-finite extents', () {
      expect(ScenePose.size(0), 1.0);
      expect(ScenePose.size(-5), 1.0);
      expect(ScenePose.size(double.nan), 1.0);
      expect(ScenePose.size(double.infinity), 1.0);
      expect(ScenePose.size(64), 64);
    });
  });

  group('CPU painter == GL packer', () {
    /// Player parent (moving + rotated) with a rotated child, mid-play.
    ({
      SceneDoc doc,
      SceneNode player,
      SceneNode child,
      ScenePlayState play,
    }) scene() {
      final player = node(
        'p',
        type: SceneNodeTypes.sprite,
        name: 'Player',
        x: 120,
        y: 220,
        z: 30,
        w: 100,
        h: 80,
        rz: 15,
        role: SceneGameplayRole.player,
      );
      final child = node(
        'c',
        type: SceneNodeTypes.sprite,
        x: 40,
        y: -10,
        z: 5,
        w: 20,
        h: 16,
        zDepth: 24,
        rx: -12,
        ry: 28,
        rz: 45,
        parentId: 'p',
      );
      final doc = docOf([player, child]);
      final play = ScenePlayState.fromDoc(doc);
      for (var i = 0; i < 8; i++) {
        play.update(1 / 60.0, const Offset(1, 0), 1.0, doc);
      }
      return (doc: doc, player: player, child: child, play: play);
    }

    test('the painter resolves the same parented-child pose', () {
      final s = scene();
      final painter = SceneStagePainter(
        doc: s.doc,
        playTime: 1.0,
        playState: s.play,
      );
      final shared = ScenePose.resolve(
        s.child,
        byId: ScenePose.index(s.doc.nodes),
        play: s.play,
      );
      final cpu = painter.poseForNode(s.child);

      expect(cpu, isNotNull, reason: 'a parented child must be composed');
      expect(cpu!.cx, shared.cx);
      expect(cpu.cy, shared.cy);
      expect(cpu.cz, shared.cz);
      expect(cpu.r00, shared.r00);
      expect(cpu.r01, shared.r01);
      expect(cpu.r02, shared.r02);
      expect(cpu.r10, shared.r10);
      expect(cpu.r11, shared.r11);
      expect(cpu.r12, shared.r12);
      expect(cpu.r20, shared.r20);
      expect(cpu.r21, shared.r21);
      expect(cpu.r22, shared.r22);
      // Roots keep the authored path (no behaviour change for old scenes).
      expect(painter.poseForNode(s.player), isNull);
    });

    test('the GL packer uploads exactly that centre and rotation', () {
      final s = scene();
      final pose = ScenePose.resolve(
        s.child,
        byId: ScenePose.index(s.doc.nodes),
        play: s.play,
      );
      final frame = SceneGlFramePacker().pack(
        cam: SceneGlFramePacker.cameraFor(s.doc),
        doc: s.doc,
        play: s.play,
      );
      final o = recordOffset(packedIndex(frame, 'c'));
      final d = frame.data;
      final w = s.child.w;
      final h = s.child.h;
      final depth = s.child.zDepth;

      // Translation column = the shared world centre.
      expect(d[o + 12], closeTo(pose.cx, 1e-3), reason: 'world cx');
      expect(d[o + 13], closeTo(pose.cy, 1e-3), reason: 'world cy');
      expect(d[o + 14], closeTo(pose.cz, 1e-3), reason: 'world cz');
      // Rotation columns = the shared world rotation, scaled by diag(w, −h, −d).
      expect(d[o], closeTo(pose.r00 * w, 1e-3));
      expect(d[o + 1], closeTo(pose.r10 * w, 1e-3));
      expect(d[o + 2], closeTo(pose.r20 * w, 1e-3));
      expect(d[o + 4], closeTo(-pose.r01 * h, 1e-3));
      expect(d[o + 5], closeTo(-pose.r11 * h, 1e-3));
      expect(d[o + 6], closeTo(-pose.r21 * h, 1e-3));
      expect(d[o + 8], closeTo(-pose.r02 * depth, 1e-3));
      expect(d[o + 9], closeTo(-pose.r12 * depth, 1e-3));
      expect(d[o + 10], closeTo(-pose.r22 * depth, 1e-3));

      // The parent (a root) is packed at its own runtime pose.
      final parentPose = ScenePose.resolve(
        s.player,
        byId: ScenePose.index(s.doc.nodes),
        play: s.play,
      );
      final po = recordOffset(packedIndex(frame, 'p'));
      expect(d[po + 12], closeTo(parentPose.cx, 1e-3));
      expect(d[po + 13], closeTo(parentPose.cy, 1e-3));
      expect(d[po + 14], closeTo(parentPose.cz, 1e-3));

      // ...and the child is NOT where its authored local rectangle sits
      // (otherwise this test would prove nothing).
      final authoredCx = s.child.x + s.child.w * 0.5;
      final authoredCy = s.child.y + s.child.h * 0.5;
      expect(
        (d[o + 12] - authoredCx).abs() + (d[o + 13] - authoredCy).abs(),
        greaterThan(1),
        reason: 'parented child must be drawn away from its local coords',
      );
    });

    test('painter and packer agree on a two-level chain', () {
      final root = node(
        'r',
        type: SceneNodeTypes.sprite,
        x: 300,
        y: 260,
        z: 10,
        w: 60,
        h: 60,
        rz: -20,
      );
      final mid = node(
        'm',
        type: SceneNodeTypes.sprite,
        x: 30,
        y: 12,
        w: 30,
        h: 30,
        ry: 10,
        parentId: 'r',
      );
      final leaf = node(
        'l',
        type: SceneNodeTypes.sprite,
        x: -8,
        y: 22,
        z: 4,
        w: 12,
        h: 12,
        rz: 60,
        parentId: 'm',
      );
      final doc = docOf([root, mid, leaf]);
      final play = ScenePlayState.fromDoc(doc);
      final pose = ScenePose.resolve(
        leaf,
        byId: ScenePose.index(doc.nodes),
        play: play,
      );
      expect(pose.composed, isTrue);

      final painter =
          SceneStagePainter(doc: doc, playTime: 1.0, playState: play);
      final cpu = painter.poseForNode(leaf)!;
      expect(cpu.cx, pose.cx);
      expect(cpu.cy, pose.cy);
      expect(cpu.cz, pose.cz);
      expect(cpu.r00, pose.r00);
      expect(cpu.r11, pose.r11);
      expect(cpu.r22, pose.r22);

      final frame = SceneGlFramePacker().pack(
        cam: SceneGlFramePacker.cameraFor(doc),
        doc: doc,
        play: play,
      );
      final o = recordOffset(packedIndex(frame, 'l'));
      expect(frame.data[o + 12], closeTo(pose.cx, 1e-3));
      expect(frame.data[o + 13], closeTo(pose.cy, 1e-3));
      expect(frame.data[o + 14], closeTo(pose.cz, 1e-3));
    });
  });
}
