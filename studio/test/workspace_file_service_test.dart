import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/files/workspace_file_service.dart';
import 'package:nexus_studio/features/workspace/files/workspace_paths.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late WorkspaceFileService svc;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('nexus_wfs_');
    for (final d in WorkspacePaths.topDirs) {
      Directory(p.join(tmp.path, d)).createSync();
    }
    svc = WorkspaceFileService(tmp.path);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('deleteFolder guards', () {
    test('refuses top-level folders, including when the name has spaces',
        () async {
      await expectLater(
          svc.deleteFolder('scenes'), throwsA(isA<WorkspaceException>()));
      // Previously " scenes" passed the guard because the raw string was split.
      await expectLater(
          svc.deleteFolder(' scenes'), throwsA(isA<WorkspaceException>()));
      expect(Directory(p.join(tmp.path, 'scenes')).existsSync(), isTrue);
    });

    test('still deletes an empty nested folder', () async {
      final nested = Directory(p.join(tmp.path, 'src', 'tmpdir'))..createSync();
      await svc.deleteFolder('src/tmpdir');
      expect(nested.existsSync(), isFalse);
    });
  });

  group('reserved .nexus_tmp names', () {
    test('createFile refuses reserved .nexus_tmp names', () async {
      await expectLater(svc.createFile('src', 'notes.nexus_tmp'),
          throwsA(isA<WorkspaceException>()));
      final path = p.join(tmp.path, 'src', 'notes.nexus_tmp');
      expect(File(path).existsSync(), isFalse);
    });
  });

  group('names with digits and capitals', () {
    test('createFile and createRootFile accept them', () async {
      final rel = await svc.createFile('src', 'level1.py');
      expect(File(p.join(tmp.path, rel)).existsSync(), isTrue);

      final root = await svc.createRootFile('README.md');
      expect(File(p.join(tmp.path, root)).existsSync(), isTrue);
    });
  });
}
