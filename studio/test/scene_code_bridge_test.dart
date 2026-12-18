import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_code_bridge.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_controller.dart';

void main() {
  test('SceneBridgeParser parses @nexus commands from stdout', () {
    const out = '''
hello world
@nexus:gravity 680
@nexus:jump
@nexus:steer 0.5 -0.25 1.0
@nexus:move Player 120 340 12
@nexus:add_score 3
@nexus:checkpoint
@nexus:respawn
''';
    final cmds = SceneBridgeParser.parseLines(out);
    expect(cmds.length, 7);
    expect(cmds[0].kind, SceneBridgeKind.gravity);
    expect(cmds[0].x, 680);
    expect(cmds[1].kind, SceneBridgeKind.jump);
    expect(cmds[2].kind, SceneBridgeKind.steer);
    expect(cmds[2].x, 0.5);
    expect(cmds[2].z, 1.0);
    expect(cmds[3].kind, SceneBridgeKind.move);
    expect(cmds[3].target, 'Player');
    expect(cmds[3].x, 120);
    expect(cmds[3].y, 340);
    expect(cmds[3].z, 12);
    expect(cmds[4].kind, SceneBridgeKind.addScore);
    expect(cmds[4].intValue, 3);
    expect(cmds[5].kind, SceneBridgeKind.checkpoint);
    expect(cmds[6].kind, SceneBridgeKind.respawn);
  });

  testWidgets(
      'SceneBridgeController drives ScenePlayController and exports snapshot',
      (tester) async {
    const player = SceneNode(
      id: 'p1',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 50,
      y: 100,
      w: 32,
      h: 32,
    );
    final doc = SceneDoc(
        name: 'bridge', width: 720, height: 1280, nodes: const [player]);
    final play = ScenePlayController(tester);
    final bridge = SceneBridgeController();

    addTearDown(() {
      play.dispose();
      bridge.dispose();
    });

    play.toggle(doc);
    bridge.ingestOutput(
        '@nexus:gravity 680\n@nexus:move Player 200 300 10\n@nexus:score 5\n');
    for (final c in bridge.drain()) {
      play.applyBridgeCommand(c);
    }

    final ps = play.playState!;
    expect(play.gravityEnabled, isTrue);
    expect(ps.gravity, 680);
    expect(ps.positionOf('p1'), const Offset(200, 300));
    expect(ps.playerZ, 10);
    expect(ps.score, 5);

    final snap = ps.toBridgeSnapshot(doc);
    expect(snap['score'], 5);
    expect((snap['player'] as Map)['x'], 200);

    play.stop();
  });
}
