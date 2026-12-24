import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/languages/language_registry.dart';
import '../domain/project.dart';
import '../domain/project_settings.dart';
import '../../workspace/scene/scene_model.dart';
import '../../../services/embedded_runtime.dart';

class ProjectRepository {
  ProjectRepository({Future<Directory> Function()? rootOverride})
      : _rootOverride = rootOverride;

  /// Test seam: bypass the native/platform projects root.
  final Future<Directory> Function()? _rootOverride;

  static const _manifest = 'project.json';

  Future<Directory> _root() async {
    final override = _rootOverride;
    if (override != null) return override();
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        // Prefer native path so Flutter and proot always share one projects root.
        final nativeRoot = await EmbeddedRuntime.getProjectsRoot();
        final dir = nativeRoot != null && nativeRoot.isNotEmpty
            ? Directory(nativeRoot)
            : Directory(
                p.join((await getApplicationDocumentsDirectory()).path,
                    'projects'),
              );
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        return dir;
      } on FileSystemException catch (e) {
        lastError = e;
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          continue;
        }
      } catch (e) {
        lastError = e;
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          continue;
        }
      }
    }
    throw StateError('Projects folder unavailable: $lastError');
  }

  Future<String> rootPath() async => (await _root()).path;

  bool _isSafeId(String id) {
    if (id.isEmpty || id.length > 64) return false;
    return Project.idPattern.hasMatch(id);
  }

  Future<bool> _isSymlink(FileSystemEntity entity) async {
    try {
      return await FileSystemEntity.isLink(entity.path);
    } catch (_) {
      return false;
    }
  }

  Future<Directory?> _dirFor(String id) async {
    if (!_isSafeId(id)) return null;
    final root = await _root();
    final dir = Directory(p.join(root.path, id));
    if (await _isSymlink(dir)) return null;
    try {
      final rootReal = await root.resolveSymbolicLinks();
      if (await dir.exists()) {
        final dirReal = await dir.resolveSymbolicLinks();
        if (!p.equals(dirReal, rootReal) && !p.isWithin(rootReal, dirReal)) {
          return null;
        }
      }
    } catch (e) {
      // Path resolution failed — treat as unavailable id.
      assert(() {
        // ignore: avoid_print
        print('ProjectRepository._dirFor skip: $e');
        return true;
      }());
      return null;
    }
    return dir;
  }

  Future<Project?> _readFrom(Directory dir) async {
    final file = File(p.join(dir.path, _manifest));
    if (!await file.exists()) return null;
    try {
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final project = Project.fromJson(json, path: dir.path);
      final dirId = p.basename(dir.path);
      if (project.id != dirId) {
        assert(() {
          // ignore: avoid_print
          print(
            'Nexus: skip project with id mismatch at ${dir.path}: '
            'manifest=${project.id} dir=$dirId',
          );
          return true;
        }());
        return null;
      }
      return project;
    } catch (e) {
      assert(() {
        // ignore: avoid_print
        print('Nexus: skip corrupt project at ${dir.path}: $e');
        return true;
      }());
      return null;
    }
  }

  Future<List<Project>> list() async {
    // Let storage failure bubble so UI can show AsyncError (not fake empty list)
    final root = await _root();
    await _sweepStaleStaging(root);
    final projects = <Project>[];
    try {
      await for (final entity in root.list(followLinks: false)) {
        try {
          if (entity is! Directory) continue;
          if (await _isSymlink(entity)) continue;
          final project = await _readFrom(entity);
          if (project != null) projects.add(project);
        } catch (e) {
          assert(() {
            // ignore: avoid_print
            print('ProjectRepository.list skip: $e');
            return true;
          }());
        }
      }
    } on FileSystemException catch (e) {
      throw StateError('Could not read projects: ${e.message}');
    }
    projects.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return projects;
  }

  Future<Project?> getById(String id) async {
    final dir = await _dirFor(id);
    if (dir == null || !await dir.exists()) return null;
    if (await _isSymlink(dir)) return null;
    return _readFrom(dir);
  }

  /// Remove leftover `.$id.staging` dirs older than 1 hour (create failure orphans).
  Future<void> _sweepStaleStaging(Directory root) async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(hours: 1));
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final name = p.basename(entity.path);
        if (!name.startsWith('.') || !name.endsWith('.staging')) continue;
        try {
          final stat = await entity.stat();
          if (stat.modified.isBefore(cutoff)) {
            await entity.delete(recursive: true);
          }
        } catch (_) {}
      }
    } catch (_) {}
  }

  String _newId() {
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final rnd = Random.secure().nextInt(1 << 32).toRadixString(36);
    return '${ts}_$rnd';
  }

  Future<Project> create({
    required String name,
    required ProjectType type,
    String language = 'python',
  }) async {
    final nameErr = Project.validateName(name);
    if (nameErr != null) throw ArgumentError(nameErr);
    final spec = LanguageRegistry.byId(language);
    if (spec == null) throw ArgumentError('Unknown language: $language');

    final root = await _root();
    Directory? dir;
    var id = _newId();

    for (var attempt = 0; attempt < 5; attempt++) {
      id = attempt == 0 ? id : _newId();
      dir = Directory(p.join(root.path, id));
      if (!await dir.exists()) break;
      dir = null;
    }
    if (dir == null) {
      throw StateError('Could not allocate unique project id');
    }
    final projectDir = dir;

    // Build fully under a hidden temp name, then rename into final id
    final staging = Directory(p.join(root.path, '.$id.staging'));
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
    await staging.create(recursive: true);

    try {
      for (final sub in [
        'src',
        'assets',
        'notes',
        type == ProjectType.game ? 'scenes' : 'screens',
      ]) {
        await Directory(p.join(staging.path, sub)).create();
      }
      // The stage's default scene travels with every game project
      // regardless of language (scene data, not code).
      if (type == ProjectType.game) {
        await File(p.join(staging.path, 'scenes', 'main.json')).writeAsString(
          // Same starter as "new scene": ground + crates + camera, grid on.
          SceneDoc.starter('main').encodePretty(),
          flush: true,
        );
      }
      // Code scaffold follows the chosen language — python games keep the
      // embedded runner, every other language gets its own default entry.
      switch (spec.id) {
        case 'python':
          if (type == ProjectType.game) {
            await File(p.join(staging.path, 'src', 'scene_draw.py'))
                .writeAsString(
              await rootBundle.loadString('assets/runtime/scene_draw.py'),
            );
            await File(p.join(staging.path, 'src', 'main.py')).writeAsString(
              _kGameMainPy,
            );
          } else {
            await File(p.join(staging.path, 'src', 'main.py')).writeAsString(
              "# Nexus project\n"
              "print('hello from nexus')\n",
            );
          }
        case 'nex':
          await File(p.join(staging.path, 'src', 'main.nex')).writeAsString(
            _kNexStarter,
            flush: true,
          );
        default:
          await File(p.join(staging.path, 'src', 'main.cpp')).writeAsString(
            _kCppStarter,
            flush: true,
          );
      }

      final project = Project(
        id: id,
        name: name.trim(),
        type: type,
        createdAt: DateTime.now(),
        path: projectDir.path, // final path after rename
        settings: ProjectSettings(
          enabledLanguages: [spec.id],
          activeLanguage: spec.id,
          entryPoints: {spec.id: spec.defaultEntry},
        ),
      );

      final manifest = File(p.join(staging.path, _manifest));
      await manifest.writeAsString(
        const JsonEncoder.withIndent('  ').convert(project.toJson()),
        flush: true,
      );

      // Refuse clobber if another process created final path
      if (await projectDir.exists()) {
        throw StateError('Project id collision at publish time');
      }
      await staging.rename(projectDir.path);
      return project.copyWithPath(projectDir.path);
    } catch (e) {
      // Only clean our staging dir. Never delete [dir] — on a publish race
      // it may belong to another concurrent create for the same id.
      try {
        if (await staging.exists()) await staging.delete(recursive: true);
      } catch (_) {
        // Preserve the original creation error.
      }
      rethrow;
    }
  }

  Future<void> delete(String id) async {
    final dir = await _dirFor(id);
    if (dir == null) return;
    // Re-check immediately before destructive action
    if (await _isSymlink(dir)) {
      throw StateError('Refusing to delete symlinked project path');
    }
    if (!await dir.exists()) return;
    final root = await _root();
    final rootReal = await root.resolveSymbolicLinks();
    final dirReal = await dir.resolveSymbolicLinks();
    if (!p.isWithin(rootReal, dirReal) && !p.equals(rootReal, dirReal)) {
      throw StateError('Refusing to delete path outside projects root');
    }
    await Directory(dirReal).delete(recursive: true);
  }

  Future<bool> exists(String id) async {
    final dir = await _dirFor(id);
    if (dir == null || !await dir.exists()) return false;
    return File(p.join(dir.path, _manifest)).exists();
  }

  /// Persists updated [ProjectSettings] atomically into project.json.
  Future<Project> updateProjectSettings(
    Project current,
    ProjectSettings settings,
  ) async {
    final updated = current.copyWithSettings(settings);
    final manifest = File('${updated.path}/project.json');
    final tmp = File('${updated.path}/project.json.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(updated.toJson()),
      flush: true,
    );
    await tmp.rename(manifest.path);
    return updated;
  }

  /// Loads [projectId] and persists updated [ProjectSettings].
  Future<Project> updateSettings(
    String projectId,
    ProjectSettings settings,
  ) async {
    final current = await getById(projectId);
    if (current == null) {
      throw StateError('Project not found: $projectId');
    }
    return updateProjectSettings(current, settings);
  }
}

/// Starter `.nex` scene — valid against the nex-lang grammar
/// (screen/camera/sun/sky heads + primitives), sized small on purpose:
/// the language targets the lowest-end devices.
const String _kNexStarter = '''
screen width 640 height 360
camera pos(0, 3.2, 6.4) look(0, 0.6, 0) fov 45
sun dir(-0.5, 0.75, 0.45) color(1.0, 0.88, 0.7) power 3.0
sky top(0.08, 0.17, 0.45) horizon(0.75, 0.5, 0.38)
plane at(0, 0, 0) size 12 detail 4 color(0.2, 0.2, 0.18) metal 0 rough 0.6
sphere at(0, 0.75, 0) size 0.75 detail 16 color(0.85, 0.3, 0.25) metal 0 rough 0.4 spin 0.5
''';

/// Starter C++17 entry for non-python, non-nex projects.
const String _kCppStarter = '''// Nexus project (C++17)
#include <cstdio>
int main() {
  std::puts("hello from nexus");
  return 0;
}
''';

/// Default game entry: load scenes/main.json and text-draw nodes.
const String _kGameMainPy = r'''
import math
import sys
from pathlib import Path

# Ensure src/ is importable when run as /home/project/src/main.py
sys.path.insert(0, str(Path(__file__).resolve().parent))

from scene_draw import load_scene, draw_scene, export_mesh_stub


def _sample_loop_offset(t: float, name: str) -> tuple[float, float]:
    """Non-destructive sample motion for a node named Player (editor parity)."""
    if str(name).strip().lower() != "player":
        return 0.0, 0.0
    return math.sin(t * 1.7) * 48.0, math.cos(t * 1.1) * 28.0


def main():
    scene = load_scene("scenes/main.json")
    # Sample playable loop: a few ticks, then one drawn frame.
    # Rename a sprite to "Player" in the scene to see motion in the log.
    nodes = scene.get("nodes") if isinstance(scene.get("nodes"), list) else []
    steps = 5
    dt = 1.0 / 30.0
    for i in range(steps):
        t = i * dt
        for n in nodes:
            if not isinstance(n, dict):
                continue
            dx, dy = _sample_loop_offset(t, str(n.get("name") or ""))
            if dx == 0.0 and dy == 0.0:
                continue
            x = float(n.get("x") or 0) + dx
            y = float(n.get("y") or 0) + dy
            print(f"tick {i}: Player @ ({x:.1f}, {y:.1f})")
    draw_scene(scene)
    export_mesh_stub(scene)

if __name__ == "__main__":
    main()
''';

/// Minimal scene JSON reader + ASCII stage for embedded runtime.
