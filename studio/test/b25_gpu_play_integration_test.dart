import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mesh_gpu.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mesh_wire.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

void main() {
  test('B25: Player Z steer updates worldZ and SceneMeshGpu builds valid triangles', () {
    const player = SceneNode(
      id: 'p1',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 100,
      z: 0,
      w: 32,
      h: 32,
      zDepth: 24,
      mesh: 'crate',
    );
    final doc = SceneDoc(name: 'b25-verify', nodes: const [player]);
    final ps = ScenePlayState.fromDoc(doc);
    final startZ = ps.playerZ;

    for (var i = 0; i < 10; i++) {
      ps.update(1 / 60.0, Offset.zero, 1.0, doc);
    }
    expect(ps.playerZ, greaterThan(startZ));
    expect(ps.worldZ(player), closeTo(ps.playerZ, 0.001));

    final gpuMesh = SceneMeshGpu.fromEdges(SceneMeshWire.edges('crate'));
    expect(gpuMesh, isNotNull);
    expect(gpuMesh!.vertices, isNotEmpty);
    expect(gpuMesh.indices, isNotEmpty);
    expect(gpuMesh.indices.length % 3, 0);
  });
}
