import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';

void main() {
  test('projection golden vectors match Dart SceneProject (soft + NDC)', () {
    final file = File('test/golden/projection.json');
    expect(file.existsSync(), isTrue, reason: 'golden file missing');
    final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final stage = data['stage'] as Map<String, dynamic>;
    final camJson = data['camera'] as Map<String, dynamic>;
    final eps = (data['epsilon'] as num?)?.toDouble() ?? 1e-4;
    final cam = SceneCamFrame(
      cx: (camJson['cx'] as num).toDouble(),
      cy: (camJson['cy'] as num).toDouble(),
      cz: (camJson['cz'] as num).toDouble(),
      near: (camJson['near'] as num).toDouble(),
      far: (camJson['far'] as num).toDouble(),
      fovDeg: (camJson['fov'] as num).toDouble(),
      stageW: (stage['width'] as num).toDouble(),
      stageH: (stage['height'] as num).toDouble(),
    );
    final cases = data['cases'] as List<dynamic>;
    for (final raw in cases) {
      final c = Map<String, dynamic>.from(raw as Map);
      final name = c['name'] as String;
      final mode = c['mode'] == 'ndc'
          ? SceneProjectMode.ndc
          : SceneProjectMode.soft;
      final p = SceneProject.project(
        cam,
        (c['x'] as num).toDouble(),
        (c['y'] as num).toDouble(),
        (c['z'] as num).toDouble(),
        mode: mode,
      );
      expect(
        p.visible,
        c['expect_visible'] as bool,
        reason: '$name visible',
      );
      if (c['expect_visible'] != true) continue;
      final sx = (c['expect_sx'] as num).toDouble();
      final sy = (c['expect_sy'] as num).toDouble();
      final scale = (c['expect_scale'] as num).toDouble();
      expect(p.x, closeTo(sx, eps), reason: '$name sx');
      expect(p.y, closeTo(sy, eps), reason: '$name sy');
      expect(p.scale, closeTo(scale, eps), reason: '$name scale');
      // Finite and sane.
      expect(p.x.isFinite && p.y.isFinite && p.scale.isFinite, isTrue,
          reason: '$name finite');
      expect(p.scale, greaterThan(0), reason: '$name scale > 0');
    }
  });

  test('soft and NDC agree at camera center (identity scale path)', () {
    const cam = SceneCamFrame(
      cx: 360,
      cy: 640,
      cz: -240,
      near: 1,
      far: 2000,
      fovDeg: 60,
      stageW: 720,
      stageH: 1280,
    );
    final soft = SceneProject.project(cam, 360, 640, 0, mode: SceneProjectMode.soft);
    final ndc = SceneProject.project(cam, 360, 640, 0, mode: SceneProjectMode.ndc);
    expect(soft.visible, isTrue);
    expect(ndc.visible, isTrue);
    expect(soft.x, closeTo(360, 1e-9));
    expect(soft.y, closeTo(640, 1e-9));
    expect(ndc.x, closeTo(360, 1e-9));
    expect(ndc.y, closeTo(640, 1e-9));
    // Scales differ by design (soft vs 1/depth perspective).
    expect(soft.scale, lessThan(1.0));
    expect(ndc.scale, greaterThan(1.0));
  });

  test('NDC lateral cull rejects points outside FOV', () {
    const cam = SceneCamFrame(
      cx: 360,
      cy: 640,
      cz: -240,
      near: 1,
      far: 2000,
      fovDeg: 60,
      stageW: 720,
      stageH: 1280,
    );
    // Far lateral at depth 240 → outside unit square.
    final p = SceneProject.project(
      cam,
      360 + 200,
      640,
      0,
      mode: SceneProjectMode.ndc,
    );
    expect(p.visible, isFalse);
  });
}
