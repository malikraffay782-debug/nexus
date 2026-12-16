import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

void main() {
  test('ScenePlayState supports gravity, floor grounding, and jump', () {
    const player = SceneNode(
      id: 'p1',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 1180,
      w: 32,
      h: 32,
    );
    final doc = SceneDoc(name: 'grav', width: 720, height: 1280, nodes: const [player]);
    final ps = ScenePlayState.fromDoc(doc)..gravity = 680.0;

    // Fall to floor (1280 - 32 - 8 = 1240)
    for (var i = 0; i < 40; i++) {
      ps.update(1 / 60.0, Offset.zero, 0, doc);
    }
    expect(ps.isGrounded, isTrue);
    final floorY = ps.positionOf('p1')!.dy;

    // Jump upward
    ps.update(1 / 60.0, Offset.zero, 0, doc, true);
    expect(ps.isGrounded, isFalse);
    for (var i = 0; i < 5; i++) {
      ps.update(1 / 60.0, Offset.zero, 0, doc);
    }
    expect(ps.positionOf('p1')!.dy, lessThan(floorY));
  });

  test('ScenePlayState counts collectible coins once and respawns on hazards', () {
    const player = SceneNode(
      id: 'p1',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
    );
    const coin = SceneNode(
      id: 'c1',
      type: SceneNodeTypes.trigger,
      name: 'TriggerCoin_1',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
    );
    const hazard = SceneNode(
      id: 'h1',
      type: SceneNodeTypes.trigger,
      name: 'TriggerHazard_1',
      x: 160,
      y: 100,
      w: 32,
      h: 32,
    );
    final doc = SceneDoc(
      name: 'game',
      width: 720,
      height: 1280,
      nodes: const [player, coin, hazard],
    );
    final ps = ScenePlayState.fromDoc(doc);

    ps.update(1 / 60.0, Offset.zero, 0, doc);
    expect(ps.score, 1);
    expect(ps.isCollected('c1'), isTrue);

    // Re-updating inside same coin does not double count
    ps.update(1 / 60.0, Offset.zero, 0, doc);
    expect(ps.score, 1);

    // Move right into hazard -> deaths increments and respawns near start
    for (var i = 0; i < 20; i++) {
      ps.update(1 / 60.0, const Offset(1, 0), 0, doc);
      if (ps.deaths > 0) break;
    }
    expect(ps.deaths, 1);
    expect(ps.positionOf('p1')!.dx, lessThan(120));
  });
}
