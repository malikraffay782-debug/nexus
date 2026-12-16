import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_frame.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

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
    final doc = SceneDoc(name: 't', width: 800, height: 600, nodes: const [parent, child]);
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

  test('SceneGlFramePacker breaks cyclic parentId safely', () {
    const a = SceneNode(id: 'a', type: 'prop', name: 'A', x: 10, y: 10, parentId: 'b');
    const b = SceneNode(id: 'b', type: 'prop', name: 'B', x: 20, y: 20, parentId: 'a');
    final doc = SceneDoc(name: 't', width: 800, height: 600, nodes: const [a, b]);
    final frame = SceneGlFramePacker().pack(
      cam: SceneGlFramePacker.cameraFor(doc),
      doc: doc,
      play: ScenePlayState.fromDoc(doc),
    );
    expect(frame.nodeCount, 2);
  });
}
