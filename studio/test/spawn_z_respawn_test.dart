import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

void main() {
  test('respawn without a checkpoint returns the player to its spawn depth', () {
    const player = SceneNode(
      id: 'p1',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 1180,
      w: 32,
      h: 32,
      z: 40,
    );
    final doc = SceneDoc(name: 'z', width: 720, height: 1280, nodes: const [player]);
    final ps = ScenePlayState.fromDoc(doc);

    // First update captures the spawn position AND spawn depth.
    ps.update(1 / 60.0, Offset.zero, 0, doc);
    expect(ps.playerZ, 40);

    // Simulate being pushed off-depth, then respawning.
    ps.update(1 / 60.0, Offset.zero, 25, doc);
    ps.respawnPlayer();
    expect(ps.playerZ, 40, reason: 'respawn must restore spawn Z, not force 0');
  });
}
