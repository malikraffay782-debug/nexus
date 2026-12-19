import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/data/bundle_staging_cleanup.dart';

// Directory has no cross-platform setLastModified, so on the (Linux) CI runner
// we use `touch -d` to backdate a directory's modification time.
Future<void> _backdate(String path, DateTime when) async {
  await Process.run('touch', ['-d', when.toIso8601String(), path]);
}

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('staging_test_');
  });

  tearDown(() {
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } catch (_) {}
  });

  final fixedNow = DateTime(2024, 6, 1, 12, 0, 0);

  Future<Directory> makeDir(String name, Duration age) async {
    final dir = await Directory.fromUri(root.uri.resolve(name)).create();
    await _backdate(dir.path, fixedNow.subtract(age));
    return dir;
  }

  Future<File> makeFile(String name) async {
    final file = File.fromUri(root.uri.resolve(name));
    return file.writeAsString('x');
  }

  test('deletes an old .import-staging- directory', () async {
    await makeDir('.import-staging-old', const Duration(minutes: 10));

    final result = await OrphanStagingCleanup(
      now: () => fixedNow,
    ).cleanup(root.path);

    expect(result.deleted, 1);
    expect(result.failed, 0);
    expect(
      Directory.fromUri(root.uri.resolve('.import-staging-old')).existsSync(),
      isFalse,
    );
  });

  test('keeps a fresh .import-staging- directory within the threshold',
      () async {
    await makeDir('.import-staging-fresh', const Duration(seconds: 30));

    final result = await OrphanStagingCleanup(
      now: () => fixedNow,
    ).cleanup(root.path);

    expect(result.deleted, 0);
    expect(
      Directory.fromUri(root.uri.resolve('.import-staging-fresh')).existsSync(),
      isTrue,
    );
  });

  test('never deletes real projects, lookalikes, files, or symlinks', () async {
    await makeDir('real-project', const Duration(minutes: 10));
    await makeDir('.import-staging', const Duration(minutes: 10));
    await makeDir('import-staging-x', const Duration(minutes: 10));
    await makeFile('.import-staging-file');
    final target = await makeDir('target-project', const Duration(minutes: 10));
    final link = Link.fromUri(root.uri.resolve('.import-staging-link'));
    link.createSync(target.path);

    final result = await OrphanStagingCleanup(
      now: () => fixedNow,
    ).cleanup(root.path);

    // Only deleteable candidate was none: all were skipped.
    expect(result.deleted, 0);
    expect(result.skipped, greaterThanOrEqualTo(5));
    expect(
      Directory.fromUri(root.uri.resolve('real-project')).existsSync(),
      isTrue,
    );
    expect(
      Directory.fromUri(root.uri.resolve('.import-staging')).existsSync(),
      isTrue,
    );
    expect(
      Directory.fromUri(root.uri.resolve('import-staging-x')).existsSync(),
      isTrue,
    );
    expect(
      File.fromUri(root.uri.resolve('.import-staging-file')).existsSync(),
      isTrue,
    );
    expect(link.existsSync(), isTrue);
    expect(target.existsSync(), isTrue);
  });

  test('keeps a symlink that uses the staging name; target intact', () async {
    final target = await makeDir('target-project', const Duration(minutes: 10));
    final link = Link.fromUri(root.uri.resolve('.import-staging-sym'));
    link.createSync(target.path);

    final result = await OrphanStagingCleanup(
      now: () => fixedNow,
    ).cleanup(root.path);

    expect(result.deleted, 0);
    expect(link.existsSync(), isTrue);
    expect(target.existsSync(), isTrue);
  });

  test('continues past a single delete failure', () async {
    await makeDir('.import-staging-good', const Duration(minutes: 10));
    await makeDir('.import-staging-bad', const Duration(minutes: 10));

    final result = await OrphanStagingCleanup(
      now: () => fixedNow,
      deleteDirectory: (path) {
        if (path.contains('bad')) {
          throw FileSystemException('locked', path);
        }
        return Directory(path).delete(recursive: true);
      },
    ).cleanup(root.path);

    expect(result.deleted, 1);
    expect(result.failed, 1);
    expect(
      Directory.fromUri(root.uri.resolve('.import-staging-good')).existsSync(),
      isFalse,
    );
    expect(
      Directory.fromUri(root.uri.resolve('.import-staging-bad')).existsSync(),
      isTrue,
    );
  });

  test('does not throw on an unreadable root', () async {
    final result = await OrphanStagingCleanup(
      now: () => fixedNow,
    ).cleanup(
        '/nonexistent/path/that/does/not/exist/${DateTime.now().microsecondsSinceEpoch}');

    expect(result.deleted, 0);
    expect(result.failed, 0);
    expect(result.errors, isNotEmpty);
  });
}
