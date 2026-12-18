import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'scene_mesh_gpu.dart';
import 'scene_mesh_wire.dart';
import 'scene_model.dart';

/// One custom mesh from `assets/meshes/{id}.json`.
///
/// Wire [edges] drive the CPU editor; optional [vertices]/[indices] are the
/// true solid for GLES. At least one of edges or solid must be present.
class SceneMeshAsset {
  const SceneMeshAsset({
    required this.edges,
    this.vertices,
    this.indices,
  });

  final List<MeshEdge> edges;

  /// Flat xyz triples in unit space, or null.
  final List<double>? vertices;

  /// Triangle indices into [vertices], or null.
  final List<int>? indices;

  bool get hasSolid =>
      vertices != null &&
      indices != null &&
      vertices!.isNotEmpty &&
      indices!.isNotEmpty;
}

/// Loads custom mesh JSON from `assets/meshes/{id}.json`.
///
/// Built-in [SceneMeshes] ids never go through disk — only custom tokens.
/// Hard caps for 2 GB phones: file size, edge/vert/index counts, entry count.
class SceneMeshCache extends ChangeNotifier {
  SceneMeshCache(this.projectRoot);

  final String projectRoot;

  static const int maxBytes = 16 * 1024; // 16 KB JSON
  static const int maxEdges = SceneMeshGpu.maxEdges;
  // Keep JSON solids and wire-generated meshes on the same native contract.
  static const int maxVertices = SceneMeshGpu.maxVertices;
  static const int maxIndices = SceneMeshGpu.maxIndices;
  static const int maxEntries = 12;
  static const double maxCoord = 2.0;

  final Map<String, SceneMeshAsset> _assets = {};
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
    return _assets[id]?.edges;
  }

  /// Optional solid for GLES. Null when the JSON only has wire edges.
  SceneMeshAsset? asset(String? raw) {
    final id = customId(raw);
    if (id.isEmpty) return null;
    return _assets[id];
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
    if (_assets.containsKey(id) ||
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
      final parsed = parseMeshAsset(text);
      if (parsed == null) {
        _failed.add(id);
        return;
      }
      while (_assets.length >= maxEntries) {
        _assets.remove(_assets.keys.first);
      }
      if (_disposed) return;
      _assets[id] = parsed;
      _epoch++;
      notifyListeners();
    } catch (_) {
      _failed.add(id);
    } finally {
      _loading.remove(id);
    }
  }

  /// Parse mesh JSON → edges only (legacy helper for tests / CPU path).
  static List<MeshEdge>? parseMeshJson(String text) {
    final asset = parseMeshAsset(text);
    if (asset == null || asset.edges.isEmpty) return null;
    return asset.edges;
  }

  /// Full parse: wire edges and/or solid vertices+indices.
  /// Null when invalid or neither section is usable.
  static SceneMeshAsset? parseMeshAsset(String text) {
    try {
      final data = jsonDecode(text);
      if (data is! Map) return null;

      final edges = <MeshEdge>[];
      final rawEdges = data['edges'];
      if (rawEdges is List) {
        if (rawEdges.length > maxEdges) return null;
        for (final item in rawEdges) {
          if (item is! Map) return null;
          final a = _point(item['a']);
          final b = _point(item['b']);
          if (a == null || b == null) return null;
          edges.add(MeshEdge(a, b));
        }
      }

      List<double>? vertices;
      List<int>? indices;
      final rawVerts = data['vertices'];
      final rawIdx = data['indices'];
      if (rawVerts is List && rawIdx is List) {
        if (rawVerts.isEmpty || rawIdx.isEmpty) return null;
        if (rawVerts.length % 3 != 0) return null;
        final vCount = rawVerts.length ~/ 3;
        if (vCount > maxVertices) return null;
        if (rawIdx.length > maxIndices) return null;
        if (rawIdx.length % 3 != 0) return null;

        vertices = <double>[];
        for (final n in rawVerts) {
          final d = (n as num?)?.toDouble();
          if (d == null || !d.isFinite || d.abs() > maxCoord) return null;
          vertices.add(d);
        }
        indices = <int>[];
        for (final n in rawIdx) {
          final value = (n as num?)?.toDouble();
          if (value == null ||
              !value.isFinite ||
              value < 0 ||
              value != value.truncateToDouble()) {
            return null;
          }
          final i = value.toInt();
          if (i >= vCount) return null;
          indices.add(i);
        }
      } else if (rawVerts != null || rawIdx != null) {
        // Partial solid is invalid.
        return null;
      }

      final hasEdges = edges.isNotEmpty;
      final hasSolid = vertices != null && indices != null;
      if (!hasEdges && !hasSolid) return null;

      return SceneMeshAsset(
        edges: edges,
        vertices: vertices,
        indices: indices,
      );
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
    _assets.clear();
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
