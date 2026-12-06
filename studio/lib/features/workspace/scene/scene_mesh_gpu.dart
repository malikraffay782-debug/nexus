import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'scene_mesh_wire.dart';

/// Build a low-poly solid from wire edges for the GLES path (2 GB safe).
///
/// Each edge becomes a thin double-sided quad in the unit XY plane (z = ±halfZ).
/// Caps: [maxEdges] edges → ≤ 4*maxEdges verts, ≤ 12*maxEdges indices (two
/// sides × 2 tris × 3).
class SceneMeshGpu {
  SceneMeshGpu._();

  static const int maxEdges = 64;
  static const double defaultHalfWidth = 0.035;
  static const double defaultHalfZ = 0.04;

  /// Returns null when [edges] is empty or over the hard cap.
  static ({List<double> vertices, List<int> indices})? fromEdges(
    List<MeshEdge> edges, {
    double halfWidth = defaultHalfWidth,
    double halfZ = defaultHalfZ,
  }) {
    if (edges.isEmpty || edges.length > maxEdges) return null;
    final hw = halfWidth.isFinite && halfWidth > 1e-6 ? halfWidth : defaultHalfWidth;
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
      indices.addAll([base + 4, base + 6, base + 5, base + 5, base + 6, base + 7]);
      // Sides (optional, helps silhouette)
      indices.addAll([base, base + 2, base + 4, base + 2, base + 6, base + 4]);
      indices.addAll([base + 1, base + 5, base + 3, base + 3, base + 5, base + 7]);
    }

    if (verts.isEmpty || indices.isEmpty) return null;
    return (vertices: verts, indices: indices);
  }
}
