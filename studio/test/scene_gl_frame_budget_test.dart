import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_budget.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_frame.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mesh_cache.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

// ── helpers ─────────────────────────────────────────────────────────────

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

// ── SceneBudget caps ────────────────────────────────────────────────────

void main() {
  group('SceneBudget low-poly caps', () {
    test('hard caps match constants', () {
      // node cap
      expect(
        SceneBudget.hardNodeCap,
        SceneGlFramePacker.maxNodes,
        reason: 'SceneBudget.hardNodeCap must mirror SceneGlFramePacker.maxNodes',
      );

      // per-mesh low-poly default
      expect(
        SceneBudget.maxVertsPerMesh,
        256,
        reason: 'low-poly default for mesh vertices',
      );
      expect(
        SceneBudget.maxIndicesPerMesh,
        512,
        reason: 'low-poly default for mesh indices',
      );

      // frame-level caps
      expect(SceneBudget.maxVertsPerFrame, 32768);
      expect(SceneBudget.maxIndicesPerFrame, 49152);
      expect(SceneBudget.maxMeshes, 16);

      // soft warning < hard cap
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
        for (var i = 0; i < 128; i++)
          _node(id: 'n$i'),
      ];
      final doc = _doc(name: 't', nodes: nodes);
      expect(SceneBudget.atOrOverHardCap(doc), isTrue);
      expect(SceneBudget.warningMessage(doc), isNotNull);
    });

    test('atOrOverHardCap passes below 128', () {
      final nodes = <SceneNode>[for (var i = 0; i < 120; i++) _node(id: 'n$i')];
      final doc = _doc(name: 't', nodes: nodes);
      expect(SceneBudget.atOrOverHardCap(doc), isFalse);
    });

    test('overSoftWarn triggers at 96', () {
      final nodes = <SceneNode>[for (var i = 0; i < 96; i++) _node(id: 'n$i')];
      final doc = _doc(name: 't', nodes: nodes);
      expect(SceneBudget.overSoftWarn(doc), isTrue);
      expect(SceneBudget.warningMessage(doc), isNotNull);
    });

    test('warningMessage is null below soft threshold', () {
      final nodes = <SceneNode>[for (var i = 0; i < 80; i++) _node(id: 'n$i')];
      final doc = _doc(name: 't', nodes: nodes);
      expect(SceneBudget.warningMessage(doc), isNull);
    });
  });

  group('SceneMeshCache low-poly defaults', () {
    test('maxVertices is 256 (xyz triples)', () {
      expect(SceneMeshCache.maxVertices, 256);
    });

    test('maxIndices is 512', () {
      expect(SceneMeshCache.maxIndices, 512);
    });

    test('parseMeshAsset rejects oversized vertices', () {
      final vertices = List<double>.generate(257 * 3, (i) => 0.0);
      final indices = List<int>.generate(3, (i) => i);
      final json = {
        'vertices': vertices,
        'indices': indices,
      };
      final text = const JsonEncoder().convert(json);
      final parsed = SceneMeshCache.parseMeshAsset(text);
      expect(parsed, isNull);
    });

    test('parseMeshAsset rejects oversized indices', () {
      final vertices = List<double>.generate(3, (i) => 0.0);
      final indices = List<int>.generate(513, (i) => 0);
      final json = {
        'vertices': vertices,
        'indices': indices,
      };
      final text = const JsonEncoder().convert(json);
      final parsed = SceneMeshCache.parseMeshAsset(text);
      expect(parsed, isNull);
    });

    test('parseMeshAsset accepts at cap', () {
      final vertices = List<double>.generate(256 * 3, (i) => 0.0);
      final indices = List<int>.generate(512, (i) => i % 256);
      final json = {
        'vertices': vertices,
        'indices': indices,
      };
      final text = const JsonEncoder().convert(json);
      final parsed = SceneMeshCache.parseMeshAsset(text);
      expect(parsed, isNotNull);
      expect(parsed!.vertices!.length, 256 * 3);
      expect(parsed.indices!.length, 512);
    });
  });

  group('SceneGlFramePacker frame cap enforcement', () {
    test('caps node list at maxNodes (128)', () {
      final nodes = <SceneNode>[for (var i = 0; i < 200; i++) _node(id: 'n$i')];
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
      // 128 non-camera nodes → hits hard cap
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
      expect(frame.meshes.length, 2); // sword + crate
      // All sword nodes should reference index 0
      expect(frame.meshes, ['sword', 'crate']);
    });
  });
}
