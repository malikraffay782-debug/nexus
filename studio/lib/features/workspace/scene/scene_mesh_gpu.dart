import 'dart:math' as math;

import 'scene_mesh_wire.dart';

/// Build a low-poly solid from wire edges for the GLES path (2 GB safe).
///
/// Each edge becomes a thin double-sided box in the unit XY plane (z = ±halfZ).
/// The front/back and optional side faces use 24 indices per valid edge. These
/// are the native upload contract as well as the generator's hard cap.
class SceneMeshGpu {
  SceneMeshGpu._();

  static const int maxEdges = 64;
  static const int verticesPerEdge = 8;
  static const int indicesPerEdge = 24;
  static const int maxVertices = maxEdges * verticesPerEdge; // 512 xyz triples
  static const int maxIndices =
      maxEdges * indicesPerEdge; // 1536 triangle indices
  static const double defaultHalfWidth = 0.035;
  static const double defaultHalfZ = 0.04;

  /// Validates the same upload contract enforced by the native renderer.
  /// Returns a user-visible reason, or null when the mesh can be queued.
  static String? validateMesh(List<double> vertices, List<int> indices) {
    if (vertices.isEmpty || indices.isEmpty) return 'Mesh must not be empty';
    if (vertices.length % 3 != 0) return 'Vertices must be xyz triples';
    final vertexCount = vertices.length ~/ 3;
    if (vertexCount > maxVertices) {
      return 'Mesh has $vertexCount vertices; limit is $maxVertices';
    }
    if (indices.length % 3 != 0) {
      return 'Indices must describe complete triangles';
    }
    if (indices.length > maxIndices) {
      return 'Mesh has ${indices.length} indices; limit is $maxIndices';
    }
    if (vertices.any((value) => !value.isFinite)) {
      return 'Mesh vertices must be finite';
    }
    for (final index in indices) {
      if (index < 0 || index >= vertexCount) {
        return 'Mesh index $index is outside $vertexCount vertices';
      }
    }
    return null;
  }

  /// Returns null when [edges] is empty or over the hard cap.
  static ({List<double> vertices, List<int> indices})? fromEdges(
    List<MeshEdge> edges, {
    double halfWidth = defaultHalfWidth,
    double halfZ = defaultHalfZ,
  }) {
    if (edges.isEmpty || edges.length > maxEdges) return null;
    final hw =
        halfWidth.isFinite && halfWidth > 1e-6 ? halfWidth : defaultHalfWidth;
    final hz = halfZ.isFinite && halfZ > 1e-6 ? halfZ : defaultHalfZ;

    final verts = <double>[];
    final indices = <int>[];

    for (final e in edges) {
      final ax = e.a.dx, ay = e.a.dy;
      final bx = e.b.dx, by = e.b.dy;
      if (![ax, ay, bx, by].every((v) => v.isFinite)) continue;
      var dx = bx - ax, dy = by - ay;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 1e-8) continue;
      dx /= len;
      dy /= len;
      // Perpendicular in XY.
      final px = -dy * hw;
      final py = dx * hw;

      final base = verts.length ~/ 3;
      // 8 corners of a thin box along the edge (front/back z).
      void add(double x, double y, double z) {
        verts.addAll([x, y, z]);
      }

      add(ax + px, ay + py, hz);
      add(ax - px, ay - py, hz);
      add(bx + px, by + py, hz);
      add(bx - px, by - py, hz);
      add(ax + px, ay + py, -hz);
      add(ax - px, ay - py, -hz);
      add(bx + px, by + py, -hz);
      add(bx - px, by - py, -hz);

      // Front z+
      indices.addAll([base, base + 1, base + 2, base + 1, base + 3, base + 2]);
      // Back z-
      indices
          .addAll([base + 4, base + 6, base + 5, base + 5, base + 6, base + 7]);
      // Sides (optional, helps silhouette)
      indices.addAll([base, base + 2, base + 4, base + 2, base + 6, base + 4]);
      indices
          .addAll([base + 1, base + 5, base + 3, base + 3, base + 5, base + 7]);
    }

    if (verts.isEmpty || indices.isEmpty) return null;
    return (vertices: verts, indices: indices);
  }
}
