import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mesh_gpu.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mesh_wire.dart';

void main() {
  test('fromEdges builds verts/indices for a single edge', () {
    final mesh = SceneMeshGpu.fromEdges(const [
      MeshEdge(Offset(-0.5, 0), Offset(0.5, 0)),
    ]);
    expect(mesh, isNotNull);
    expect(mesh!.vertices.length % 3, 0);
    expect(mesh.vertices.length ~/ 3, 8);
    expect(mesh.indices.length % 3, 0);
    expect(mesh.indices, isNotEmpty);
    for (final i in mesh.indices) {
      expect(i, lessThan(mesh.vertices.length ~/ 3));
      expect(i, greaterThanOrEqualTo(0));
    }
  });

  test('fromEdges rejects empty and over-cap edge lists', () {
    expect(SceneMeshGpu.fromEdges(const []), isNull);
    final many = List.generate(
      SceneMeshGpu.maxEdges + 1,
      (i) => MeshEdge(Offset(0, i * 0.01), Offset(0.1, i * 0.01)),
    );
    expect(SceneMeshGpu.fromEdges(many), isNull);
  });

  test('crate wire converts to a bounded GPU mesh', () {
    final edges = SceneMeshWire.edges('crate');
    final mesh = SceneMeshGpu.fromEdges(edges);
    expect(mesh, isNotNull);
    expect(mesh!.vertices.length ~/ 3, lessThanOrEqualTo(2048));
    expect(mesh.indices.length, lessThanOrEqualTo(4096));
  });
}
