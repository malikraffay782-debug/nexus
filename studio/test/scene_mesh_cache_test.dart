import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mesh_cache.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';

void main() {
  group('SceneMeshCache.parseMeshJson', () {
    test('parses valid edges', () {
      const json = '''
      {
        "version": 1,
        "edges": [
          {"a": [-0.5, -0.5], "b": [0.5, -0.5]},
          {"a": [0.5, -0.5], "b": [0.5, 0.5]}
        ]
      }
      ''';
      final edges = SceneMeshCache.parseMeshJson(json);
      expect(edges, isNotNull);
      expect(edges!.length, 2);
      expect(edges[0].a.dx, closeTo(-0.5, 1e-9));
      expect(edges[1].b.dy, closeTo(0.5, 1e-9));
    });

    test('rejects empty edges', () {
      expect(SceneMeshCache.parseMeshJson('{"edges":[]}'), isNull);
    });

    test('rejects out-of-range coords', () {
      const json = '''
      {"edges":[{"a":[9,0],"b":[0,0]}]}
      ''';
      expect(SceneMeshCache.parseMeshJson(json), isNull);
    });

    test('rejects too many edges', () {
      final parts = <String>[];
      for (var i = 0; i < SceneMeshCache.maxEdges + 1; i++) {
        parts.add('{"a":[0,0],"b":[0.1,0.1]}');
      }
      final json = '{"edges":[${parts.join(",")}]}';
      expect(SceneMeshCache.parseMeshJson(json), isNull);
    });

    test('rejects garbage', () {
      expect(SceneMeshCache.parseMeshJson('not json'), isNull);
      expect(SceneMeshCache.parseMeshJson('[]'), isNull);
    });
  });

  group('SceneMeshCache.customId', () {
    test('accepts tokens, rejects built-ins and junk', () {
      expect(SceneMeshCache.customId('wedge'), 'wedge');
      expect(SceneMeshCache.customId('crate'), '');
      expect(SceneMeshCache.customId('../x'), '');
      expect(SceneMeshCache.customId(''), '');
      expect(SceneMeshCache.customId('1bad'), '');
    });
  });

  test('SceneMeshes.normalize keeps custom tokens', () {
    expect(SceneMeshes.normalize('wedge'), 'wedge');
    expect(SceneMeshes.normalize('crate'), SceneMeshes.crate);
    expect(SceneMeshes.normalize('Bad Id!'), SceneMeshes.none);
  });
}

  group('SceneMeshCache.parseMeshAsset solid', () {
    test('parses vertices + indices solid', () {
      const json = '''
      {
        "version": 1,
        "vertices": [-0.5,-0.5,0, 0.5,-0.5,0, 0.5,0.5,0, -0.5,0.5,0],
        "indices": [0,1,2, 0,2,3]
      }
      ''';
      final asset = SceneMeshCache.parseMeshAsset(json);
      expect(asset, isNotNull);
      expect(asset!.hasSolid, isTrue);
      expect(asset.edges, isEmpty);
      expect(asset.vertices!.length, 12);
      expect(asset.indices, [0, 1, 2, 0, 2, 3]);
    });

    test('parses edges + solid together', () {
      const json = '''
      {
        "edges": [{"a":[-0.5,-0.5],"b":[0.5,-0.5]}],
        "vertices": [0,0,0, 1,0,0, 0,1,0],
        "indices": [0,1,2]
      }
      ''';
      final asset = SceneMeshCache.parseMeshAsset(json);
      expect(asset, isNotNull);
      expect(asset!.edges.length, 1);
      expect(asset.hasSolid, isTrue);
    });

    test('rejects partial solid and bad index', () {
      expect(
        SceneMeshCache.parseMeshAsset('{"vertices":[0,0,0]}'),
        isNull,
      );
      expect(
        SceneMeshCache.parseMeshAsset(
          '{"vertices":[0,0,0,1,0,0,0,1,0],"indices":[0,1,9]}',
        ),
        isNull,
      );
    });

    test('rejects too many vertices', () {
      final verts = List.filled((SceneMeshCache.maxVertices + 1) * 3, 0.1);
      final json =
          '{"vertices":[${verts.join(",")}],"indices":[0,1,2]}';
      expect(SceneMeshCache.parseMeshAsset(json), isNull);
    });
  });
