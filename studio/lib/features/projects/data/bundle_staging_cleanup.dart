import 'dart:io';

import 'package:path/path.dart' as p;

/// Removes orphaned `.import-staging-*` directories left behind by a failed or
/// interrupted native bundle import.
///
/// Scope is deliberately narrow:
///  - only **direct children** of the projects root are inspected (no recursion);
///  - only directories whose name starts with [stagingPrefix] and whose last
///    modification is older than [maxAge] are removed (so a live import that
///    still owns its staging dir is never touched);
///  - symlinks, regular files, real project folders and any name that only
///    resembles the prefix (e.g. `.import-staging` without a dash, or
///    `import-staging-x` without a leading dot) are always skipped;
///  - the resolved path of every candidate is confirmed to stay inside the
///    projects root before it is deleted;
///  - one delete failing never stops the rest, and this helper never throws.
class OrphanStagingCleanup {
  OrphanStagingCleanup({
    this.stagingPrefix = kImportStagingPrefix,
    this.maxAge = const Duration(minutes: 5),
    DateTime Function()? now,
    Directory Function(String) directoryFactory = _defaultDirectory,
    Future<void> Function(String resolvedPath)? deleteDirectory,
  })  : _now = now ?? _defaultNow,
        _directoryFactory = directoryFactory,
        _deleteDirectory = deleteDirectory ?? _defaultDelete;

  /// Must match the native `defaultStagingName()` prefix exactly.
  static const String kImportStagingPrefix = '.import-staging-';

  final String stagingPrefix;
  final Duration maxAge;
  final DateTime Function() _now;
  final Directory Function(String) _directoryFactory;
  final Future<void> Function(String resolvedPath) _deleteDirectory;

  static DateTime _defaultNow() => DateTime.now();
  static Directory _defaultDirectory(String path) => Directory(path);
  static Future<void> _defaultDelete(String resolvedPath) async {
    await Directory(resolvedPath).delete(recursive: true);
  }

  Future<OrphanStagingCleanupResult> cleanup(String projectsRoot) async {
    Directory root;
    try {
      root = _directoryFactory(projectsRoot);
    } catch (_) {
      return const OrphanStagingCleanupResult(
        errors: ['Invalid projects root'],
      );
    }

    List<FileSystemEntity> children;
    try {
      children = await root.list(followLinks: false).toList();
    } catch (_) {
      return const OrphanStagingCleanupResult(
        errors: ['Could not read projects root'],
      );
    }

    var deleted = 0;
    var skipped = 0;
    var failed = 0;
    final errors = <String>[];

    final rootReal = await _safeResolve(projectsRoot);
    if (rootReal == null) {
      return const OrphanStagingCleanupResult(
        errors: ['Could not resolve projects root'],
      );
    }

    for (final entity in children) {
      final name = p.basename(entity.path);
      if (!name.startsWith(stagingPrefix)) {
        skipped += 1;
        continue;
      }

      final type = await _safeType(entity.path);
      if (type != FileSystemEntityType.directory) {
        // Symlinks, files and anything else are never deleted.
        skipped += 1;
        continue;
      }

      final modified = await _safeModified(entity.path);
      if (modified == null) {
        skipped += 1;
        continue;
      }
      if (_now().difference(modified) < maxAge) {
        // Still inside the safety window: an import may own this dir.
        skipped += 1;
        continue;
      }

      final resolved = await _safeResolve(entity.path);
      if (resolved == null) {
        skipped += 1;
        continue;
      }
      if (!p.isWithin(rootReal, resolved) || p.equals(rootReal, resolved)) {
        // Not strictly inside the projects root: never delete.
        skipped += 1;
        continue;
      }

      try {
        await _deleteDirectory(resolved);
        deleted += 1;
      } catch (e) {
        failed += 1;
        errors.add('Failed to delete ${entity.path}: $e');
      }
    }

    return OrphanStagingCleanupResult(
      deleted: deleted,
      skipped: skipped,
      failed: failed,
      errors: List.unmodifiable(errors),
    );
  }

  Future<FileSystemEntityType> _safeType(String path) async {
    try {
      return await FileSystemEntity.type(path, followLinks: false);
    } catch (_) {
      return FileSystemEntityType.notFound;
    }
  }

  Future<DateTime?> _safeModified(String path) async {
    try {
      return (await FileStat.stat(path)).modified;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _safeResolve(String path) async {
    try {
      return await Directory(path).resolveSymbolicLinks();
    } catch (_) {
      return null;
    }
  }
}

class OrphanStagingCleanupResult {
  const OrphanStagingCleanupResult({
    this.deleted = 0,
    this.skipped = 0,
    this.failed = 0,
    this.errors = const [],
  });

  final int deleted;
  final int skipped;
  final int failed;
  final List<String> errors;
}
