import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_budget.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_frame.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mesh_cache.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

SceneDoc _doc({
  String name = 't',
  int width = 720,
  int height = 1280,
  required List<SceneNode> nodes,
}) =>
    SceneDoc(name: name, width: width, height: height, nodes: nodes);

SceneNode _node({
  String id = 'a',
  double x = 0,
  double y = 0,
  double z = 0,
  double w = 64,
  double h = 64,
  double zDepth = 40,
  String mesh = '',
  int color = 0xFF204060,
}) =>
    SceneNode(
      id: id,
      type: SceneNodeTypes.sprite,
      name: 'N$id',
      x: x,
      y: y,
      z: z,
      w: w,
      h: h,
      zDepth: zDepth,
      mesh: mesh,
      color: color,
    );

void main() {
  group('SceneBudget low-poly caps', () {
    test('hard caps match constants', () {
      expect(
        SceneBudget.hardNodeCap,
        SceneGlFramePacker.maxNodes,
        reason:
            'SceneBudget.hardNodeCap must mirror SceneGlFramePacker.maxNodes',
      );
      expect(
        SceneBudget.maxVertsPerMesh,
        512,
        reason: 'wire generator maximum for mesh vertices',
      );
      expect(
        SceneBudget.maxIndicesPerMesh,
        1536,
        reason: 'wire generator maximum for mesh indices',
      );
      expect(SceneBudget.maxVertsPerFrame, 32768);
      expect(SceneBudget.maxIndicesPerFrame, 49152);
      expect(SceneBudget.maxMeshes, 16);
      expect(SceneBudget.softNodeWarn, 96);
      expect(SceneBudget.softNodeWarn, lessThan(SceneBudget.hardNodeCap));
    });

    test('atOrOverHardCap rejects at 128 non-camera nodes', () {
      final nodes = <SceneNode>[
        const SceneNode(
          id: 'cam',
          type: SceneNodeTypes.camera,
          name: 'Cam',
          x: 0,
          y: 0,
        ),
        for (var i = 0; i < 128; i++) _node(id: 'n$i'),
      ];
      final doc = _doc(name: 't', nodes: nodes);
      expect(SceneBudget.atOrOverHardCap(doc), isTrue);
      expect(SceneBudget.warningMessage(doc), isNotNull);
    });

    test('atOrOverHardCap passes below 128', () {
      final nodes = <SceneNode>[
        for (var i = 0; i < 120; i++) _node(id: 'n$i'),
      ];
      final doc = _doc(name: 't', nodes: nodes);
      expect(SceneBudget.atOrOverHardCap(doc), isFalse);
    });

    test('overSoftWarn triggers at 96', () {
      final nodes = <SceneNode>[
        for (var i = 0; i < 96; i++) _node(id: 'n$i'),
      ];
      final doc = _doc(name: 't', nodes: nodes);
      expect(SceneBudget.overSoftWarn(doc), isTrue);
      expect(SceneBudget.warningMessage(doc), isNotNull);
    });

    test('warningMessage is null below soft threshold', () {
      final nodes = <SceneNode>[
        for (var i = 0; i < 80; i++) _node(id: 'n$i'),
      ];
      final doc = _doc(name: 't', nodes: nodes);
      expect(SceneBudget.warningMessage(doc), isNull);
    });
  });

  group('SceneMeshCache low-poly defaults', () {
    test('maxVertices is 512 (xyz triples)', () {
      expect(SceneMeshCache.maxVertices, 512);
    });

    test('maxIndices is 1536', () {
      expect(SceneMeshCache.maxIndices, 1536);
    });

    test('parseMeshAsset rejects oversized vertices', () {
      // 513 xyz triples exceeds maxVertices 512.
      final vertices = List<double>.generate(513 * 3, (i) => 0.0);
      final indices = List<int>.generate(3, (i) => i);
      final json = {'vertices': vertices, 'indices': indices};
      final text = const JsonEncoder().convert(json);
      final parsed = SceneMeshCache.parseMeshAsset(text);
      expect(parsed, isNull, reason: 'vertex count 513 exceeds max 512');
    });

    test('parseMeshAsset rejects oversized indices', () {
      final vertices = List<double>.generate(3, (i) => 0.0);
      final indices = List<int>.generate(1539, (i) => 0);
      final json = {'vertices': vertices, 'indices': indices};
      final text = const JsonEncoder().convert(json);
      final parsed = SceneMeshCache.parseMeshAsset(text);
      expect(parsed, isNull, reason: 'index count 1539 exceeds max 1536');
    });

    test('parseMeshAsset rejects bad triangle index count', () {
      final vertices = List<double>.generate(3, (i) => 0.0);
      final indices = List<int>.generate(4, (i) => 0);
      final json = {'vertices': vertices, 'indices': indices};
      final text = const JsonEncoder().convert(json);
      final parsed = SceneMeshCache.parseMeshAsset(text);
      expect(parsed, isNull, reason: '4 indices not divisible by 3');
    });

    test('parseMeshAsset rejects fractional indices', () {
      final vertices = List<double>.generate(3, (i) => 0.0);
      final json = {
        'vertices': vertices,
        'indices': [0, 1.5, 2],
      };
      final parsed = SceneMeshCache.parseMeshAsset(
        const JsonEncoder().convert(json),
      );
      expect(parsed, isNull,
          reason: 'fractional indices must not be truncated');
    });

    test('parseMeshAsset rejects coord values beyond maxCoord', () {
      // Vertex coords must be within [-maxCoord, maxCoord] = [-2.0, 2.0]
      final vertices = [3.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
      final indices = List<int>.generate(3, (i) => i);
      final json = {'vertices': vertices, 'indices': indices};
      final text = const JsonEncoder().convert(json);
      final parsed = SceneMeshCache.parseMeshAsset(text);
      expect(parsed, isNull, reason: 'coord 3.0 exceeds maxCoord 2.0');
    });

    test('parseMeshAsset accepts at cap (1536 indices = 512 triangles)', () {
      final vertices = List<double>.generate(512 * 3, (i) => 0.0);
      final indices = List<int>.generate(1536, (i) => i % 512);
      final json = {'vertices': vertices, 'indices': indices};
      final text = const JsonEncoder().convert(json);
      final parsed = SceneMeshCache.parseMeshAsset(text);
      expect(
        parsed,
        isNotNull,
        reason: '512 verts + 1536 indices within caps and valid triangles',
      );
      expect(parsed!.vertices!.length, 512 * 3);
      expect(parsed.indices!.length, 1536);
    });

    test('parseMeshAsset accepts small valid mesh', () {
      // Triangle with coords within [-maxCoord, maxCoord]
      final vertices = [-1.0, -1.0, 0.0, 1.0, -1.0, 0.0, 0.0, 1.0, 0.0];
      final indices = [0, 1, 2];
      final json = {'vertices': vertices, 'indices': indices};
      final text = const JsonEncoder().convert(json);
      final parsed = SceneMeshCache.parseMeshAsset(text);
      expect(parsed, isNotNull);
      expect(parsed!.vertices!.length, 9);
      expect(parsed.indices!.length, 3);
    });
  });

  group('SceneGlFramePacker frame cap enforcement', () {
    test('caps node list at maxNodes (128)', () {
      final nodes = <SceneNode>[
        for (var i = 0; i < 200; i++) _node(id: 'n$i'),
      ];
      final doc = _doc(name: 't', nodes: nodes);
      final packer = SceneGlFramePacker();
      final cam = SceneGlFramePacker.fitStageCam(doc);
      final play = ScenePlayState.fromDoc(doc);
      final frame = packer.pack(cam: cam, doc: doc, play: play);
      expect(frame.nodeCount, SceneGlFramePacker.maxNodes);
    });

    test('skips camera nodes when counting', () {
      final nodes = <SceneNode>[
        const SceneNode(
          id: 'cam',
          type: SceneNodeTypes.camera,
          name: 'Cam',
          x: 0,
          y: 0,
        ),
        for (var i = 0; i < 128; i++) _node(id: 'n$i'),
      ];
      final doc = _doc(name: 't', nodes: nodes);
      final packer = SceneGlFramePacker();
      final cam = SceneGlFramePacker.fitStageCam(doc);
      final play = ScenePlayState.fromDoc(doc);
      final frame = packer.pack(cam: cam, doc: doc, play: play);
      expect(frame.nodeCount, 128);
    });

    test('mesh table deduplicates same mesh across nodes', () {
      final nodes = <SceneNode>[
        _node(id: 'a', mesh: 'sword'),
        _node(id: 'b', mesh: 'sword'),
        _node(id: 'c', mesh: 'sword'),
        _node(id: 'd', mesh: 'crate'),
      ];
      final doc = _doc(name: 't', nodes: nodes);
      final packer = SceneGlFramePacker();
      final cam = SceneGlFramePacker.fitStageCam(doc);
      final play = ScenePlayState.fromDoc(doc);
      final frame = packer.pack(cam: cam, doc: doc, play: play);
      expect(frame.nodeCount, 4);
      expect(frame.meshes.length, 2);
      expect(frame.meshes, ['sword', 'crate']);
    });
  });
}
