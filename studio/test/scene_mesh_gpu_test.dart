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
    expect(mesh!.vertices.length ~/ 3,
        lessThanOrEqualTo(SceneMeshGpu.maxVertices));
    expect(mesh.indices.length, lessThanOrEqualTo(SceneMeshGpu.maxIndices));
  });

  test('64 valid edges stay within the shared native mesh limits', () {
    final edges = List.generate(
      SceneMeshGpu.maxEdges,
      (i) => MeshEdge(Offset(i * 0.001, 0), Offset(i * 0.001 + 0.1, 0.1)),
    );
    final mesh = SceneMeshGpu.fromEdges(edges);
    expect(mesh, isNotNull);
    expect(mesh!.vertices.length ~/ 3, SceneMeshGpu.maxVertices);
    expect(mesh.indices.length, SceneMeshGpu.maxIndices);
    expect(mesh.vertices.length ~/ 3, 512);
    expect(mesh.indices.length, 1536);
  });

  group('validateMesh — the shared 512/1536 upload contract', () {
    test('the largest legal mesh is accepted', () {
      final verts = List.filled(SceneMeshGpu.maxVertices * 3, 0.1);
      final idx = List.filled(SceneMeshGpu.maxIndices, 0);
      expect(SceneMeshGpu.validateMesh(verts, idx), isNull);
      expect(SceneMeshGpu.maxVertices, 512);
      expect(SceneMeshGpu.maxIndices, 1536);
    });

    test('one vertex over 512 is explicitly rejected (no silent fallback)', () {
      final verts = List.filled((SceneMeshGpu.maxVertices + 1) * 3, 0.1);
      final err = SceneMeshGpu.validateMesh(verts, [0, 1, 2]);
      expect(err, isNotNull);
      expect(err, contains('512'));
      expect(err, contains('vertices'));
    });

    test('one index over 1536 is explicitly rejected', () {
      final verts = List.filled(9, 0.1);
      final idx = List.filled(SceneMeshGpu.maxIndices + 3, 0);
      final err = SceneMeshGpu.validateMesh(verts, idx);
      expect(err, isNotNull);
      expect(err, contains('1536'));
      expect(err, contains('indices'));
    });

    test('NaN / Infinity vertices are rejected before the native channel', () {
      final nanVerts = [double.nan, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0];
      expect(
        SceneMeshGpu.validateMesh(nanVerts, [0, 1, 2]),
        contains('finite'),
      );
      final infVerts = [
        double.infinity,
        0.0,
        0.0,
        0.0,
        1.0,
        0.0,
        0.0,
        0.0,
        1.0,
      ];
      expect(
        SceneMeshGpu.validateMesh(infVerts, [0, 1, 2]),
        contains('finite'),
      );
    });

    test('out-of-range and fractional-shape indices are rejected', () {
      final verts = List.filled(9, 0.1);
      expect(
        SceneMeshGpu.validateMesh(verts, [0, 1, 3]),
        contains('outside'),
      );
      expect(
        SceneMeshGpu.validateMesh(verts, [0, 1]),
        contains('triangles'),
      );
      expect(SceneMeshGpu.validateMesh(const [], const [0, 1, 2]), isNotNull);
      expect(SceneMeshGpu.validateMesh(verts, const []), isNotNull);
    });
  });
}
