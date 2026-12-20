import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/files/workspace_paths.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempRoot;
  late WorkspacePaths paths;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('nexus_ws_paths_');
    paths = WorkspacePaths(tempRoot.path);
  });

  tearDown(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  group('shape validation (no FS needed)', () {
    test('rejects parent segments and absolute paths', () {
      expect(
          () => paths.resolve('../secret'), throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('/etc/passwd'),
          throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('src/../../etc/passwd'),
          throwsA(isA<WorkspaceException>()));
    });

    test('rejects empty segments, trailing slash, leading slash', () {
      expect(() => paths.resolve('src//main.py'),
          throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('src/main.py/'),
          throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('/src/main.py'),
          throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve(''), throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('   '), throwsA(isA<WorkspaceException>()));
    });

    test('rejects bad characters and names starting with dot', () {
      expect(() => paths.resolve('src/foo*.py'),
          throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('src/foo:bar.py'),
          throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('src/.hidden'),
          throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('src/..'), throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('src/.'), throwsA(isA<WorkspaceException>()));
    });

    test('rejects paths deeper than maxDepth', () {
      // parts = top + maxDepth nested → length = maxDepth + 1 is allowed
      final okParts = List.filled(WorkspacePaths.maxDepth, 'a');
      final ok = 'src/${okParts.join('/')}';
      expect(() => paths.resolve(ok), returnsNormally);

      final deepParts = List.filled(WorkspacePaths.maxDepth + 1, 'a');
      final deep = 'src/${deepParts.join('/')}';
      expect(() => paths.resolve(deep), throwsA(isA<WorkspaceException>()));
    });

    test('allows only topDirs and controlled root files', () {
      for (final top in WorkspacePaths.topDirs) {
        final resolved = paths.resolve('$top/file.txt');
        expect(resolved, contains('/$top/file.txt'));
        expect(
            p.isWithin(paths.root, resolved) || p.equals(paths.root, resolved),
            isTrue);
      }
      for (final root in WorkspacePaths.rootFiles) {
        final resolved = paths.resolve(root);
        expect(resolved, endsWith('/$root'));
      }
      expect(() => paths.resolve('README.txt'),
          throwsA(isA<WorkspaceException>()));
      expect(
          () => paths.resolve('secret.md'), throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('src2/main.py'),
          throwsA(isA<WorkspaceException>()));
    });

    test('names with digits and capitals are valid (regression guard)', () {
      expect(WorkspacePaths.validateName('file1.py'), 'file1.py');
      expect(WorkspacePaths.validateName('Level2.json'), 'Level2.json');
      expect(WorkspacePaths.validateName('README.md'), 'README.md');
      expect(paths.resolve('src/file1.py'), endsWith('/src/file1.py'));
      expect(
          paths.resolve('scenes/Level2.json'), endsWith('/scenes/Level2.json'));
    });

    test('validateName rejects invalid single names', () {
      expect(() => WorkspacePaths.validateName(''),
          throwsA(isA<WorkspaceException>()));
      expect(() => WorkspacePaths.validateName('..'),
          throwsA(isA<WorkspaceException>()));
      expect(() => WorkspacePaths.validateName('.hidden'),
          throwsA(isA<WorkspaceException>()));
      expect(
          () => WorkspacePaths.validateName(
              'a' * (WorkspacePaths.maxNameLength + 1)),
          throwsA(isA<WorkspaceException>()));
      expect(WorkspacePaths.validateName('main.py'), 'main.py');
    });

    test('rejects the reserved .nexus_tmp token', () {
      expect(() => WorkspacePaths.validateName('notes.nexus_tmp'),
          throwsA(isA<WorkspaceException>()));
      expect(() => WorkspacePaths.validateName('x.nexus_tmp.json'),
          throwsA(isA<WorkspaceException>()));
      expect(() => paths.resolve('src/foo.nexus_tmp'),
          throwsA(isA<WorkspaceException>()));
      expect(WorkspacePaths.validateName('notes.tmp'), 'notes.tmp');
    });
  });

  group('real filesystem containment & symlink rejection', () {
    test('resolved path stays inside project root', () {
      final resolved = paths.resolve('src/main.py');
      expect(p.isWithin(paths.root, resolved) || p.equals(paths.root, resolved),
          isTrue);
      expect(resolved.startsWith(paths.root), isTrue);
    });

    test('rejects project root that is a symlink', () {
      final real = Directory.systemTemp.createTempSync('nexus_real_');
      final linkPath = p.join(Directory.systemTemp.path,
          'nexus_link_${DateTime.now().microsecondsSinceEpoch}');
      try {
        Link(linkPath).createSync(real.path);
        expect(
          () => WorkspacePaths(linkPath).resolve('src/main.py'),
          throwsA(isA<WorkspaceException>()),
        );
      } finally {
        if (Link(linkPath).existsSync()) Link(linkPath).deleteSync();
        if (real.existsSync()) real.deleteSync(recursive: true);
      }
    });

    test('rejects intermediate symlink in path', () {
      // Create src/ as real dir, then a symlink inside it.
      final srcDir = Directory(p.join(tempRoot.path, 'src'))..createSync();
      final target =
          Directory.systemTemp.createTempSync('nexus_symlink_target_');
      final linkInside = p.join(srcDir.path, 'evil');
      try {
        Link(linkInside).createSync(target.path);
        expect(
          () => paths.resolve('src/evil/secret.txt'),
          throwsA(isA<WorkspaceException>()),
        );
      } finally {
        if (Link(linkInside).existsSync()) Link(linkInside).deleteSync();
        if (target.existsSync()) target.deleteSync(recursive: true);
      }
    });

    test('rejects final path component that is a symlink', () {
      final srcDir = Directory(p.join(tempRoot.path, 'src'))..createSync();
      final targetFile = File(p.join(Directory.systemTemp.path,
          'nexus_target_${DateTime.now().microsecondsSinceEpoch}.txt'))
        ..writeAsStringSync('x');
      final linkFile = p.join(srcDir.path, 'linked.py');
      try {
        Link(linkFile).createSync(targetFile.path);
        expect(
          () => paths.resolve('src/linked.py'),
          throwsA(isA<WorkspaceException>()),
        );
      } finally {
        if (Link(linkFile).existsSync()) Link(linkFile).deleteSync();
        if (targetFile.existsSync()) targetFile.deleteSync();
      }
    });
  });
}
