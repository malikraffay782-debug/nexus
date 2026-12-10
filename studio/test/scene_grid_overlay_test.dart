import 'dart:ui' show Canvas, PictureRecorder, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_renderer.dart';

void main() {
  group('GPU-mode grid overlay', () {
    test('paints into a real canvas without a GL context', () {
      // GPU mode swaps the CPU painter for a Texture, so the grid is drawn by
      // this overlay instead. It must be pure Canvas work: no nodes, no caches.
      final doc = SceneDoc.starter('jl');
      final recorder = PictureRecorder();
      final canvas = Canvas(recorder);

      SceneStagePainter.paintGrid(canvas, const Size(360, 640), 0.5, 0.5, doc);
      SceneGridOverlayPainter(doc: doc, scaleX: 0.5, scaleY: 0.5)
          .paint(canvas, const Size(360, 640));

      expect(recorder.endRecording().approximateBytesUsed, greaterThan(0));
    });

    test('repaints only when the doc or the scale changes', () {
      final doc = SceneDoc.starter('jl');
      final a = SceneGridOverlayPainter(doc: doc, scaleX: 0.5, scaleY: 0.5);
      final same = SceneGridOverlayPainter(doc: doc, scaleX: 0.5, scaleY: 0.5);
      final rescaled = SceneGridOverlayPainter(doc: doc, scaleX: 1, scaleY: 1);

      expect(a.shouldRepaint(same), isFalse);
      expect(a.shouldRepaint(rescaled), isTrue);
    });
  });
}
