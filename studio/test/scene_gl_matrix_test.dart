import 'dart:typed_data';

import 'package:flutter/material.dart' show Offset;
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_bridge.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_frame.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';

/// End-to-end stage → GL matrix contract with **real scene nodes**.
///
/// Existing tests check the packer layout and the bridge contract separately.
/// These go through the real path — `SceneDoc` + camera node → packer → packed
/// record → `SceneGlBridge.writeMvp` (exactly what the GPU uploads) — and
/// compare the result with the CPU NDC projection the editor paints with. A
/// mismatch here means the GPU preview would draw a node somewhere the CPU
/// preview does not.
void main() {
  const stageW = 800;
  const stageH = 600;

  SceneNode sprite(
    String id, {
    required double x,
    required double y,
    double z = 0,
    double w = 120,
    double h = 80,
    double zDepth = 0,
    double rx = 0,
    double ry = 0,
    double rz = 0,
  }) =>
      SceneNode(
        id: id,
        type: SceneNodeTypes.sprite,
        name: id,
        x: x,
        y: y,
        z: z,
        w: w,
        h: h,
        zDepth: zDepth,
        rx: rx,
        ry: ry,
        rz: rz,
      );

  SceneNode camera(
    String id, {
    double x = 400,
    double y = 300,
    double z = -700,
    double w = 0,
    double h = 0,
    double fov = 60,
    double near = 40,
    double far = 4000,
    double rx = 0,
    double ry = 0,
    double rz = 0,
  }) =>
      SceneNode(
        id: id,
        type: SceneNodeTypes.camera,
        name: id,
        x: x,
        y: y,
        z: z,
        w: w,
        h: h,
        fov: fov,
        near: near,
        far: far,
        rx: rx,
        ry: ry,
        rz: rz,
      );

  /// The 16 floats the GPU would upload for node [i] (`VP · model`).
  Float32List mvpOf(SceneGlFrame f, int i) {
    final o = SceneGlFramePacker.vpFloats + i * SceneGlFramePacker.nodeStride;
    final model = SceneMat4(List<double>.generate(16, (k) => f.data[o + k]));
    final vp = SceneMat4(List<double>.generate(16, (k) => f.data[k]));
    final out = Float32List(SceneGlBridge.mvpFloats);
    SceneGlBridge.writeMvp(vp, out, model: model);
    return out;
  }

  /// GPU clip → NDC for the uploaded MVP (same divide the GL pipeline does).
  (double, double, double) gpuNdc(Float32List m, double x, double y, double z) {
    final (cx, cy, cz, cw) = SceneMat4(m.toList()).transformPoint(x, y, z);
    return (cx / cw, cy / cw, cz / cw);
  }

  /// World (mesh-local) position of a unit-cube corner under the packed model:
  /// mesh is unit-size and centred, `u/v/p` are −0.5…+0.5.
  (double, double, double) modelPoint(SceneGlFrame f, int i, double u, double v,
      double p) {
    final o = SceneGlFramePacker.vpFloats + i * SceneGlFramePacker.nodeStride;
    final d = f.data;
    return (
      d[o] * u + d[o + 4] * v + d[o + 8] * p + d[o + 12],
      d[o + 1] * u + d[o + 5] * v + d[o + 9] * p + d[o + 13],
      d[o + 2] * u + d[o + 6] * v + d[o + 10] * p + d[o + 14],
    );
  }

  test('packed stage → GL matrices match the CPU NDC path (3 nodes + camera)',
      () {
    final doc = SceneDoc(
      name: 'main',
      width: stageW,
      height: stageH,
      nodes: [
        camera('cam'),
        sprite('a', x: 60, y: 80, z: -20, zDepth: 40),
        sprite('b', x: 500, y: 120, z: 60, w: 160, h: 100),
        sprite('c', x: 300, y: 400, w: 90, h: 90, zDepth: 30, rz: 30),
      ],
    );
    final cam = SceneGlFramePacker.cameraFor(doc);
    final f = SceneGlFramePacker().pack(
      cam: cam,
      doc: doc,
      play: ScenePlayState.fromDoc(doc),
    );
    expect(f.nodeCount, 3, reason: 'camera node is not drawn');

    // Header must be the camera the packer resolved (single source of truth).
    final vp = cam.viewProjectionMatrix().m;
    for (var i = 0; i < SceneGlFramePacker.vpFloats; i++) {
      expect(f.data[i], closeTo(vp[i], vp[i].abs() * 1e-6 + 1e-6));
    }

    for (var i = 0; i < f.nodeCount; i++) {
      final node = doc.nodes[i + 1];
      final mvp = mvpOf(f, i);
      final d = (node.zDepth > 1e-3) ? node.zDepth : SceneGlFramePacker.minDepthPx;

      // Centre: the node's authored rectangle centre at its slab centre.
      final cx = node.x + node.w * 0.5;
      final cy = node.y + node.h * 0.5;
      final centreModel = modelPoint(f, i, 0, 0, 0);
      expect(centreModel.$1, closeTo(cx, 1e-3), reason: '${node.id} centre x');
      expect(centreModel.$2, closeTo(cy, 1e-3), reason: '${node.id} centre y');
      expect(centreModel.$3, closeTo(node.z, 1e-3), reason: '${node.id} centre z');

      // Centre against CPU NDC (rotation keeps the centre fixed).
      final cpuCentre = SceneProject.toNdc(cam, cx, cy, node.z);
      expect(cpuCentre, isNotNull, reason: '${node.id} centre in depth slab');
      final centre = cpuCentre!;
      final gpuCentre = gpuNdc(mvp, 0, 0, 0);
      expect(gpuCentre.$1, closeTo(centre.$1, 1e-3),
          reason: '${node.id} ndc x');
      expect(gpuCentre.$2, closeTo(centre.$2, 1e-3),
          reason: '${node.id} ndc y');
      expect(gpuCentre.$3, closeTo(centre.$3, 1e-3),
          reason: '${node.id} ndc z');

      if (node.rx != 0 || node.ry != 0 || node.rz != 0) continue;

      // Unrotated: every unit-cube corner must land on the editor's rectangle
      // (x right, y down, z slab centred on node.z).
      for (final u in const [-0.5, 0.5]) {
        for (final v in const [-0.5, 0.5]) {
          for (final p in const [-0.5, 0.5]) {
            final world = modelPoint(f, i, u, v, p);
            final stageX = cx + u * node.w;
            final stageY = cy - v * node.h;
            final stageZ = node.z - p * d;
            expect(world.$1, closeTo(stageX, 1e-3));
            expect(world.$2, closeTo(stageY, 1e-3));
            expect(world.$3, closeTo(stageZ, 1e-3));

            final cpu = SceneProject.toNdc(cam, stageX, stageY, stageZ);
            if (cpu == null) continue;
            final gpu = gpuNdc(mvp, u, v, p);
            expect(gpu.$1, closeTo(cpu.$1, 1e-3),
                reason: '${node.id} corner $u,$v,$p x');
            expect(gpu.$2, closeTo(cpu.$2, 1e-3),
                reason: '${node.id} corner $u,$v,$p y');
          }
        }
      }
    }
  });

  test('rotated camera node: packed header drives the same NDC as the CPU', () {
    final doc = SceneDoc(
      name: 't',
      width: stageW,
      height: stageH,
      nodes: [
        camera('cam', x: 380, y: 320, z: -620, fov: 48, rx: 8, ry: 18, rz: 4),
      ],
    );
    final cam = SceneGlFramePacker.cameraFor(doc);
    final f = SceneGlFramePacker().pack(
      cam: cam,
      doc: doc,
      play: ScenePlayState.fromDoc(doc),
    );

    final header = Float32List.fromList(
      List<double>.generate(SceneGlFramePacker.vpFloats, (i) => f.data[i]),
    );
    // Sample the authored bounds, not just the centre: a stray axis flip or a
    // dropped camera Euler shows up here.
    for (final point in <(double, double, double)>[
      (120, 140, 0),
      (320, 140, 0),
      (120, 260, 0),
      (220, 200, 40),
    ]) {
      final cpu = SceneProject.toNdc(cam, point.$1, point.$2, point.$3);
      expect(cpu, isNotNull, reason: 'point $point in the depth slab');
      final want = cpu!;
      final gpu = gpuNdc(header, point.$1, point.$2, point.$3);
      expect(gpu.$1, closeTo(want.$1, 1e-3));
      expect(gpu.$2, closeTo(want.$2, 1e-3));
    }
  });

  test('play follow: packed model uses the same camera and Player Z as the CPU',
      () {
    const player = SceneNode(
      id: 'p',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 200,
      z: 30,
      w: 64,
      h: 64,
    );
    final doc = SceneDoc(
      name: 't',
      width: stageW,
      height: stageH,
      nodes: [player, camera('cam', x: 400, y: 300, z: -240)],
    );
    final play = ScenePlayState.fromDoc(doc)
      ..update(0.05, const Offset(1, 0), 1.0, doc);
    final cam = SceneGlFramePacker.cameraForPlay(doc, play);
    final f = SceneGlFramePacker().pack(cam: cam, doc: doc, play: play);
    expect(f.nodeCount, 1);

    final centre = modelPoint(f, 0, 0, 0, 0);
    final want = play.playerCenter(doc)!;
    expect(centre.$1, closeTo(want.dx, 1e-3));
    expect(centre.$2, closeTo(want.dy, 1e-3));
    expect(centre.$3, closeTo(play.worldZ(player), 1e-3));

    final mvp = mvpOf(f, 0);
    final gpu = gpuNdc(mvp, 0, 0, 0);
    final (sx, sy) = SceneProject.ndcToStage(cam, gpu.$1, gpu.$2);
    final cpu = SceneProject.project(
      cam,
      want.dx,
      want.dy,
      play.worldZ(player),
      mode: SceneProjectMode.ndc,
    );
    expect(cpu.visible, isTrue);
    expect(sx, closeTo(cpu.x, 0.5), reason: 'same on-screen x, <0.5 px');
    expect(sy, closeTo(cpu.y, 0.5), reason: 'same on-screen y, <0.5 px');
  });
}
