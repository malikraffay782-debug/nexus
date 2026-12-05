import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_bridge.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';

SceneCamFrame _cam({double rx = 0, double ry = 0, double rz = 0}) =>
    SceneCamFrame(
      cx: 0,
      cy: 0,
      cz: -240,
      near: 10,
      far: 2000,
      fovDeg: 60,
      stageW: 800,
      stageH: 600,
      rx: rx,
      ry: ry,
      rz: rz,
    );

/// What the GPU does with the uploaded uniform: clip = M·p, then divide by w.
(double nx, double ny, double nz, double w) _gpu(
  Float32List m,
  double x,
  double y,
  double z,
) {
  final cx = m[0] * x + m[4] * y + m[8] * z + m[12];
  final cy = m[1] * x + m[5] * y + m[9] * z + m[13];
  final cz = m[2] * x + m[6] * y + m[10] * z + m[14];
  final cw = m[3] * x + m[7] * y + m[11] * z + m[15];
  return (cx / cw, cy / cw, cz / cw, cw);
}

Float32List _mvp(SceneCamFrame cam, {SceneMat4? model}) {
  final out = Float32List(SceneGlBridge.mvpFloats);
  SceneGlBridge.writeMvp(cam.viewProjectionMatrix(), out, model: model);
  return out;
}

/// Twice the signed area in NDC (x right, y up). > 0 means counter-clockwise.
double _signedArea(
  Float32List m,
  (double, double, double) a,
  (double, double, double) b,
  (double, double, double) c,
) {
  final pa = _gpu(m, a.$1, a.$2, a.$3);
  final pb = _gpu(m, b.$1, b.$2, b.$3);
  final pc = _gpu(m, c.$1, c.$2, c.$3);
  return (pb.$1 - pa.$1) * (pc.$2 - pa.$2) - (pc.$1 - pa.$1) * (pb.$2 - pa.$2);
}

void main() {
  group('SceneGlBridge', () {
    test('writeMvp copies the matrix column-major and honours offset', () {
      final vp = _cam().viewProjectionMatrix();
      final out = Float32List(20);
      SceneGlBridge.writeMvp(vp, out, offset: 4);
      for (var i = 0; i < 16; i++) {
        expect(out[4 + i], closeTo(vp.m[i], vp.m[i].abs() * 1e-6 + 1e-6));
      }
      expect(out[0], 0);
      expect(out[3], 0);
    });

    test('writeMvp rejects a buffer that is too small', () {
      final vp = _cam().viewProjectionMatrix();
      expect(
        () => SceneGlBridge.writeMvp(vp, Float32List(15)),
        throwsRangeError,
      );
      expect(
        () => SceneGlBridge.writeMvp(vp, Float32List(16), offset: 1),
        throwsRangeError,
      );
    });

    test('GPU NDC matches CPU toNdc for several cameras and points', () {
      final points = <(double, double, double)>[
        (0.0, 0.0, 0.0),
        (100.0, -50.0, 300.0),
        (-200.0, 120.0, 500.0),
        (50.0, 50.0, 1000.0),
      ];
      var compared = 0;
      for (final cam in [_cam(), _cam(ry: 20), _cam(rx: -10), _cam(rz: 15)]) {
        final m = _mvp(cam);
        for (final p in points) {
          final cpu = SceneProject.toNdc(cam, p.$1, p.$2, p.$3);
          if (cpu == null) continue;
          final gpu = _gpu(m, p.$1, p.$2, p.$3);
          expect(gpu.$1, closeTo(cpu.$1, 2e-3));
          expect(gpu.$2, closeTo(cpu.$2, 2e-3));
          expect(gpu.$3, closeTo(cpu.$3, 2e-3));
          compared++;
        }
      }
      expect(compared, greaterThanOrEqualTo(8));
    });

    test('depth maps near to -1 and far to +1 with w = depth', () {
      final cam = _cam();
      final m = _mvp(cam);
      final atNear = _gpu(m, 0, 0, cam.cz + cam.near);
      final atFar = _gpu(m, 0, 0, cam.cz + cam.far);
      expect(atNear.$3, closeTo(-1, 1e-3));
      expect(atFar.$3, closeTo(1, 1e-3));
      expect(atNear.$4, closeTo(cam.near, 1e-3));
      expect(atFar.$4, closeTo(cam.far, 1e-2));
    });

    test('stage right is NDC right and stage up (smaller y) is NDC up', () {
      final m = _mvp(_cam());
      expect(_gpu(m, 100, 0, 0).$1, greaterThan(0));
      expect(_gpu(m, -100, 0, 0).$1, lessThan(0));
      expect(_gpu(m, 0, -100, 0).$2, greaterThan(0));
      expect(_gpu(m, 0, 100, 0).$2, lessThan(0));
    });

    test('winding: CCW from outside stays CCW on screen (GL_CCW + cull back)',
        () {
      // Stage triangle on z = 0: A origin, C down, B right.
      // Order A, C, B has a right-hand normal of (0, 0, -1e4), i.e. toward the
      // camera at z = -240, so it is the front face.
      const a = (0.0, 0.0, 0.0);
      const c = (0.0, 100.0, 0.0);
      const b = (100.0, 0.0, 0.0);
      for (final cam in [_cam(), _cam(ry: 15), _cam(rx: -8)]) {
        final m = _mvp(cam);
        expect(_signedArea(m, a, c, b), greaterThan(0), reason: 'front face');
        expect(_signedArea(m, a, b, c), lessThan(0), reason: 'back face');
      }
    });

    test('model matrix is applied before the view-projection', () {
      final cam = _cam();
      final model = SceneMat4(<double>[
        1, 0, 0, 0, //
        0, 1, 0, 0,
        0, 0, 1, 0,
        30, -20, 100, 1,
      ]);
      final withModel = _mvp(cam, model: model);
      final plain = _mvp(cam);
      final a = _gpu(withModel, 5, 6, 7);
      final b = _gpu(plain, 35, -14, 107);
      expect(a.$1, closeTo(b.$1, 1e-4));
      expect(a.$2, closeTo(b.$2, 1e-4));
      expect(a.$3, closeTo(b.$3, 1e-4));
    });
  });
}
