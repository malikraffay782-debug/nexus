import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'scene_mesh_wire.dart';
import 'scene_model.dart';

/// Loads custom mesh wire JSON from `assets/meshes/{id}.json`.
///
/// Built-in [SceneMeshes] ids never go through disk — only custom tokens.
/// Hard caps for 2 GB phones: file size, edge count, entry count.
class SceneMeshCache extends ChangeNotifier {
  SceneMeshCache(this.projectRoot);

  final String projectRoot;

  static const int maxBytes = 16 * 1024; // 16 KB JSON
  static const int maxEdges = 64;
  static const int maxEntries = 12;
  static const double maxCoord = 2.0;

  final Map<String, List<MeshEdge>> _edges = {};
  final Set<String> _loading = {};
  final Set<String> _failed = {};
  int _epoch = 0;
  bool _disposed = false;

  /// Bumps when a mesh finishes loading — painters can compare.
  int get epoch => _epoch;

  /// Safe custom mesh id (not a built-in). Empty if invalid / built-in.
  static String customId(String? raw) {
    final t = (raw ?? '').trim().toLowerCase();
    if (t.isEmpty) return '';
    if (SceneMeshes.builtin.contains(t)) return '';
    if (!RegExp(r'^[a-z][a-z0-9_]{0,31}$').hasMatch(t)) return '';
    return t;
  }

  List<MeshEdge>? edges(String? raw) {
    final id = customId(raw);
    if (id.isEmpty) return null;
    return _edges[id];
  }

  bool failed(String? raw) {
    final id = customId(raw);
    return id.isNotEmpty && _failed.contains(id);
  }

  /// Kick off load if needed. Safe to call from scene prefer pass.
  void prefer(String? raw) {
    if (_disposed) return;
    final id = customId(raw);
    if (id.isEmpty) return;
    if (_edges.containsKey(id) ||
        _failed.contains(id) ||
        _loading.contains(id)) {
      return;
    }
    _loading.add(id);
    _load(id);
  }

  Future<void> _load(String id) async {
    try {
      final file = File('$projectRoot/assets/meshes/$id.json');
      if (!await file.exists()) {
        _failed.add(id);
        return;
      }
      final len = await file.length();
      if (len <= 0 || len > maxBytes) {
        _failed.add(id);
        return;
      }
      final text = await file.readAsString();
      final parsed = parseMeshJson(text);
      if (parsed == null || parsed.isEmpty) {
        _failed.add(id);
        return;
      }
      while (_edges.length >= maxEntries) {
        _edges.remove(_edges.keys.first);
      }
      if (_disposed) return;
      _edges[id] = parsed;
      _epoch++;
      notifyListeners();
    } catch (_) {
      _failed.add(id);
    } finally {
      _loading.remove(id);
    }
  }

  /// Parse mesh JSON → edges. Null on invalid. Pure (testable).
  static List<MeshEdge>? parseMeshJson(String text) {
    try {
      final data = jsonDecode(text);
      if (data is! Map) return null;
      final rawEdges = data['edges'];
      if (rawEdges is! List || rawEdges.isEmpty) return null;
      if (rawEdges.length > maxEdges) return null;
      final out = <MeshEdge>[];
      for (final item in rawEdges) {
        if (item is! Map) return null;
        final a = _point(item['a']);
        final b = _point(item['b']);
        if (a == null || b == null) return null;
        out.add(MeshEdge(a, b));
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  static Offset? _point(Object? raw) {
    if (raw is! List || raw.length < 2) return null;
    final x = (raw[0] as num?)?.toDouble();
    final y = (raw[1] as num?)?.toDouble();
    if (x == null || y == null || !x.isFinite || !y.isFinite) return null;
    if (x.abs() > maxCoord || y.abs() > maxCoord) return null;
    return Offset(x, y);
  }

  void disposeCache() {
    _edges.clear();
    _loading.clear();
    _failed.clear();
    _epoch++;
  }

  @override
  void dispose() {
    _disposed = true;
    disposeCache();
    super.dispose();
  }
}
