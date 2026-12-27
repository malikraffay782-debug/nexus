import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

void main() {
  SceneDoc docWithPlayer() {
    return SceneDoc(
      name: 'play',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'p1',
          type: SceneNodeTypes.sprite,
          name: 'Player',
          x: 100,
          y: 200,
          w: 64,
          h: 64,
        ),
        SceneNode(
          id: 's2',
          type: SceneNodeTypes.sprite,
          name: 'Crate',
          x: 300,
          y: 400,
        ),
      ],
    );
  }

  test('moves while steered and does not snap back on release', () {
    final state = ScenePlayState.fromDoc(docWithPlayer());
    final start = state.positionOf('p1');
    state.update(0.1, const Offset(1, 0));
    final mid = state.positionOf('p1');
    expect(mid.dx, greaterThan(start.dx));
    // Release stick: position must not jump back to authored pose.
    state.update(0.05, Offset.zero);
    final after = state.positionOf('p1');
    expect(after.dx, greaterThan(start.dx));
    expect((after.dx - mid.dx).abs(), lessThan(50));
  });

  test('stays inside stage bounds', () {
    final state = ScenePlayState.fromDoc(docWithPlayer());
    for (var i = 0; i < 40; i++) {
      state.update(0.1, const Offset(1, 1));
    }
    final p = state.positionOf('p1');
    expect(p.dx, lessThan(720));
    expect(p.dy, lessThan(1280));
    expect(p.dx, greaterThan(0));
    expect(p.dy, greaterThan(0));
  });

  test('dt clamp limits huge steps', () {
    final state = ScenePlayState.fromDoc(docWithPlayer());
    final start = state.positionOf('p1');
    // Pathological 5s frame must not teleport farther than maxDt allows.
    state.update(5.0, const Offset(1, 0));
    final p = state.positionOf('p1');
    final maxTravel = ScenePlayState.moveSpeed * ScenePlayState.maxDt + 1;
    expect(p.dx - start.dx, lessThan(maxTravel));
  });

  test('non-player nodes do not move from steer', () {
    final state = ScenePlayState.fromDoc(docWithPlayer());
    final start = state.positionOf('s2');
    state.update(0.2, const Offset(1, 0));
    expect(state.positionOf('s2'), start);
  });

  test('moveNode applies runtime XYZ to any movable node', () {
    final doc = docWithPlayer();
    final state = ScenePlayState.fromDoc(doc);
    final crate = doc.nodes.firstWhere((n) => n.id == 's2');

    state.moveNode('Crate', 180, 210, z: 42, doc: doc);

    expect(state.positionOf('s2'), const Offset(180, 210));
    expect(state.runtimeOffset(crate), const Offset(-120, -190));
    expect(state.worldZ(crate), 42);
    expect(state.runtimeZOffset(crate), 42);
  });

  test('non-finite moveNode coordinates are ignored (runtime stays clean)', () {
    final doc = docWithPlayer();
    final state = ScenePlayState.fromDoc(doc);
    final before = state.positionOf('s2');

    state.moveNode('Crate', double.nan, 210, doc: doc);
    state.moveNode('Crate', 180, double.infinity, doc: doc);
    state.moveNode('Player', double.negativeInfinity, double.nan, doc: doc);

    expect(state.positionOf('s2'), before);
    expect(state.positionOf('s2').dx.isFinite, isTrue);
    expect(state.positionOf('s2').dy.isFinite, isTrue);
    expect(state.positionOf('p1').dx.isFinite, isTrue);
    expect(state.positionOf('p1').dy.isFinite, isTrue);
  });

  test('B9: partial stick is slower than full stick', () {
    final full = ScenePlayState.fromDoc(docWithPlayer());
    final half = ScenePlayState.fromDoc(docWithPlayer());
    full.update(0.1, const Offset(1, 0));
    half.update(0.1, const Offset(0.5, 0));
    final fullDx = full.positionOf('p1').dx - 100;
    final halfDx = half.positionOf('p1').dx - 100;
    expect(halfDx, greaterThan(0));
    expect(halfDx, lessThan(fullDx));
  });

  test('B8: clamp uses real player size so large sprite stays on stage', () {
    final doc = SceneDoc(
      name: 'big',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'p1',
          type: SceneNodeTypes.sprite,
          name: 'Player',
          x: 100,
          y: 200,
          w: 200,
          h: 200,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    for (var i = 0; i < 80; i++) {
      state.update(0.1, const Offset(1, 1));
    }
    final p = state.positionOf('p1');
    expect(p.dx + 200, lessThanOrEqualTo(720 - 8 + 0.5));
    expect(p.dy + 200, lessThanOrEqualTo(1280 - 8 + 0.5));
  });

  test('player Z moves with steerZ and does not snap back', () {
    final state = ScenePlayState.fromDoc(docWithPlayer());
    final z0 = state.playerZ;
    state.update(0.1, Offset.zero, 1.0);
    expect(state.playerZ, greaterThan(z0));
    final z1 = state.playerZ;
    state.update(0.05, Offset.zero, 0);
    expect(state.playerZ, greaterThanOrEqualTo(z0));
    expect((state.playerZ - z1).abs(), lessThan(50));
  });

  test('player Z stays within soft band', () {
    final state = ScenePlayState.fromDoc(docWithPlayer());
    for (var i = 0; i < 100; i++) {
      state.update(0.1, Offset.zero, 1.0);
    }
    expect(state.playerZ, lessThanOrEqualTo(ScenePlayState.zMax));
    expect(state.playerZ, greaterThanOrEqualTo(ScenePlayState.zMin));
  });

  test('worldZ follows player runtime Z', () {
    final doc = docWithPlayer();
    final state = ScenePlayState.fromDoc(doc);
    final player =
        doc.nodes.firstWhere((n) => n.name.toLowerCase() == 'player');
    state.update(0.2, Offset.zero, 1.0);
    expect(state.worldZ(player), state.playerZ);
    expect(state.worldZ(player), isNot(equals(player.z)));
  });

  test('blocks player into solid sprite', () {
    final doc = SceneDoc(
      name: 'col',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'p1',
          type: SceneNodeTypes.sprite,
          name: 'Player',
          x: 100,
          y: 200,
          w: 64,
          h: 64,
          z: 0,
        ),
        SceneNode(
          id: 'wall',
          type: SceneNodeTypes.sprite,
          name: 'Wall',
          x: 160,
          y: 200,
          w: 64,
          h: 64,
          z: 0,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    // Push right into the wall for several frames.
    for (var i = 0; i < 20; i++) {
      state.update(0.05, const Offset(1, 0), 0, doc);
    }
    final p = state.positionOf('p1');
    // Must not fully occupy the wall cell.
    // Non-penetration: right edge must not sit deep inside the wall AABB.
    expect(p.dx + 64, lessThanOrEqualTo(160 + 4));
  });

  test('solid collision uses a node\'s runtime XYZ', () {
    final doc = SceneDoc(
      name: 'moving-solid',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'p1',
          type: SceneNodeTypes.sprite,
          name: 'Player',
          x: 100,
          y: 200,
          w: 64,
          h: 64,
          zDepth: 24,
        ),
        SceneNode(
          id: 'wall',
          type: SceneNodeTypes.sprite,
          name: 'Wall',
          x: 500,
          y: 200,
          w: 64,
          h: 64,
          zDepth: 32,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    state.moveNode('wall', 160, 200, z: 0, doc: doc);
    state.update(0.05, const Offset(1, 0), 0, doc);

    expect(state.positionOf('p1').dx, 100);
  });

  test('trigger overlap uses a node\'s runtime XYZ', () {
    final doc = SceneDoc(
      name: 'moving-trigger',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'p1',
          type: SceneNodeTypes.sprite,
          name: 'Player',
          x: 100,
          y: 200,
          w: 64,
          h: 64,
          zDepth: 24,
        ),
        SceneNode(
          id: 't1',
          type: SceneNodeTypes.sprite,
          name: 'TriggerZone',
          x: 500,
          y: 700,
          z: 300,
          w: 40,
          h: 40,
          zDepth: 20,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    state.moveNode('TriggerZone', 120, 210, z: 0, doc: doc);
    state.update(0.01, Offset.zero, 0, doc);

    expect(state.insideTriggers, contains('t1'));
  });

  test('explicit gameplay roles move a custom-named Player and solid wall', () {
    final doc = SceneDoc(
      name: 'explicit_roles',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'legacy-player',
          type: SceneNodeTypes.sprite,
          name: 'Player',
          x: 20,
          y: 200,
          w: 32,
          h: 32,
        ),
        SceneNode(
          id: 'actor',
          type: SceneNodeTypes.sprite,
          name: 'Runner',
          x: 100,
          y: 200,
          w: 32,
          h: 32,
          gameplayRole: SceneGameplayRole.player,
        ),
        SceneNode(
          id: 'blocker',
          type: SceneNodeTypes.sprite,
          name: 'Stone wall',
          x: 160,
          y: 200,
          w: 32,
          h: 32,
          gameplayRole: SceneGameplayRole.solid,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    expect(state.playerId, 'actor');

    for (var i = 0; i < 20; i++) {
      state.update(0.05, const Offset(1, 0), 0, doc);
    }
    expect(state.positionOf('actor').dx + 32, lessThanOrEqualTo(160 + 4));
    // The explicitly assigned actor takes precedence over a legacy Player.
    expect(state.positionOf('legacy-player'), const Offset(20, 200));
  });

  test(
      'explicit trigger with an arbitrary name is walk-through and reports edges',
      () {
    final doc = SceneDoc(
      name: 'explicit_trigger',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'actor',
          type: SceneNodeTypes.sprite,
          name: 'Explorer',
          x: 20,
          y: 200,
          w: 32,
          h: 32,
          gameplayRole: SceneGameplayRole.player,
        ),
        SceneNode(
          id: 'zone',
          type: SceneNodeTypes.sprite,
          name: 'Exit volume',
          x: 80,
          y: 200,
          w: 32,
          h: 32,
          gameplayRole: SceneGameplayRole.trigger,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    var entered = false;
    for (var i = 0; i < 20; i++) {
      state.update(0.05, const Offset(1, 0), 0, doc);
      entered |= state.enteredTriggers.contains('zone');
    }
    expect(entered, isTrue);
    expect(state.positionOf('actor').dx, greaterThan(100));
    expect(state.isCollected('zone'), isFalse);
  });

  test('trigger edge queue preserves enter then exit across fixed steps', () {
    final doc = SceneDoc(
      name: 'edge_queue',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'actor',
          type: SceneNodeTypes.sprite,
          name: 'Runner',
          x: 10,
          y: 200,
          w: 32,
          h: 32,
          gameplayRole: SceneGameplayRole.player,
        ),
        SceneNode(
          id: 'zone',
          type: SceneNodeTypes.sprite,
          name: 'Sensor',
          x: 50,
          y: 200,
          w: 32,
          h: 32,
          gameplayRole: SceneGameplayRole.trigger,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    state.update(0.1, const Offset(1, 0), 0, doc);
    state.update(0.1, const Offset(-1, 0), 0, doc);

    final edges = state.drainTriggerEdges();
    expect(edges, hasLength(2));
    expect(edges.first.kind, SceneTriggerKind.enter);
    expect(edges.first.nodeId, 'zone');
    expect(edges.first.playerPosition, const Offset(21, 200));
    expect(edges.last.kind, SceneTriggerKind.exit);
    expect(edges.last.nodeId, 'zone');
    expect(state.drainTriggerEdges(), isEmpty);
  });

  test('walks through Trigger-named nodes', () {
    final doc = SceneDoc(
      name: 'trig',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'p1',
          type: SceneNodeTypes.sprite,
          name: 'Player',
          x: 100,
          y: 200,
          w: 64,
          h: 64,
        ),
        SceneNode(
          id: 't1',
          type: SceneNodeTypes.sprite,
          name: 'TriggerZone',
          x: 160,
          y: 200,
          w: 64,
          h: 64,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    for (var i = 0; i < 20; i++) {
      state.update(0.05, const Offset(1, 0), 0, doc);
    }
    expect(state.positionOf('p1').dx, greaterThan(150));
  });

  test('trigger enter and exit', () {
    final doc = SceneDoc(
      name: 'trig2',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'p1',
          type: SceneNodeTypes.sprite,
          name: 'Player',
          // Fully left of the zone (no initial overlap).
          x: 20,
          y: 200,
          w: 64,
          h: 64,
        ),
        SceneNode(
          id: 't1',
          type: SceneNodeTypes.sprite,
          name: 'TriggerZone',
          x: 200,
          y: 200,
          w: 80,
          h: 64,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    expect(state.insideTriggers.contains('t1'), isFalse);
    // Drive right until overlap — enter is edge-triggered one frame.
    var sawEnter = false;
    for (var i = 0; i < 80; i++) {
      state.update(0.05, const Offset(1, 0), 0, doc);
      if (state.enteredTriggers.contains('t1')) sawEnter = true;
      if (state.insideTriggers.contains('t1')) break;
    }
    expect(state.insideTriggers.contains('t1'), isTrue,
        reason: 'should reach zone');
    expect(sawEnter, isTrue, reason: 'should observe enter edge');
    // Hold still — still inside, no re-enter
    state.update(0.05, Offset.zero, 0, doc);
    expect(state.insideTriggers.contains('t1'), isTrue);
    expect(state.enteredTriggers.contains('t1'), isFalse);
    // Walk left out
    var sawExit = false;
    for (var i = 0; i < 80; i++) {
      state.update(0.05, const Offset(-1, 0), 0, doc);
      if (state.exitedTriggers.contains('t1')) sawExit = true;
      if (!state.insideTriggers.contains('t1')) break;
    }
    expect(state.insideTriggers.contains('t1'), isFalse);
    expect(sawExit, isTrue);
  });

  test('applyPersistedCheckpoint restores pose', () {
    final doc = docWithPlayer();
    final state = ScenePlayState.fromDoc(doc);
    state.applyPersistedCheckpoint(
      const PlayCheckpoint(sceneFile: 'main.json', x: 220, y: 330, z: 40),
    );
    expect(state.positionOf('p1'), const Offset(220, 330));
    expect(state.playerZ, 40);
    expect(state.hasCheckpoint, isTrue);
    state.update(0.1, const Offset(1, 0));
    state.restoreCheckpoint();
    expect(state.positionOf('p1'), const Offset(220, 330));
  });

  test('stay edges are emitted while a trigger volume stays overlapped', () {
    final doc = SceneDoc(
      name: 'stay',
      width: 720,
      height: 1280,
      nodes: const [
        SceneNode(
          id: 'p1',
          type: SceneNodeTypes.sprite,
          name: 'Player',
          x: 55,
          y: 200,
          w: 32,
          h: 32,
          gameplayRole: SceneGameplayRole.player,
        ),
        SceneNode(
          id: 'zone',
          type: SceneNodeTypes.sprite,
          name: 'Sensor',
          x: 50,
          y: 200,
          w: 32,
          h: 32,
          gameplayRole: SceneGameplayRole.trigger,
        ),
      ],
    );
    final state = ScenePlayState.fromDoc(doc);
    state.update(0.1, Offset.zero, 0, doc);
    state.update(0.1, Offset.zero, 0, doc);
    final snap = state.toBridgeSnapshot(doc);
    final triggerEdges = (snap['triggerEdges'] as List).cast<Map>();
    expect(triggerEdges, isNotEmpty);
    expect(triggerEdges.first['id'], 'zone');
    expect(triggerEdges.first['kind'], 'enter');
    final edges = state.drainTriggerEdges();
    final kinds = edges.map((e) => e.kind).toList();
    expect(kinds, contains(SceneTriggerKind.enter));
    expect(kinds, contains(SceneTriggerKind.stay));
  });
}
