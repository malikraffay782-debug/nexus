import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';

void main() {
  group('SceneNode JSON', () {
    test('round-trip preserves transform and mesh', () {
      const n = SceneNode(
        id: 'n1',
        type: SceneNodeTypes.sprite,
        name: 'Box',
        x: 10,
        y: 20,
        z: 5,
        zDepth: 2,
        rx: 15,
        ry: -30,
        rz: 45,
        w: 64,
        h: 48,
        color: 0xFF42A5F5,
        mesh: SceneMeshes.crate,
        gameplayRole: SceneGameplayRole.solid,
      );
      final again = SceneNode.fromJson(n.toJson());
      expect(again.id, n.id);
      expect(again.name, n.name);
      expect(again.x, n.x);
      expect(again.y, n.y);
      expect(again.z, n.z);
      expect(again.zDepth, n.zDepth);
      expect(again.rx, n.rx);
      expect(again.ry, n.ry);
      expect(again.rz, n.rz);
      expect(again.w, n.w);
      expect(again.h, n.h);
      expect(again.mesh, SceneMeshes.crate);
      expect(again.gameplayRole, SceneGameplayRole.solid);
      expect(again.resolvedGameplayRole, SceneGameplayRole.solid);
    });

    test('automatic gameplay role preserves legacy name behavior', () {
      final oldPlayer = SceneNode.fromJson({
        'id': 'legacy-player',
        'type': 'sprite',
        'name': 'Player',
        'x': 0,
        'y': 0,
      });
      final oldCoin = SceneNode.fromJson({
        'id': 'legacy-coin',
        'type': 'sprite',
        'name': 'TriggerCoin_1',
        'x': 0,
        'y': 0,
      });
      final oldMarker = SceneNode.fromJson({
        'id': 'legacy-marker',
        'type': 'sprite',
        'name': '_SpawnMarker',
        'x': 0,
        'y': 0,
      });
      SceneNode legacyTrigger(String id, String name) => SceneNode.fromJson({
            'id': id,
            'type': 'sprite',
            'name': name,
            'x': 0,
            'y': 0,
          });
      final oldHazard = legacyTrigger('legacy-hazard', 'TriggerHazard_1');
      final oldCheckpoint =
          legacyTrigger('legacy-checkpoint', 'TriggerCheckpoint_1');
      final oldRespawn = legacyTrigger('legacy-respawn', 'TriggerRespawn_1');
      final oldWin = legacyTrigger('legacy-win', 'TriggerWin_1');

      expect(oldPlayer.gameplayRole, SceneGameplayRole.automatic);
      expect(oldPlayer.isPlayer, isTrue);
      // Old name-based players kept the original solid rule; the selected
      // player itself is excluded from collision by stable node ID.
      expect(oldPlayer.isSolid, isTrue);
      expect(oldCoin.resolvedGameplayRole, SceneGameplayRole.collectible);
      expect(oldCoin.isTrigger, isTrue);
      expect(oldCoin.isSolid, isFalse);
      expect(oldHazard.resolvedGameplayRole, SceneGameplayRole.hazard);
      expect(oldCheckpoint.resolvedGameplayRole, SceneGameplayRole.checkpoint);
      expect(oldRespawn.resolvedGameplayRole, SceneGameplayRole.respawn);
      expect(oldWin.resolvedGameplayRole, SceneGameplayRole.win);
      expect(oldMarker.resolvedGameplayRole, SceneGameplayRole.decoration);
      expect(oldMarker.isTrigger, isFalse);
      expect(oldMarker.isSolid, isFalse);
      // Auto is omitted when writing old scenes; explicit roles are additive.
      expect(oldPlayer.toJson().containsKey('gameplayRole'), isFalse);
    });

    test('explicit gameplay role overrides the node name', () {
      const player = SceneNode(
        id: 'avatar',
        type: SceneNodeTypes.sprite,
        name: 'Hero One',
        x: 0,
        y: 0,
        gameplayRole: SceneGameplayRole.player,
      );
      const solid = SceneNode(
        id: 'wall',
        type: SceneNodeTypes.sprite,
        name: 'Player',
        x: 0,
        y: 0,
        gameplayRole: SceneGameplayRole.solid,
      );
      const decoration = SceneNode(
        id: 'prop',
        type: SceneNodeTypes.sprite,
        name: 'TriggerHazard_old',
        x: 0,
        y: 0,
        gameplayRole: SceneGameplayRole.decoration,
      );

      expect(player.isPlayer, isTrue);
      // The selected runtime actor is omitted from collision by node ID;
      // keeping the node solid preserves its behavior as an obstacle otherwise.
      expect(player.isSolid, isTrue);
      expect(solid.isPlayer, isFalse);
      expect(solid.isSolid, isTrue);
      expect(decoration.isTrigger, isFalse);
      expect(decoration.isSolid, isFalse);
      expect(
        SceneGameplayRole.fromJson('future_role'),
        SceneGameplayRole.automatic,
      );
    });

    test('normalizeDegrees wraps and rejects non-finite', () {
      expect(SceneNode.normalizeDegrees(0), 0);
      expect(SceneNode.normalizeDegrees(180), 180);
      expect(SceneNode.normalizeDegrees(181), closeTo(-179, 1e-9));
      expect(SceneNode.normalizeDegrees(360), 0);
      expect(SceneNode.normalizeDegrees(double.nan), 0);
    });

    test('foreshorten never zero', () {
      final a = SceneNode.foreshorten(0, 0);
      expect(a.$1, 1.0);
      expect(a.$2, 1.0);
      final b = SceneNode.foreshorten(90, 90);
      expect(b.$1, greaterThanOrEqualTo(0.22));
      expect(b.$2, greaterThanOrEqualTo(0.22));
    });

    test('camera near/far invariant repaired on load', () {
      final n = SceneNode.fromJson({
        'id': 'c1',
        'type': 'camera',
        'name': 'Cam',
        'x': 0,
        'y': 0,
        'w': 48,
        'h': 48,
        'near': -5,
        'far': 1,
      });
      expect(n.near, greaterThan(0));
      expect(n.far, greaterThan(n.near));
    });
  });

  group('SceneDoc JSON', () {
    test('save→load round trip', () {
      final doc = SceneDoc(
        name: 'test_scene',
        width: 800,
        height: 600,
        showGrid: true,
        nodes: const [
          SceneNode(
            id: 'p1',
            type: SceneNodeTypes.sprite,
            name: 'Player',
            x: 100,
            y: 200,
            mesh: SceneMeshes.sword,
          ),
          SceneNode(
            id: 'cam',
            type: SceneNodeTypes.camera,
            name: 'Main',
            x: 50,
            y: 50,
            w: 48,
            h: 48,
            fov: 50,
          ),
        ],
      );
      final text = doc.encodePretty();
      final loaded = SceneDoc.decode(text);
      expect(loaded.name, doc.name);
      expect(loaded.width, 800);
      expect(loaded.height, 600);
      expect(loaded.showGrid, isTrue);
      expect(loaded.nodes.length, 2);
      expect(loaded.nodes[0].name, 'Player');
      expect(loaded.nodes[0].mesh, SceneMeshes.sword);
      expect(loaded.nodes[1].isCamera, isTrue);
      expect(loaded.nodes[1].fov, 50);
    });

    test('duplicate ids are uniquified on load', () {
      final loaded = SceneDoc.fromJson({
        'name': 'dup',
        'nodes': [
          {'id': 'same', 'type': 'sprite', 'name': 'A', 'x': 0, 'y': 0},
          {'id': 'same', 'type': 'sprite', 'name': 'B', 'x': 1, 'y': 1},
        ],
      });
      expect(loaded.nodes.length, 2);
      expect(loaded.nodes[0].id, isNot(equals(loaded.nodes[1].id)));
    });
  });

  group('SceneMeshes', () {
    test('normalize unknown to none', () {
      expect(SceneMeshes.normalize(null), SceneMeshes.none);
      expect(SceneMeshes.normalize('crate'), SceneMeshes.crate);
      // Custom tokens kept for assets/meshes/{id}.json; junk rejected.
      expect(SceneMeshes.normalize('nope'), 'nope');
      expect(SceneMeshes.normalize('Bad Id!'), SceneMeshes.none);
    });
  });

  group('SceneSprites', () {
    test('normalize accepts assets png only', () {
      expect(SceneSprites.normalize('assets/hero.png'), 'assets/hero.png');
      expect(SceneSprites.normalize('assets/../x.png'), SceneSprites.none);
      expect(SceneSprites.normalize('/abs.png'), SceneSprites.none);
      expect(SceneSprites.normalize('src/x.png'), SceneSprites.none);
      expect(SceneSprites.normalize('assets/x.gif'), SceneSprites.none);
    });
  });

  group('stage is never a dark void', () {
    test('grid is on by default, including for files written before it', () {
      expect(SceneDoc(name: 'fresh').showGrid, isTrue);
      expect(SceneDoc.fromJson({'name': 'legacy'}).showGrid, isTrue);
      // An explicit opt-out in the file still wins.
      expect(
        SceneDoc.fromJson({'name': 'quiet', 'showGrid': false}).showGrid,
        isFalse,
      );
    });

    test('starter scene has visible geometry inside the stage', () {
      final doc = SceneDoc.starter('jl');
      expect(doc.showGrid, isTrue);
      expect(doc.nodes.length, 6);
      expect(doc.nodes.map((n) => n.id).toSet().length, 6);
      expect(doc.nodes.where((n) => n.isCamera).length, 1);
      expect(doc.nodes.where((n) => n.mesh != SceneMeshes.none).length, 4);
      expect(
        doc.nodes.firstWhere((n) => n.id == 'n_player').gameplayRole,
        SceneGameplayRole.player,
      );
      expect(
        doc.nodes.firstWhere((n) => n.id == 'n_ground').gameplayRole,
        SceneGameplayRole.solid,
      );
      expect(
        doc.nodes.firstWhere((n) => n.id == 'n_sword').gameplayRole,
        SceneGameplayRole.decoration,
      );
      for (final n in doc.nodes) {
        // Every node must land on (or span) the stage, not off-screen.
        expect(n.x < doc.width && n.y < doc.height, isTrue, reason: n.id);
        expect(n.w > 0 && n.h > 0, isTrue, reason: n.id);
      }
      // 2 GB budget: starter is deliberately tiny.
      expect(doc.nodes.length, lessThanOrEqualTo(8));
    });

    test('starter survives a JSON round-trip (what create() writes)', () {
      final loaded = SceneDoc.decode(SceneDoc.starter('main').encodePretty());
      expect(loaded.name, 'main');
      expect(loaded.showGrid, isTrue);
      expect(loaded.nodes.length, 6);
      expect(loaded.nodes.first.mesh, SceneMeshes.none);
      expect(loaded.nodes[2].mesh, SceneMeshes.crate);
    });
  });
}
