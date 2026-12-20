import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/files/asset_importer.dart';
import 'package:nexus_studio/features/workspace/files/workspace_paths.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late WorkspaceAssetImporter imp;
  late String assetsDir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('nexus_import_');
    for (final d in WorkspacePaths.topDirs) {
      Directory(p.join(tmp.path, d)).createSync();
    }
    assetsDir = p.join(tmp.path, 'assets');
    imp = WorkspaceAssetImporter(tmp.path);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  List<String> tmpLeftovers(String dir) {
    final out = <String>[];
    for (final e in Directory(dir).listSync(followLinks: false)) {
      if (e.path.endsWith('.nexus_tmp')) out.add(e.path);
    }
    return out;
  }

  group('path validation', () {
    test('imports a bare name into assets/ atomically', () async {
      const sig = [137, 80, 78, 71];
      final rel = await imp.importImage(name: 'hero.png', bytes: sig);
      expect(rel, 'assets/hero.png');
      final file = File(p.join(assetsDir, 'hero.png'));
      expect(file.readAsBytesSync(), sig);
      expect(tmpLeftovers(assetsDir), isEmpty);
    });

    test('accepts a full assets/ path with an uppercase extension', () async {
      Directory(p.join(assetsDir, 'ui')).createSync();
      expect(
        await imp.importImage(name: 'assets/ui/Hero.PNG', bytes: const [1]),
        'assets/ui/Hero.PNG',
      );
      expect(File(p.join(assetsDir, 'ui', 'Hero.PNG')).existsSync(), isTrue);
    });

    test('rejects traversal in the name', () async {
      const bytes = [1];
      await expectLater(
        imp.importImage(name: '../evil.png', bytes: bytes),
        throwsA(isA<WorkspaceException>()),
      );
      await expectLater(
        imp.importImage(name: 'assets/../../evil.png', bytes: bytes),
        throwsA(isA<WorkspaceException>()),
      );
      await expectLater(
        imp.importImage(name: 'assets\\evil.png', bytes: bytes),
        throwsA(isA<WorkspaceException>()),
      );
      expect(tmpLeftovers(assetsDir), isEmpty);
    });

    test('rejects an absolute path', () async {
      await expectLater(
        imp.importImage(name: '/etc/passwd.png', bytes: const [1]),
        throwsA(isA<WorkspaceException>()),
      );
    });

    test('rejects a symlinked folder in the path', () async {
      final real = Directory(p.join(tmp.path, 'real'))..createSync();
      Link(p.join(assetsDir, 'link')).createSync(real.path);
      await expectLater(
        imp.importImage(name: 'assets/link/hero.png', bytes: const [1]),
        throwsA(isA<WorkspaceException>()),
      );
      expect(tmpLeftovers(assetsDir), isEmpty);
    });

    test('rejects names containing .nexus_tmp', () async {
      await expectLater(
        imp.importImage(name: 'x.nexus_tmp.png', bytes: const [1]),
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.message,
            'message',
            contains('.nexus_tmp'),
          ),
        ),
      );
      expect(tmpLeftovers(assetsDir), isEmpty);
    });

    test('rejects extensions outside the allow-list', () async {
      for (final name in ['hero.gif', 'hero', 'hero.png.exe']) {
        await expectLater(
          imp.importImage(name: name, bytes: const [1]),
          throwsA(
            isA<WorkspaceException>().having(
              (e) => e.message,
              'message',
              contains('extension'),
            ),
          ),
        );
      }
    });

    test('rejects a wrong top-level folder', () async {
      await expectLater(
        imp.importImage(name: 'src/hero.png', bytes: const [1]),
        throwsA(isA<WorkspaceException>()),
      );
    });

    test('rejects invalid characters in the name', () async {
      await expectLater(
        imp.importImage(name: 'a:b.png', bytes: const [1]),
        throwsA(isA<WorkspaceException>()),
      );
    });

    test('rejects an empty name', () async {
      await expectLater(
        imp.importImage(name: '  ', bytes: const [1]),
        throwsA(isA<WorkspaceException>()),
      );
    });
  });

  group('size cap', () {
    test('rejects empty content', () async {
      await expectLater(
        imp.importImage(name: 'a.png', bytes: const []),
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.message,
            'message',
            contains('empty'),
          ),
        ),
      );
      expect(File(p.join(assetsDir, 'a.png')).existsSync(), isFalse);
    });

    test('rejects content over the cap', () async {
      final over = Uint8List(WorkspaceAssetImporter.maxAssetBytes + 1);
      await expectLater(
        imp.importImage(name: 'big.png', bytes: over),
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.message,
            'message',
            contains('too large'),
          ),
        ),
      );
      expect(File(p.join(assetsDir, 'big.png')).existsSync(), isFalse);
      expect(tmpLeftovers(assetsDir), isEmpty);
    });

    test('accepts content exactly at the cap', () async {
      final at = Uint8List(WorkspaceAssetImporter.maxAssetBytes);
      final rel = await imp.importImage(name: 'full.png', bytes: at);
      expect(rel, 'assets/full.png');
      expect(
        File(p.join(assetsDir, 'full.png')).lengthSync(),
        WorkspaceAssetImporter.maxAssetBytes,
      );
      expect(tmpLeftovers(assetsDir), isEmpty);
    });
  });

  group('overwrite and atomicity', () {
    test('refuses to replace an existing file unless asked', () async {
      const one = [1, 1, 1];
      await imp.importImage(name: 'hero.png', bytes: one);
      await expectLater(
        imp.importImage(name: 'hero.png', bytes: const [2, 2]),
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.message,
            'message',
            contains('already exists'),
          ),
        ),
      );
      final file = File(p.join(assetsDir, 'hero.png'));
      expect(file.readAsBytesSync(), one);
      expect(tmpLeftovers(assetsDir), isEmpty);
    });

    test('replaces an existing file when overwrite is set', () async {
      const one = [1, 1, 1];
      const two = [2, 2, 2];
      await imp.importImage(name: 'hero.png', bytes: one);
      await imp.importImage(name: 'hero.png', bytes: two, overwrite: true);
      expect(File(p.join(assetsDir, 'hero.png')).readAsBytesSync(), two);
      expect(tmpLeftovers(assetsDir), isEmpty);
    });

    test('cleans up the temp file when the rename fails', () async {
      final victim = Directory(p.join(assetsDir, 'folder.png'));
      victim.createSync();
      await expectLater(
        imp.importImage(name: 'folder.png', bytes: const [1], overwrite: true),
        throwsA(isA<WorkspaceException>()),
      );
      expect(victim.existsSync(), isTrue);
      expect(tmpLeftovers(assetsDir), isEmpty);
    });
  });

  group('parent folder', () {
    test('rejects a missing nested parent folder', () async {
      await expectLater(
        imp.importImage(name: 'assets/sub/hero.png', bytes: const [1]),
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.message,
            'message',
            contains('Parent folder'),
          ),
        ),
      );
      expect(File(p.join(assetsDir, 'sub')).existsSync(), isFalse);
      expect(tmpLeftovers(assetsDir), isEmpty);
    });
  });
}
