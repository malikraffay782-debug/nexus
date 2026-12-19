import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/data/bundle_staged_importer.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';
import 'package:nexus_studio/features/projects/domain/bundle_sha256.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempRoot;

  setUp(() async {
    tempRoot =
        await Directory.systemTemp.createTemp('nexus_bundle_lighting_test_');
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test(
      'lighting + gameplayRole scene survives bundle verify and staged import '
      'byte-identically', () async {
    const doc = SceneDoc(
      name: 'lit',
      lightX: 0.9,
      lightY: 0.1,
      lightZ: 0.8,
      ambient: 0.05,
      nodes: [
        SceneNode(
          id: 'n1',
          type: SceneNodeTypes.sprite,
          name: 'Hero',
          x: 0,
          y: 0,
          color: 0xFF42A5F5,
          gameplayRole: SceneGameplayRole.player,
        ),
      ],
    );
    final sceneBytes = utf8.encode(doc.encodePretty());
    final digest = Sha256Sink.hex(sceneBytes);

    final roundTripped = SceneDoc.decode(utf8.decode(sceneBytes));
    expect(roundTripped.lightX, 0.9);
    expect(roundTripped.lightY, 0.1);
    expect(roundTripped.lightZ, 0.8);
    expect(roundTripped.ambient, 0.05);
    expect(roundTripped.nodes.single.gameplayRole, SceneGameplayRole.player);
    expect(roundTripped.toJson(), doc.toJson());

    final manifest = <String, Object?>{
      'formatVersion': 1,
      'projectId': 'lit_game',
      'entryPoint': 'scene/main.json',
      'runtimeRequirements': <String, Object?>{'language': 'python'},
      'files': <Object?>[
        <String, Object?>{
          'path': 'scene/main.json',
          'size': sceneBytes.length,
          'sha256': digest,
        },
      ],
    };

    final source = InMemoryBundleArchiveSource([
      InMemoryBundleArchiveEntry(
        path: BundleImportVerifier.manifestFileName,
        bytes: utf8.encode(jsonEncode(manifest)),
      ),
      InMemoryBundleArchiveEntry(path: 'scene/main.json', bytes: sceneBytes),
    ]);

    final verification = await BundleImportVerifier.verify(source);
    expect(verification.ok, isTrue);
    expect(verification.manifest!.files.single.sha256, digest);
    expect(verification.manifest!.files.single.size, sceneBytes.length);

    final importer = BundleStagedImporter(
      stagingNameGenerator: () => '.import-staging-lighting-1',
    );
    final result = await importer.importBundle(
      projectsRoot: tempRoot.path,
      source: source,
    );
    expect(result.ok, isTrue);
    expect(result.destinationPath, isNotNull);

    final stagedFile =
        File(p.join(result.destinationPath!, 'scene', 'main.json'));
    expect(await stagedFile.exists(), isTrue);
    final stagedBytes = await stagedFile.readAsBytes();
    expect(Sha256Sink.hex(stagedBytes), digest);

    final stagedDoc = SceneDoc.decode(utf8.decode(stagedBytes));
    expect(stagedDoc.toJson(), doc.toJson());
    expect(stagedDoc.lightX, 0.9);
    expect(stagedDoc.lightY, 0.1);
    expect(stagedDoc.lightZ, 0.8);
    expect(stagedDoc.ambient, 0.05);
    expect(stagedDoc.nodes.single.gameplayRole, SceneGameplayRole.player);
    final leftovers = Directory(tempRoot.path)
        .listSync(followLinks: false)
        .map((e) => p.basename(e.path))
        .where((name) => name.startsWith('.import-staging-'))
        .toList();
    expect(leftovers, isEmpty);
  });
}
