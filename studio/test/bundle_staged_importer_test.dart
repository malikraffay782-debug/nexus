import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/data/bundle_staged_importer.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';
import 'package:nexus_studio/features/projects/domain/bundle_sha256.dart';
import 'package:path/path.dart' as p;

Map<String, Object?> _makeManifestJson({
  required String projectId,
  required List<Map<String, Object?>> files,
  String entryPoint = 'src/main.py',
}) {
  return {
    'formatVersion': 1,
    'projectId': projectId,
    'entryPoint': entryPoint,
    'runtimeRequirements': {'language': 'python'},
    'files': files,
  };
}

void main() {
  late Directory tempRoot;

  setUp(() async {
    tempRoot =
        await Directory.systemTemp.createTemp('nexus_bundle_import_test_');
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  List<String> leftoverStagingDirs() {
    return tempRoot
        .listSync(followLinks: false)
        .map((e) => p.basename(e.path))
        .where((name) => name.startsWith('.import-staging-'))
        .toList();
  }

  test('imports valid bundle atomically with no leftover staging dir',
      () async {
    final content = utf8.encode('print("hello")\n');
    final digest = Sha256Sink.hex(content);
    final manifest = _makeManifestJson(
      projectId: 'my_game',
      files: [
        {'path': 'src/main.py', 'size': content.length, 'sha256': digest},
      ],
    );

    final source = InMemoryBundleArchiveSource([
      InMemoryBundleArchiveEntry(
        path: BundleImportVerifier.manifestFileName,
        bytes: utf8.encode(jsonEncode(manifest)),
      ),
      InMemoryBundleArchiveEntry(
        path: 'src/main.py',
        bytes: content,
      ),
    ]);

    final importer = BundleStagedImporter(
      stagingNameGenerator: () => '.import-staging-test-1',
    );
    final result = await importer.importBundle(
      projectsRoot: tempRoot.path,
      source: source,
    );

    expect(result.ok, isTrue);
    expect(result.destinationPath, isNotNull);
    final imported = File(p.join(result.destinationPath!, 'src', 'main.py'));
    expect(await imported.exists(), isTrue);
    expect(Sha256Sink.hex(await imported.readAsBytes()), digest);
    expect(leftoverStagingDirs(), isEmpty);
  });

  test('refuses to overwrite an existing project', () async {
    final existingDir = Directory(p.join(tempRoot.path, 'existing_app'));
    await existingDir.create(recursive: true);
    final sentinel = File(p.join(existingDir.path, 'keep.txt'));
    await sentinel.writeAsString('do-not-touch');

    final content = utf8.encode('new content');
    final manifest = _makeManifestJson(
      projectId: 'existing_app',
      files: [
        {
          'path': 'src/main.py',
          'size': content.length,
          'sha256': Sha256Sink.hex(content),
        },
      ],
    );

    final source = InMemoryBundleArchiveSource([
      InMemoryBundleArchiveEntry(
        path: BundleImportVerifier.manifestFileName,
        bytes: utf8.encode(jsonEncode(manifest)),
      ),
      InMemoryBundleArchiveEntry(path: 'src/main.py', bytes: content),
    ]);

    final importer = BundleStagedImporter(
      stagingNameGenerator: () => '.import-staging-test-2',
    );
    final result = await importer.importBundle(
      projectsRoot: tempRoot.path,
      source: source,
    );

    expect(result.ok, isFalse);
    expect(
      result.issues.map((i) => i.code),
      [BundleImportIssueCode.destinationExists],
    );
    expect(await sentinel.readAsString(), 'do-not-touch');
    expect(leftoverStagingDirs(), isEmpty);
  });

  test('cleans up staging dir on sha256 mismatch', () async {
    final content = utf8.encode('hello world');
    final manifest = _makeManifestJson(
      projectId: 'bad_hash',
      files: [
        {
          'path': 'src/main.py',
          'size': content.length,
          'sha256': Sha256Sink.hex(utf8.encode('wrong value')),
        },
      ],
    );

    final source = InMemoryBundleArchiveSource([
      InMemoryBundleArchiveEntry(
        path: BundleImportVerifier.manifestFileName,
        bytes: utf8.encode(jsonEncode(manifest)),
      ),
      InMemoryBundleArchiveEntry(path: 'src/main.py', bytes: content),
    ]);

    final importer = BundleStagedImporter(
      stagingNameGenerator: () => '.import-staging-test-3',
    );
    final result = await importer.importBundle(
      projectsRoot: tempRoot.path,
      source: source,
    );

    expect(result.ok, isFalse);
    expect(
      result.issues.map((i) => i.code),
      contains(BundleImportIssueCode.sha256Mismatch),
    );
    expect(
        await Directory(p.join(tempRoot.path, 'bad_hash')).exists(), isFalse);
    expect(leftoverStagingDirs(), isEmpty);
  });

  test('cleans up staging dir on injected mid-write I/O failure', () async {
    final content = utf8.encode('0123456789');
    final manifest = _makeManifestJson(
      projectId: 'io_fail',
      files: [
        {
          'path': 'src/main.py',
          'size': content.length,
          'sha256': Sha256Sink.hex(content),
        },
      ],
    );

    final source = InMemoryBundleArchiveSource([
      InMemoryBundleArchiveEntry(
        path: BundleImportVerifier.manifestFileName,
        bytes: utf8.encode(jsonEncode(manifest)),
      ),
      InMemoryBundleArchiveEntry(path: 'src/main.py', bytes: content),
    ]);

    final importer = BundleStagedImporter(
      stagingNameGenerator: () => '.import-staging-test-4',
      onWriteChunk: (_, __) async {
        throw const FileSystemException('Disk full');
      },
    );
    final result = await importer.importBundle(
      projectsRoot: tempRoot.path,
      source: source,
    );

    expect(result.ok, isFalse);
    expect(
      result.issues.map((i) => i.code),
      contains(BundleImportIssueCode.publishFailed),
    );
    expect(await Directory(p.join(tempRoot.path, 'io_fail')).exists(), isFalse);
    expect(leftoverStagingDirs(), isEmpty);
  });
}
