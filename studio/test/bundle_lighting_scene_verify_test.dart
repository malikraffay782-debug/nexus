import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';
import 'package:nexus_studio/features/projects/domain/bundle_sha256.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';

void main() {
  test('lighting + gameplayRole scene survives bundle verify byte-identically',
      () async {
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

    // What goes on the wire is byte-identical to the source scene and the
    // verifier accepts it with the pinned digest. The staged-publish half
    // of this test retired with BundleStagedImporter — publishing is the
    // native importer's job (covered by the Kotlin round-trip tests), and
    // the launch-gate OrphanStagingCleanup owns its leftovers.
    final verification = await BundleImportVerifier.verify(source);
    expect(verification.ok, isTrue);
    expect(verification.manifest!.files.single.sha256, digest);
    expect(verification.manifest!.files.single.size, sceneBytes.length);
  });
}
