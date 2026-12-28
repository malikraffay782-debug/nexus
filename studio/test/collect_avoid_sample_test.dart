import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';

SceneNode node(
  String id,
  String name,
  double x,
  double y,
  SceneGameplayRole role,
) {
  return SceneNode(
    id: id,
    type: SceneNodeTypes.sprite,
    name: name,
    x: x,
    y: y,
    w: 32,
    h: 32,
    gameplayRole: role,
  );
}

SceneDoc sampleDoc() {
  return SceneDoc(
    name: 'collect_avoid_sample',
    width: 720,
    height: 1280,
    nodes: [
      node('p', 'Hero', 100, 100, SceneGameplayRole.player),
      node('coin', 'Coin', 100, 100, SceneGameplayRole.collectible),
      node('haz', 'Lava', 300, 100, SceneGameplayRole.hazard),
      node('cp', 'Checkpoint', 100, 100, SceneGameplayRole.checkpoint),
      node('win', 'Exit', 100, 100, SceneGameplayRole.win),
    ],
  );
}

void main() {
  test('explicit gameplay roles resolve without legacy names', () {
    final doc = sampleDoc();
    final p = doc.nodes.firstWhere((n) => n.id == 'p');
    final coin = doc.nodes.firstWhere((n) => n.id == 'coin');
    final haz = doc.nodes.firstWhere((n) => n.id == 'haz');
    final cp = doc.nodes.firstWhere((n) => n.id == 'cp');
    final win = doc.nodes.firstWhere((n) => n.id == 'win');
    expect(p.isPlayer, isTrue);
    expect(p.isSolid, isTrue);
    expect(coin.resolvedGameplayRole, SceneGameplayRole.collectible);
    expect(coin.isTrigger, isTrue);
    expect(coin.isSolid, isFalse);
    expect(haz.resolvedGameplayRole, SceneGameplayRole.hazard);
    expect(haz.isTrigger, isTrue);
    expect(haz.isSolid, isFalse);
    expect(cp.resolvedGameplayRole, SceneGameplayRole.checkpoint);
    expect(cp.isTrigger, isTrue);
    expect(win.resolvedGameplayRole, SceneGameplayRole.win);
    expect(win.isTrigger, isTrue);
  });

  test('sample play collects the coin and emits trigger edges', () {
    final doc = sampleDoc();
    final ps = ScenePlayState.fromDoc(doc);
    ps.update(1 / 60.0, Offset.zero, 0, doc);
    expect(ps.isCollected('coin'), isTrue);
    expect(ps.score, 1);
    final edges = ps.drainTriggerEdges();
    expect(
      edges.any((e) => e.nodeId == 'cp' && e.kind == SceneTriggerKind.enter),
      isTrue,
    );
    expect(
      edges.any((e) => e.nodeId == 'win' && e.kind == SceneTriggerKind.enter),
      isTrue,
    );
    ps.saveCheckpoint();
    expect(ps.hasCheckpoint, isTrue);
  });

  test('sample play respawns at spawn after touching the hazard', () {
    final doc = sampleDoc();
    final ps = ScenePlayState.fromDoc(doc);
    var frames = 0;
    while (ps.deaths == 0 && frames < 400) {
      ps.update(1 / 60.0, const Offset(1, 0), 0, doc);
      frames++;
    }
    expect(ps.deaths, 1);
    expect(ps.positionOf('p').dx, 100.0);
    expect(ps.positionOf('p').dy, 100.0);
  });

  test('sample doc json is unchanged by play', () {
    final doc = sampleDoc();
    final before = doc.toJson();
    final ps = ScenePlayState.fromDoc(doc);
    ps.update(1 / 60.0, Offset.zero, 0, doc);
    expect(doc.toJson(), before);
  });

  test('sample nodes project in soft and ndc modes', () {
    const cam = SceneCamFrame(
      cx: 360,
      cy: 640,
      cz: 0,
      near: 0.1,
      far: 1000,
      fovDeg: 60,
      stageW: 720,
      stageH: 1280,
    );
    final doc = sampleDoc();
    for (final n in doc.nodes) {
      for (final mode in [SceneProjectMode.soft, SceneProjectMode.ndc]) {
        final p = SceneProject.project(cam, n.x, n.y, 100.0, mode: mode);
        if (p.visible) {
          expect(p.x.isFinite, isTrue, reason: '${n.id} $mode x');
          expect(p.y.isFinite, isTrue, reason: '${n.id} $mode y');
          expect(p.scale.isFinite, isTrue, reason: '${n.id} $mode scale');
          expect(p.scale, greaterThan(0.0), reason: '${n.id} $mode scale');
        }
      }
    }
  });
}
