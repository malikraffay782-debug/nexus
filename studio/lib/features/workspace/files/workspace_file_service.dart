import 'dart:convert';
import 'dart:io';

import 'asset_importer.dart';
import 'workspace_paths.dart';

class WorkspaceEntry {
  const WorkspaceEntry({
    required this.name,
    required this.relPath,
    required this.isDir,
    required this.depth,
    this.isTruncationMarker = false,
  });

  final String name;
  final String relPath;
  final bool isDir;
  final int depth;

  /// True when the tree hit [_maxEntries] and listing was cut short.
  final bool isTruncationMarker;
}

class _RawChild {
  _RawChild(this.name, this.isDir);
  final String name;
  final bool isDir;
}

/// Plain dart:io file operations for one project. Every path goes through
/// [WorkspacePaths.resolve], so nothing outside the project can be touched.
class WorkspaceFileService {
  WorkspaceFileService(String projectPath)
      : paths = WorkspacePaths(projectPath);

  final WorkspacePaths paths;

  static const int maxEditableBytes = 256 * 1024; // 256 KB — 2 GB phones
  static const int _maxEntries = 2000;

  Future<List<WorkspaceEntry>> listTree() async {
    final out = <WorkspaceEntry>[];

    // Controlled root-level files (README.md, NOTES.md) — not arbitrary root.
    for (final name in WorkspacePaths.rootFiles) {
      final abs = '${paths.root}/$name';
      if (WorkspacePaths.typeOf(abs) == FileSystemEntityType.file) {
        out.add(WorkspaceEntry(
          name: name,
          relPath: name,
          isDir: false,
          depth: 0,
        ));
      }
    }

    for (final top in WorkspacePaths.topDirs) {
      final abs = '${paths.root}/$top';
      // Ensure allowed top-level folders exist (old projects get notes, etc.).
      if (WorkspacePaths.typeOf(abs) == FileSystemEntityType.notFound) {
        try {
          await Directory(abs).create();
        } on FileSystemException {
          continue;
        }
      }
      if (WorkspacePaths.typeOf(abs) != FileSystemEntityType.directory) {
        continue;
      }
      out.add(WorkspaceEntry(name: top, relPath: top, isDir: true, depth: 0));
      await _walk(abs, top, 1, out);
    }
    if (out.length >= _maxEntries) {
      out.add(const WorkspaceEntry(
        name: '… list truncated',
        relPath: '__nexus_truncated__',
        isDir: false,
        depth: 0,
        isTruncationMarker: true,
      ));
    }
    return out;
  }

  Future<void> _walk(
    String absDir,
    String relDir,
    int depth,
    List<WorkspaceEntry> out,
  ) async {
    if (depth > WorkspacePaths.maxDepth || out.length >= _maxEntries) return;

    final raw = <_RawChild>[];
    try {
      await for (final e in Directory(absDir).list(followLinks: false)) {
        if (e is Link) continue; // never follow / show symlinks
        // Bound memory while scanning, not only after sort.
        if (raw.length >= _maxEntries) break;
        final name = e.path.substring(e.path.lastIndexOf('/') + 1);
        if (name.endsWith('.nexus_tmp')) continue; // crash leftovers
        if (!WorkspacePaths.isValidSegment(name)) continue;
        raw.add(_RawChild(name, e is Directory));
      }
    } on FileSystemException {
      return;
    }

    raw.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    for (final c in raw) {
      if (out.length >= _maxEntries) return;
      final rel = '$relDir/${c.name}';
      out.add(WorkspaceEntry(
        name: c.name,
        relPath: rel,
        isDir: c.isDir,
        depth: depth,
      ));
      if (c.isDir) {
        await _walk('$absDir/${c.name}', rel, depth + 1, out);
      }
    }
  }

  /// Image files under assets/ for scene sprite chips (capped, shallow).
  Future<List<String>> listAssetImages({int max = 32}) async {
    final out = <String>[];
    final rootAbs = '${paths.root}/assets';
    if (WorkspacePaths.typeOf(rootAbs) != FileSystemEntityType.directory) {
      return out;
    }
    Future<void> walk(String absDir, String relDir, int depth) async {
      if (out.length >= max || depth > 3) return;
      try {
        await for (final e in Directory(absDir).list(followLinks: false)) {
          if (out.length >= max) return;
          if (e is Link) continue;
          final name = e.path.substring(e.path.lastIndexOf('/') + 1);
          if (!WorkspacePaths.isValidSegment(name)) continue;
          final rel = relDir.isEmpty ? 'assets/$name' : '$relDir/$name';
          if (e is Directory) {
            await walk(e.path, rel, depth + 1);
          } else if (e is File) {
            final lower = name.toLowerCase();
            if (lower.endsWith('.png') ||
                lower.endsWith('.jpg') ||
                lower.endsWith('.jpeg') ||
                lower.endsWith('.webp')) {
              if (!rel.contains('..') && rel.startsWith('assets/')) {
                out.add(rel);
              }
            }
          }
        }
      } on FileSystemException {
        return;
      }
    }

    await walk(rootAbs, 'assets', 1);
    out.sort();
    return out;
  }

  /// Custom mesh wire ids under `assets/meshes/{id}.json` (capped).
  /// Returns only the id token (no path / extension) for [SceneMeshes.normalize].
  Future<List<String>> listAssetMeshes({int max = 24}) async {
    final out = <String>[];
    final dirAbs = '${paths.root}/assets/meshes';
    if (WorkspacePaths.typeOf(dirAbs) != FileSystemEntityType.directory) {
      return out;
    }
    try {
      await for (final e in Directory(dirAbs).list(followLinks: false)) {
        if (out.length >= max) break;
        if (e is! File) continue;
        final name = e.path.substring(e.path.lastIndexOf('/') + 1);
        if (!WorkspacePaths.isValidSegment(name)) continue;
        final lower = name.toLowerCase();
        if (!lower.endsWith('.json')) continue;
        final id = lower.substring(0, lower.length - 5); // strip .json
        // Skip built-in mesh tokens (sword/crate/chest/metalcase).
        if (id.isEmpty ||
            id == 'sword' ||
            id == 'crate' ||
            id == 'chest' ||
            id == 'metalcase') {
          continue;
        }
        if (!RegExp(r'^[a-z][a-z0-9_]{0,31}$').hasMatch(id)) continue;
        out.add(id);
      }
    } on FileSystemException {
      return out;
    }
    out.sort();
    return out;
  }

  Future<String> readText(String rel) async {
    final abs = paths.resolve(rel);
    if (WorkspacePaths.typeOf(abs) != FileSystemEntityType.file) {
      throw const WorkspaceException('File does not exist');
    }
    final file = File(abs);
    final len = await file.length();
    if (len > maxEditableBytes) {
      throw WorkspaceException(
          'File is too large to edit (${(len / 1024).round()} KB)');
    }
    final bytes = await file.readAsBytes();
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw const WorkspaceException('Not a UTF-8 text file');
    }
  }

  /// Writes via temp file + rename so a crash never leaves a half-written file.
  Future<void> writeText(String rel, String content) async {
    final abs = paths.resolve(rel);
    if (WorkspacePaths.typeOf(abs) != FileSystemEntityType.file) {
      throw const WorkspaceException('File no longer exists');
    }
    // Match readText budget so saves cannot create files the editor cannot reopen.
    final bytes = utf8.encode(content);
    if (bytes.length > maxEditableBytes) {
      throw WorkspaceException(
        'Content is too large to save '
        '(${(bytes.length / 1024).round()} KB; max '
        '${maxEditableBytes ~/ 1024} KB)',
      );
    }
    final tmpPath = '$abs.${DateTime.now().microsecondsSinceEpoch}.nexus_tmp';
    try {
      if (WorkspacePaths.typeOf(tmpPath) != FileSystemEntityType.notFound) {
        await File(tmpPath).delete();
      }
      final tmp = File(tmpPath);
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(abs);
    } on FileSystemException catch (e) {
      try {
        final tmp = File(tmpPath);
        if (tmp.existsSync()) await tmp.delete();
      } catch (_) {}
      throw WorkspaceException('Save failed: ${e.message}');
    }
  }

  /// Imports image [bytes] under `assets/` through
  /// [WorkspaceAssetImporter] — the same project root and containment
  /// invariants, with all validation living in the importer.
  Future<String> importAssetBytes({
    required String name,
    required List<int> bytes,
    bool overwrite = false,
  }) {
    final imp = WorkspaceAssetImporter(paths.root);
    return imp.importImage(name: name, bytes: bytes, overwrite: overwrite);
  }

  /// Creates an empty file in [parentRel]. Returns its relative path.
  Future<String> createFile(String parentRel, String name) async {
    final rel = await _childRel(parentRel, name);
    final abs = paths.resolve(rel);
    try {
      await File(abs).create(exclusive: true);
    } on FileSystemException catch (e) {
      throw WorkspaceException('Could not create file: ${e.message}');
    }
    return rel;
  }

  Future<String> createFolder(String parentRel, String name) async {
    final rel = await _childRel(parentRel, name);
    final abs = paths.resolve(rel);
    try {
      await Directory(abs).create();
    } on FileSystemException catch (e) {
      throw WorkspaceException('Could not create folder: ${e.message}');
    }
    return rel;
  }

  /// Creates a controlled root-level file (README.md / NOTES.md only).
  Future<String> createRootFile(String name) async {
    final clean = WorkspacePaths.validateName(name);
    if (!WorkspacePaths.isRootFile(clean)) {
      throw const WorkspaceException(
        'Only README.md or NOTES.md can be created at project root',
      );
    }
    final abs = paths.resolve(clean);
    if (WorkspacePaths.typeOf(abs) != FileSystemEntityType.notFound) {
      throw const WorkspaceException('A file with that name already exists');
    }
    try {
      await File(abs).create(exclusive: true);
    } on FileSystemException catch (e) {
      throw WorkspaceException('Could not create file: ${e.message}');
    }
    return clean;
  }

  Future<String> _childRel(String parentRel, String name) async {
    final clean = WorkspacePaths.validateName(name);
    final parentAbs = paths.resolve(parentRel);
    if (WorkspacePaths.typeOf(parentAbs) != FileSystemEntityType.directory) {
      throw const WorkspaceException('Parent folder does not exist');
    }
    final rel = '$parentRel/$clean';
    final abs = paths.resolve(rel);
    if (WorkspacePaths.typeOf(abs) != FileSystemEntityType.notFound) {
      throw const WorkspaceException('A file or folder with that name exists');
    }
    return rel;
  }

  Future<void> deleteFile(String rel) async {
    final normalized = rel.trim();
    // Entry point required by native ProjectMount / Run.
    if (normalized == 'src/main.py') {
      throw const WorkspaceException(
        'Cannot delete src/main.py — it is the project entry script',
      );
    }
    final abs = paths.resolve(rel);
    if (WorkspacePaths.typeOf(abs) != FileSystemEntityType.file) {
      throw const WorkspaceException('Only files can be deleted');
    }
    try {
      await File(abs).delete();
    } on FileSystemException catch (e) {
      throw WorkspaceException('Delete failed: ${e.message}');
    }
  }

  /// Deletes an empty folder only. Non-empty folders are refused (safe default).
  Future<void> deleteFolder(String rel) async {
    final abs = paths.resolve(rel);
    if (WorkspacePaths.typeOf(abs) != FileSystemEntityType.directory) {
      throw const WorkspaceException('Not a folder');
    }
    // Never delete top-level project dirs (src/assets/scenes/screens/notes).
    // Use the same trimmed form that resolve() validated; otherwise " scenes"
    // would pass this guard while resolving to the real top-level folder.
    final parts = rel.trim().split('/');
    if (parts.length == 1 && WorkspacePaths.topDirs.contains(parts.first)) {
      throw const WorkspaceException('Cannot delete top-level project folders');
    }
    final dir = Directory(abs);
    try {
      await for (final _ in dir.list(followLinks: false)) {
        throw const WorkspaceException(
          'Folder is not empty. Delete files inside first.',
        );
      }
      await dir.delete();
    } on WorkspaceException {
      rethrow;
    } on FileSystemException catch (e) {
      throw WorkspaceException('Delete folder failed: ${e.message}');
    }
  }
}
