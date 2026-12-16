import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_controller.dart';

Future<ui.Image> _solidImage(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF33AAFF),
  );
  final pic = recorder.endRecording();
  final img = await pic.toImage(w, h);
  pic.dispose();
  return img;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.nexus/gl_scene');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'create') return 42;
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('uploadTexture sends RGBA bytes once and enforces 512px cap', () async {
    final ctrl = SceneGlController();
    await ctrl.initialize();

    final okImg = await _solidImage(4, 4);
    await ctrl.uploadTexture('hero.png', okImg);
    await ctrl.uploadTexture('hero.png', okImg);
    okImg.dispose();

    expect(ctrl.isTextureUploaded('hero.png'), isTrue);
    final uploads = calls.where((c) => c.method == 'uploadTexture').toList();
    expect(uploads.length, 1);
    final args = uploads.single.arguments as Map<Object?, Object?>;
    expect(args['textureId'], 'hero.png');
    expect(args['width'], 4);
    expect(args['height'], 4);
    expect((args['rgba'] as Uint8List).length, 4 * 4 * 4);

    final tooBig = await _solidImage(513, 4);
    await ctrl.uploadTexture('big.png', tooBig);
    tooBig.dispose();
    expect(ctrl.isTextureUploaded('big.png'), isFalse);

    ctrl.dispose();
  });
}
