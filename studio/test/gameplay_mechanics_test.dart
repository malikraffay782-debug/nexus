import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

void main() {
  test('ScenePlayState supports gravity, floor grounding, and jump', () {
    const player = SceneNode(
      id: 'p1',
      type: SceneNodeTypes.sprite,
      name: 'Runner',
      x: 100,
      y: 1180,
      w: 32,
      h: 32,
      gameplayRole: SceneGameplayRole.player,
    );
    final doc =
        SceneDoc(name: 'grav', width: 720, height: 1280, nodes: const [player]);
    final ps = ScenePlayState.fromDoc(doc)..gravity = 680.0;

    // Fall to floor (1280 - 32 - 8 = 1240)
    for (var i = 0; i < 40; i++) {
      ps.update(1 / 60.0, Offset.zero, 0, doc);
    }
    expect(ps.isGrounded, isTrue);
    final floorY = ps.positionOf('p1').dy;

    // Jump upward
    ps.update(1 / 60.0, Offset.zero, 0, doc, true);
    expect(ps.isGrounded, isFalse);
    for (var i = 0; i < 5; i++) {
      ps.update(1 / 60.0, Offset.zero, 0, doc);
    }
    expect(ps.positionOf('p1').dy, lessThan(floorY));
  });

  test('ScenePlayState counts collectible coins once and respawns on hazards',
      () {
    const player = SceneNode(
      id: 'p1',
      type: SceneNodeTypes.sprite,
      name: 'Runner',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
      gameplayRole: SceneGameplayRole.player,
    );
    const coin = SceneNode(
      id: 'c1',
      type: SceneNodeTypes.sprite,
      name: 'Gold pickup',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
      gameplayRole: SceneGameplayRole.collectible,
    );
    const hazard = SceneNode(
      id: 'h1',
      type: SceneNodeTypes.sprite,
      name: 'Lava pit',
      x: 160,
      y: 100,
      w: 32,
      h: 32,
      gameplayRole: SceneGameplayRole.hazard,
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
    expect(ps.insideTriggers.contains('c1'), isFalse);
    expect(ps.toBridgeSnapshot(doc)['collectedIds'], contains('c1'));

    // Re-updating inside same coin does not double count
    ps.update(1 / 60.0, Offset.zero, 0, doc);
    expect(ps.score, 1);

    // Move right into hazard -> deaths increments and respawns near start
    for (var i = 0; i < 20; i++) {
      ps.update(1 / 60.0, const Offset(1, 0), 0, doc);
      if (ps.deaths > 0) break;
    }
    expect(ps.deaths, 1);
    expect(ps.positionOf('p1').dx, lessThan(120));
  });

  testWidgets('legacy TriggerWin and TriggerCheckpoint names stay supported',
      (tester) async {
    const player = SceneNode(
      id: 'player',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
    );
    const checkpoint = SceneNode(
      id: 'checkpoint',
      type: SceneNodeTypes.sprite,
      name: 'TriggerCheckpoint_1',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
    );
    const goal = SceneNode(
      id: 'goal',
      type: SceneNodeTypes.sprite,
      name: 'TriggerWin_1',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
    );
    final doc = SceneDoc(
      name: 'legacy_actions',
      nodes: const [player, checkpoint, goal],
    );
    final controller = ScenePlayController(tester);
    addTearDown(controller.dispose);

    expect(controller.toggle(doc), isTrue);
    await tester.pump(const Duration(milliseconds: 40));

    expect(controller.hasCheckpoint, isTrue);
    expect(controller.playWon, isTrue);
    controller.stop();
  });

  testWidgets(
      'explicit checkpoint and win roles run without naming conventions',
      (tester) async {
    const player = SceneNode(
      id: 'actor',
      type: SceneNodeTypes.sprite,
      name: 'Adventurer',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
      gameplayRole: SceneGameplayRole.player,
    );
    const checkpoint = SceneNode(
      id: 'cp',
      type: SceneNodeTypes.sprite,
      name: 'Save point',
      x: 132,
      y: 100,
      w: 32,
      h: 32,
      gameplayRole: SceneGameplayRole.checkpoint,
    );
    const goal = SceneNode(
      id: 'goal',
      type: SceneNodeTypes.sprite,
      name: 'Exit portal',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
      gameplayRole: SceneGameplayRole.win,
    );
    final doc = SceneDoc(
      name: 'role_actions',
      nodes: const [player, checkpoint, goal],
    );
    final controller = ScenePlayController(tester);
    addTearDown(controller.dispose);

    expect(controller.toggle(doc), isTrue);
    controller.setSteer(const Offset(1, 0));
    // A UI frame can contain several fixed physics steps. The edge queue must
    // still deliver transient enter edges to checkpoint/win handling.
    await tester.pump(const Duration(milliseconds: 40));
    // Advance once more so the saved enter-step pose differs from the frame-end
    // pose regardless of how the first ticker frame is timestamped.
    await tester.pump(const Duration(milliseconds: 20));

    expect(controller.hasCheckpoint, isTrue);
    expect(controller.playWon, isTrue);
    final playState = controller.playState!;
    final positionAfterFrame = playState.positionOf('actor');
    playState.restoreCheckpoint();
    expect(
      playState.positionOf('actor').dx,
      lessThan(positionAfterFrame.dx),
      reason: 'checkpoint should capture the enter-step pose, not frame end',
    );
    expect(
      controller.lastTriggerEvents.any(
        (event) => event.nodeId == 'cp' && event.kind == SceneTriggerKind.enter,
      ),
      isTrue,
    );
    expect(
      controller.lastTriggerEvents.any(
        (event) =>
            event.nodeId == 'goal' && event.kind == SceneTriggerKind.enter,
      ),
      isTrue,
    );
    controller.stop();
  });

  testWidgets('explicit respawn role restores the saved checkpoint',
      (tester) async {
    const player = SceneNode(
      id: 'actor',
      type: SceneNodeTypes.sprite,
      name: 'Explorer',
      x: 100,
      y: 100,
      w: 32,
      h: 32,
      gameplayRole: SceneGameplayRole.player,
    );
    const respawn = SceneNode(
      id: 'return',
      type: SceneNodeTypes.sprite,
      name: 'Return gate',
      x: 135,
      y: 100,
      w: 32,
      h: 32,
      gameplayRole: SceneGameplayRole.respawn,
    );
    final doc = SceneDoc(name: 'respawn_role', nodes: const [player, respawn]);
    final controller = ScenePlayController(tester);
    addTearDown(controller.dispose);

    expect(controller.toggle(doc), isTrue);
    controller.playState!.saveCheckpoint(
      position: const Offset(50, 50),
      z: 0,
    );
    controller.setSteer(const Offset(1, 0));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pump(const Duration(milliseconds: 100));

    expect(controller.playState!.positionOf('actor').dx, lessThan(100));
    expect(controller.playState!.positionOf('actor').dy, 50);
    controller.stop();
  });
}
