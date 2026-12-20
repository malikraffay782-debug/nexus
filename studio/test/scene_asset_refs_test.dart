import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/files/workspace_paths.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_service.dart';

void main() {
  late Directory tmp;
  late SceneService svc;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('nexus_asset_refs');
    svc = SceneService(tmp.path);
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> saveWith(String file, List<SceneNode> nodes) async {
    await svc.save(file, SceneDoc(name: file, nodes: nodes));
  }

  SceneNode node(String id, String sprite) {
    return SceneNode(
      id: id,
      type: SceneNodeTypes.sprite,
      name: id,
      x: 0,
      y: 0,
      sprite: sprite,
    );
  }

  group('findScenesUsingAsset', () {
    test('returns only scenes that reference the asset', () async {
      await saveWith('main.json', [node('h', 'assets/hero.png')]);
      await saveWith('aaa.json', [node('h2', 'assets/hero.png')]);
      await saveWith('level.json', [node('o', 'assets/other.png')]);
      await saveWith('plain.json', [node('p', '')]);
      final hits = await svc.findScenesUsingAsset('assets/hero.png');
      expect(hits, ['aaa.json', 'main.json']);
    });

    test('returns empty when no scene uses the asset', () async {
      await saveWith('only.json', [node('o', 'assets/other.png')]);
      final hits = await svc.findScenesUsingAsset('assets/hero.png');
      expect(hits, isEmpty);
    });

    test('returns empty for paths no node can store', () async {
      await saveWith('solid.json', [node('p', '')]);
      for (final bad in ['', 'hero.png', 'assets/../evil.png']) {
        final hits = await svc.findScenesUsingAsset(bad);
        expect(hits, isEmpty, reason: bad);
      }
    });

    test('matches the stored reference exactly', () async {
      await saveWith('case.json', [node('h', 'assets/Hero.png')]);
      final hits = await svc.findScenesUsingAsset('assets/hero.png');
      expect(hits, isEmpty);
    });

    test('returns empty when the project has no scenes', () async {
      final hits = await svc.findScenesUsingAsset('assets/hero.png');
      expect(hits, isEmpty);
    });

    test('fails closed when a scene file is unreadable', () async {
      final dir = Directory('${tmp.path}/scenes');
      dir.createSync();
      File('${dir.path}/bad.json').writeAsStringSync('{not json');
      await expectLater(
        svc.findScenesUsingAsset('assets/hero.png'),
        throwsA(isA<WorkspaceException>()),
      );
    });
  });
}
