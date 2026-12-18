import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_frame.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';

void main() {
  test('SceneNode parentId roundtrips via JSON', () {
    const child = SceneNode(
      id: 'c1',
      type: 'prop',
      name: 'Wheel',
      x: 10,
      y: 0,
      parentId: 'car',
    );
    final round = SceneNode.fromJson(child.toJson());
    expect(round.parentId, 'car');
  });

  test('SceneGlFramePacker applies parent rotation and position to child', () {
    const parent = SceneNode(
      id: 'p1',
      type: 'player',
      name: 'Parent',
      x: 100,
      y: 100,
      w: 100,
      h: 100,
      rz: 90,
    );
    // Child local center at (+50, 0) relative to parent center (150, 150).
    // Rotating (+50, 0) by +90 deg around Z gives (0, +50) -> world (150, 200).
    const child = SceneNode(
      id: 'c1',
      type: 'prop',
      name: 'Child',
      x: 40,
      y: -10,
      w: 20,
      h: 20,
      parentId: 'p1',
    );
    final doc = SceneDoc(
        name: 't', width: 800, height: 600, nodes: const [parent, child]);
    final frame = SceneGlFramePacker().pack(
      cam: SceneGlFramePacker.cameraFor(doc),
      doc: doc,
      play: ScenePlayState.fromDoc(doc),
    );
    expect(frame.nodeCount, 2);
    final cOff = SceneGlFramePacker.vpFloats + SceneGlFramePacker.nodeStride;
    expect(frame.data[cOff + 12], closeTo(150.0, 0.05));
    expect(frame.data[cOff + 13], closeTo(200.0, 0.05));
  });

  test('SceneGlFramePacker composes parent and child rotations as matrices',
      () {
    const parent = SceneNode(
      id: 'p',
      type: 'prop',
      name: 'Parent',
      x: 100,
      y: 100,
      z: 20,
      w: 100,
      h: 80,
      rx: 25,
      ry: 35,
      rz: -20,
    );
    const child = SceneNode(
      id: 'c',
      type: 'prop',
      name: 'Child',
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
    final doc = SceneDoc(
        name: 't', width: 800, height: 600, nodes: const [parent, child]);
    final frame = SceneGlFramePacker().pack(
      cam: SceneGlFramePacker.cameraFor(doc),
      doc: doc,
      play: ScenePlayState.fromDoc(doc),
    );
    final o = SceneGlFramePacker.vpFloats + SceneGlFramePacker.nodeStride;

    SceneMat4 rotation(SceneNode node) => SceneMat4.rotationZ(node.rz)
        .mul(SceneMat4.rotationY(node.ry))
        .mul(SceneMat4.rotationX(node.rx));
    final parentRotation = rotation(parent);
    final expectedRotation = parentRotation.mul(rotation(child));
    final localCenter = parentRotation.transformPoint(
      child.x + child.w * 0.5,
      child.y + child.h * 0.5,
      child.z,
    );
    expect(frame.data[o + 12],
        closeTo(parent.x + parent.w * 0.5 + localCenter.$1, 1e-3));
    expect(frame.data[o + 13],
        closeTo(parent.y + parent.h * 0.5 + localCenter.$2, 1e-3));
    expect(frame.data[o + 14], closeTo(parent.z + localCenter.$3, 1e-3));

    // The packed model is Rworld · diag(w, -h, -d), not a sum of Euler angles.
    expect(frame.data[o], closeTo(expectedRotation.m[0] * child.w, 1e-3));
    expect(frame.data[o + 1], closeTo(expectedRotation.m[1] * child.w, 1e-3));
    expect(frame.data[o + 2], closeTo(expectedRotation.m[2] * child.w, 1e-3));
    expect(frame.data[o + 4], closeTo(-expectedRotation.m[4] * child.h, 1e-3));
    expect(frame.data[o + 5], closeTo(-expectedRotation.m[5] * child.h, 1e-3));
    expect(frame.data[o + 6], closeTo(-expectedRotation.m[6] * child.h, 1e-3));
    expect(frame.data[o + 8],
        closeTo(-expectedRotation.m[8] * child.zDepth, 1e-3));
    expect(frame.data[o + 9],
        closeTo(-expectedRotation.m[9] * child.zDepth, 1e-3));
    expect(frame.data[o + 10],
        closeTo(-expectedRotation.m[10] * child.zDepth, 1e-3));
  });

  test('SceneGlFramePacker breaks cyclic parentId safely', () {
    const a = SceneNode(
        id: 'a', type: 'prop', name: 'A', x: 10, y: 10, parentId: 'b');
    const b = SceneNode(
        id: 'b', type: 'prop', name: 'B', x: 20, y: 20, parentId: 'a');
    final doc =
        SceneDoc(name: 't', width: 800, height: 600, nodes: const [a, b]);
    final frame = SceneGlFramePacker().pack(
      cam: SceneGlFramePacker.cameraFor(doc),
      doc: doc,
      play: ScenePlayState.fromDoc(doc),
    );
    expect(frame.nodeCount, 2);
  });
}
