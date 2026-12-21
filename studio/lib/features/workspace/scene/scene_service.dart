import 'dart:convert';
import 'dart:io';

import '../files/workspace_paths.dart';
import 'scene_model.dart';
import 'scene_play_state.dart';

/// Read/write scene JSON under the project's scenes/ folder only.
class SceneService {
  SceneService(String projectPath) : paths = WorkspacePaths(projectPath);

  final WorkspacePaths paths;

  static const String rootRel = 'scenes';

  /// Lists scene file names (without path), e.g. ["main.json"].
  Future<List<String>> listScenes() async {
    final abs = paths.resolve(rootRel);
    final dir = Directory(abs);
    if (!await dir.exists()) {
      try {
        await dir.create(recursive: true);
      } catch (_) {
        return [];
      }
      return [];
    }

    final names = <String>[];
    await for (final e in dir.list(followLinks: false)) {
      if (e is! File) continue;
      final name = e.uri.pathSegments.isNotEmpty
          ? e.uri.pathSegments.last
          : e.path.split('/').last;
      if (!name.endsWith('.json')) continue;
      // Crash leftovers from atomic save — never show as scenes.
      if (name.contains('.nexus_tmp')) continue;
      if (!WorkspacePaths.isValidSegment(name)) continue;
      names.add(name);
    }
    names.sort();
    return names;
  }

  /// Scene files (sorted) whose nodes reference [assetRel] — e.g. before
  /// deleting or renaming `assets/hero.png`, call this to warn about
  /// scenes that still use it. Read-only: it never writes anything.
  /// Invalid paths return [] because [SceneSprites.normalize] rejects
  /// them, so no decoded node can ever store one. Unreadable scene
  /// files throw [WorkspaceException] — fail closed for safety checks.
  Future<List<String>> findScenesUsingAsset(String assetRel) async {
    final target = SceneSprites.normalize(assetRel);
    if (target.isEmpty) return const [];
    final hits = <String>[];
    for (final name in await listScenes()) {
      final doc = await load(name);
      if (doc.nodes.any((n) => n.sprite == target)) hits.add(name);
    }
    return hits;
  }

  /// Loads `scenes/[fileName]`. Every failure — missing, oversized,
  /// non-UTF-8, or corrupt JSON — surfaces as [WorkspaceException].
  Future<SceneDoc> load(String fileName) async {
    final rel = '$rootRel/${_validatedName(fileName)}';
    final abs = paths.resolve(rel);
    final file = File(abs);
    if (!await file.exists()) {
      throw const WorkspaceException('Scene file not found');
    }
    try {
      final len = await file.length();
      // Match editor budget; oversized scene JSON is rejected (2 GB safety).
      if (len > 2 * 1024 * 1024) {
        throw const WorkspaceException('Scene file is too large (max 2 MB)');
      }
      final text = await file.readAsString();
      return SceneDoc.decode(text);
    } on FormatException catch (e) {
      throw WorkspaceException(
        'Scene file is corrupt or invalid JSON: ${e.message}',
      );
    } catch (e) {
      if (e is WorkspaceException) rethrow;
      throw WorkspaceException('Scene file could not be read: $e');
    }
  }

  Future<void> save(String fileName, SceneDoc doc) async {
    final rel = '$rootRel/${_validatedName(fileName)}';
    final abs = paths.resolve(rel);
    final file = File(abs);
    await file.parent.create(recursive: true);
    await _atomicWrite(abs, doc.encodePretty());
  }

  /// Temp file + rename so a kill mid-write cannot corrupt the scene on 2 GB phones.
  Future<void> _atomicWrite(String abs, String content) async {
    final tmpPath = '$abs.${DateTime.now().microsecondsSinceEpoch}.nexus_tmp';
    try {
      final existing = File(tmpPath);
      if (await existing.exists()) await existing.delete();
      final tmp = File(tmpPath);
      await tmp.writeAsString(content, flush: true);
      await tmp.rename(abs);
    } on FileSystemException catch (e) {
      try {
        final tmp = File(tmpPath);
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      throw WorkspaceException('Scene save failed: ${e.message}');
    }
  }

  /// Runtime play checkpoint (not part of authored scene JSON).
  static const String playCheckpointRel = 'scenes/_play_checkpoint.json';

  /// Load last persisted checkpoint for [sceneFile], or null.
  Future<PlayCheckpoint?> loadPlayCheckpoint(String sceneFile) async {
    final scene = _validatedName(sceneFile);
    try {
      final abs = paths.resolve(playCheckpointRel);
      final file = File(abs);
      if (!await file.exists()) return null;
      final len = await file.length();
      if (len <= 0 || len > 4096) return null;
      final map = jsonDecode(await file.readAsString());
      if (map is! Map) return null;
      final data = Map<String, dynamic>.from(map);
      final savedScene = data['scene'] as String?;
      if (savedScene != scene) return null;
      final x = (data['x'] as num?)?.toDouble();
      final y = (data['y'] as num?)?.toDouble();
      final z = (data['z'] as num?)?.toDouble();
      if (x == null || y == null || z == null) return null;
      if (!x.isFinite || !y.isFinite || !z.isFinite) return null;
      return PlayCheckpoint(sceneFile: scene, x: x, y: y, z: z);
    } catch (_) {
      return null;
    }
  }

  /// Atomic write of play checkpoint (2 GB-safe, tiny JSON).
  Future<void> savePlayCheckpoint(PlayCheckpoint ckpt) async {
    final scene = _validatedName(ckpt.sceneFile);
    final abs = paths.resolve(playCheckpointRel);
    final payload = jsonEncode({
      'scene': scene,
      'x': ckpt.x,
      'y': ckpt.y,
      'z': ckpt.z,
    });
    await File(abs).parent.create(recursive: true);
    await _atomicWrite(abs, payload);
  }

  Future<void> clearPlayCheckpoint() async {
    try {
      final abs = paths.resolve(playCheckpointRel);
      final file = File(abs);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// Creates a new empty scene. Returns the file name (e.g. "level1.json").
  Future<String> create(String rawName) async {
    var base = rawName.trim();
    if (base.endsWith('.json')) {
      base = base.substring(0, base.length - 5);
    }
    final clean = WorkspacePaths.validateName(base);
    final fileName = '$clean.json';
    final rel = '$rootRel/$fileName';
    final abs = paths.resolve(rel);
    if (WorkspacePaths.typeOf(abs) != FileSystemEntityType.notFound) {
      throw const WorkspaceException('A scene with that name already exists');
    }
    // Seed with the visible starter scene — a new scene must not be a void.
    final doc = SceneDoc.starter(clean);
    final file = File(abs);
    await file.parent.create(recursive: true);
    await _atomicWrite(abs, doc.encodePretty());
    return fileName;
  }

  String _validatedName(String fileName) {
    final name = fileName.trim();
    if (!name.endsWith('.json')) {
      throw const WorkspaceException('Scene file must end with .json');
    }
    final base = name.substring(0, name.length - 5);
    WorkspacePaths.validateName(base);
    return name;
  }
}
