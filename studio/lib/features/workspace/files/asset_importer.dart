import 'dart:io';

import '../scene/scene_model.dart';
import 'workspace_paths.dart';

/// Pure-Dart import of image assets into `projects/<id>/assets/`.
///
/// No plugins and no UI: callers hand over bytes (from a picker, a bundle
/// or a script) and get back the project-relative path of the written
/// file. Every path passes [WorkspacePaths.resolve] and
/// [SceneSprites.normalize], so traversal, `.nexus_tmp` names, symlinks
/// and non-image extensions are rejected before any disk write. Writes
/// are atomic (temp file + rename) and never replace an existing file
/// unless [WorkspaceAssetImporter.importImage] is called with
/// `overwrite: true`.
class WorkspaceAssetImporter {
  WorkspaceAssetImporter(String projectPath)
      : _paths = WorkspacePaths(projectPath);

  final WorkspacePaths _paths;

  /// Hard cap for one imported asset. Sprite decode on the GL side is
  /// capped far lower; this bounds the write itself on 2 GB phones.
  static const int maxAssetBytes = 5 * 1024 * 1024;

  /// Image extensions accepted for import (lower-case, with dot).
  /// Must stay in sync with [SceneSprites.normalize]; both must pass.
  static const List<String> allowedExtensions = [
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
  ];

  /// Sanitizes [raw] into a bare file name safe for `assets/`.
  ///
  /// Takes the last path segment, strips [WorkspacePaths.unsafeChars],
  /// then applies [WorkspacePaths.validateName] (rejects empty, `.`,
  /// leading dots, `.nexus_tmp` and over-long names) plus the
  /// [allowedExtensions] allow-list. The extension is lower-cased; the
  /// stem keeps its original case. Throws [WorkspaceException] when no
  /// valid name can be produced.
  static String sanitizeAssetFileName(String raw) {
    final parts = raw.trim().split(RegExp(r'[/\\]'));
    var name = parts.last.trim().replaceAll(WorkspacePaths.unsafeChars, '');
    name = WorkspacePaths.validateName(name);
    final lower = name.toLowerCase();
    if (!allowedExtensions.any(lower.endsWith)) {
      throw WorkspaceException(
        'Unsupported asset extension: $name '
        '(allowed: ${allowedExtensions.join(', ')})',
      );
    }
    final dot = name.lastIndexOf('.');
    return '${name.substring(0, dot)}${name.substring(dot).toLowerCase()}';
  }

  /// First sanitized name that does not collide per [exists].
  ///
  /// Sanitizes [raw] with [sanitizeAssetFileName], then appends `_1`,
  /// `_2`, … to the stem — truncating the stem when needed — so the
  /// result always fits [WorkspacePaths.maxNameLength]. Throws when no
  /// free name is found within 9999 attempts.
  static String nextAvailableAssetName(
    String raw, {
    required bool Function(String name) exists,
  }) {
    final name = sanitizeAssetFileName(raw);
    if (!exists(name)) return name;
    final dot = name.lastIndexOf('.');
    final stem = name.substring(0, dot);
    final ext = name.substring(dot);
    final maxLen = WorkspacePaths.maxNameLength;
    for (var i = 1; i <= 9999; i++) {
      final suffix = '_$i';
      var s = stem;
      while (s.length + suffix.length + ext.length > maxLen) {
        s = s.substring(0, s.length - 1);
      }
      final candidate = '$s$suffix$ext';
      if (!exists(candidate)) return candidate;
    }
    throw WorkspaceException('No available name for "$name"');
  }

  /// Writes [bytes] under `assets/` and returns the project-relative path
  /// (e.g. `assets/hero.png`) for [SceneSprites.normalize] consumers.
  ///
  /// [name] is either a bare file name (`hero.png` → `assets/hero.png`)
  /// or a full path already rooted at `assets/` (`assets/ui/hero.png`).
  /// The target must not exist unless [overwrite] is set; a directory at
  /// the target path is never replaced. On any write failure the temp
  /// file is removed before the error surfaces.
  Future<String> importImage({
    required String name,
    required List<int> bytes,
    bool overwrite = false,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const WorkspaceException('Name is empty');
    }
    final rel = trimmed.contains('/') ? trimmed : 'assets/$trimmed';
    final lower = rel.toLowerCase();
    if (!allowedExtensions.any(lower.endsWith)) {
      throw WorkspaceException(
        'Unsupported asset extension: $trimmed '
        '(allowed: ${allowedExtensions.join(', ')})',
      );
    }
    if (SceneSprites.normalize(rel) != rel) {
      throw const WorkspaceException(
        'Invalid asset path (must be under assets/, no traversal)',
      );
    }
    final abs = _paths.resolve(rel);
    if (bytes.isEmpty) {
      throw const WorkspaceException('Asset content is empty');
    }
    if (bytes.length > maxAssetBytes) {
      throw WorkspaceException(
        'Asset is too large (${(bytes.length / 1024).round()} KB; '
        'max ${maxAssetBytes ~/ 1024} KB)',
      );
    }
    final exists = WorkspacePaths.typeOf(abs) != FileSystemEntityType.notFound;
    if (exists && !overwrite) {
      throw const WorkspaceException('An asset with that name already exists');
    }
    final parent = abs.substring(0, abs.lastIndexOf('/'));
    if (WorkspacePaths.typeOf(parent) != FileSystemEntityType.directory) {
      throw const WorkspaceException('Parent folder does not exist');
    }
    final tmp = '$abs.${DateTime.now().microsecondsSinceEpoch}.nexus_tmp';
    try {
      await File(tmp).writeAsBytes(bytes, flush: true);
      await File(tmp).rename(abs);
    } on FileSystemException catch (e) {
      try {
        final leftover = File(tmp);
        if (leftover.existsSync()) await leftover.delete();
      } catch (_) {
        // Best-effort cleanup; the wrapped error below still surfaces.
      }
      throw WorkspaceException('Import failed: ${e.message}');
    }
    return rel;
  }
}
