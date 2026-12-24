import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_frame.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mesh_gpu.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';
import 'package:nexus_studio/features/workspace/scene/scene_sprite_cache.dart';

class _FakeSpriteCache extends SceneSpriteCache {
  _FakeSpriteCache(this.images) : super('/fake/project');

  final Map<String, ui.Image> images;

  @override
  ui.Image? get(String? raw) => images[SceneSprites.normalize(raw)];

  @override
  void prefer(String? raw) {}
}

Future<ui.Image> _solidImage(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF33AAFF),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  return image;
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
      return call.method == 'create' ? 7 : null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  /// Runs one sync through the mocked channel and returns its arguments.
  Future<Map<Object?, Object?>> syncDoc(SceneDoc doc) async {
    final controller = SceneGlController();
    await controller.initialize();
    await controller.syncScene(doc, ScenePlayState.fromDoc(doc));
    final call = calls.lastWhere((c) => c.method == 'syncFrame');
    controller.dispose();
    return call.arguments as Map<Object?, Object?>;
  }

  Future<Map<Object?, Object?>> sync(List<SceneNode> nodes) =>
      syncDoc(SceneDoc(name: 't', nodes: nodes));

  /// First 16 floats of a packed frame = the view-projection matrix.
  void expectViewProjection(Float32List data, List<double> want) {
    for (var i = 0; i < SceneGlFramePacker.vpFloats; i++) {
      expect(data[i], closeTo(want[i], want[i].abs() * 1e-5 + 1e-6),
          reason: 'vp[$i]');
    }
  }

  test('initialize stores the texture id from the platform', () async {
    final controller = SceneGlController();
    await controller.initialize();
    expect(controller.textureId, 7);
    controller.dispose();
  });

  /// Replaces the shared mock so `status` returns [status].
  void mockStatus(Map<String, Object?> status) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'create') return 7;
      if (call.method == 'status') return status;
      return null;
    });
  }

  test('startupError reports a native EGL / shader failure', () async {
    mockStatus({'ready': false, 'error': 'EGL init failed'});
    final controller = SceneGlController();
    await controller.initialize();
    expect(await controller.startupError(), 'EGL init failed');
    controller.dispose();
  });

  test('startupError is null once the renderer is ready', () async {
    mockStatus({'ready': true, 'error': null});
    final controller = SceneGlController();
    await controller.initialize();
    expect(await controller.startupError(), isNull);
    controller.dispose();
  });

  test('syncScene(follow) uses the Player-follow camera, else the doc camera',
      () async {
    const cam = SceneNode(
      id: 'c',
      type: SceneNodeTypes.camera,
      name: 'Cam',
      x: 10,
      y: 20,
      z: -240,
    );
    const player = SceneNode(
      id: 'p',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 200,
    );
    final doc = SceneDoc(
      name: 't',
      width: 720,
      height: 1280,
      nodes: const [cam, player],
    );
    final play = ScenePlayState.fromDoc(doc)
      ..update(0.05, const Offset(1, 0), 0, doc);

    final controller = SceneGlController();
    await controller.initialize();
    await controller.syncScene(doc, play);
    await controller.syncScene(doc, play, follow: true);
    controller.dispose();

    final syncs = calls.where((c) => c.method == 'syncFrame').toList();
    expect(syncs, hasLength(2));
    Float32List vp(MethodCall c) =>
        (c.arguments as Map<Object?, Object?>)['data']! as Float32List;
    expectViewProjection(
      vp(syncs[0]),
      SceneGlFramePacker.cameraFor(doc).viewProjectionMatrix().m,
    );
    expectViewProjection(
      vp(syncs[1]),
      SceneGlFramePacker.cameraForPlay(doc, play).viewProjectionMatrix().m,
    );
    // The two cameras really differ (otherwise the test proves nothing).
    expect(
      (vp(syncs[0])[12] - vp(syncs[1])[12]).abs() +
          (vp(syncs[0])[13] - vp(syncs[1])[13]).abs(),
      greaterThan(1e-4),
    );
  });

  test('syncScene(follow) forwards the play orbit/zoom into the packed header',
      () async {
    const cam = SceneNode(
      id: 'c',
      type: SceneNodeTypes.camera,
      name: 'Cam',
      x: 10,
      y: 20,
      z: -240,
    );
    const player = SceneNode(
      id: 'p',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 200,
      z: 30,
    );
    final doc = SceneDoc(
      name: 't',
      width: 720,
      height: 1280,
      nodes: const [cam, player],
    );
    final play = ScenePlayState.fromDoc(doc);

    final controller = SceneGlController();
    await controller.initialize();
    await controller.syncScene(doc, play, follow: true);
    await controller.syncScene(
      doc,
      play,
      follow: true,
      yawOffset: 20,
      pitchOffset: -6,
      zoomOffset: 120,
    );
    controller.dispose();

    final syncs = calls.where((c) => c.method == 'syncFrame').toList();
    expect(syncs, hasLength(2));
    Float32List vp(MethodCall c) =>
        (c.arguments as Map<Object?, Object?>)['data']! as Float32List;
    expectViewProjection(
      vp(syncs[0]),
      SceneGlFramePacker.cameraForPlay(doc, play).viewProjectionMatrix().m,
    );
    expectViewProjection(
      vp(syncs[1]),
      SceneGlFramePacker.cameraForPlay(
        doc,
        play,
        yawOffset: 20,
        pitchOffset: -6,
        zoomOffset: 120,
      ).viewProjectionMatrix().m,
    );
    // The orbit really changed the uploaded camera (otherwise nothing is proven).
    var delta = 0.0;
    for (var i = 0; i < SceneGlFramePacker.vpFloats; i++) {
      delta += (vp(syncs[0])[i] - vp(syncs[1])[i]).abs();
    }
    expect(delta, greaterThan(1e-3));
  });

  test('dispose twice is safe; describeError prefers the platform message', () {
    final controller = SceneGlController();
    controller.dispose();
    controller.dispose();
    expect(
      SceneGlController.describeError(
        PlatformException(code: 'FRAME', message: 'bad layout'),
      ),
      'bad layout',
    );
    expect(
      SceneGlController.describeError(PlatformException(code: 'NO_REG')),
      'NO_REG',
    );
  });

  test('syncScene sends one packed frame (vp + one record per node)', () async {
    final args = await sync(const [
      SceneNode(id: 'a', type: SceneNodeTypes.sprite, name: 'A', x: 0, y: 0),
      SceneNode(id: 'b', type: SceneNodeTypes.sprite, name: 'B', x: 9, y: 9),
    ]);
    final data = args['data']! as Float32List;
    expect(args['count'], 2);
    expect(
      data.length,
      SceneGlFramePacker.vpFloats + 2 * SceneGlFramePacker.nodeStride,
    );
  });

  test('sprite texture bindings follow packed draw order after culling',
      () async {
    final outsideImage = await _solidImage(4, 4);
    final visibleImage = await _solidImage(4, 4);
    const outside = SceneNode(
      id: 'outside',
      type: SceneNodeTypes.sprite,
      name: 'Offscreen prop',
      x: 9000,
      y: 9000,
      sprite: 'assets/outside.png',
    );
    const camera = SceneNode(
      id: 'camera',
      type: SceneNodeTypes.camera,
      name: 'Camera',
      x: 360,
      y: 640,
      z: -500,
    );
    const visible = SceneNode(
      id: 'visible',
      type: SceneNodeTypes.sprite,
      name: 'Visible prop',
      x: 320,
      y: 600,
      sprite: 'assets/visible.png',
    );
    final doc = SceneDoc(name: 'texture_order', nodes: const [
      outside,
      camera,
      visible,
    ]);
    final sprites = _FakeSpriteCache({
      'assets/outside.png': outsideImage,
      'assets/visible.png': visibleImage,
    });
    final controller = SceneGlController();
    await controller.initialize();
    await controller.syncScene(
      doc,
      ScenePlayState.fromDoc(doc),
      sprites: sprites,
    );

    final frameArgs = calls.lastWhere((c) => c.method == 'syncFrame').arguments
        as Map<Object?, Object?>;
    expect(frameArgs['count'], 1);
    final textureArgs = calls
        .lastWhere(
          (c) => c.method == 'setNodeTextures',
        )
        .arguments as Map<Object?, Object?>;
    expect(textureArgs['textureIds'], ['assets/visible.png']);

    controller.dispose();
    sprites.dispose();
    outsideImage.dispose();
    visibleImage.dispose();
  });

  test('empty mesh falls back to crate', () async {
    final args = await sync(const [
      SceneNode(id: 'a', type: SceneNodeTypes.sprite, name: 'A', x: 0, y: 0),
    ]);
    expect(args['meshes'], ['crate']);
  });

  test('each mesh is listed once and records index into that table', () async {
    final args = await sync(const [
      SceneNode(
        id: 'a',
        type: SceneNodeTypes.sprite,
        name: 'A',
        x: 0,
        y: 0,
        mesh: 'chest',
      ),
      SceneNode(id: 'b', type: SceneNodeTypes.sprite, name: 'B', x: 0, y: 0),
      SceneNode(
        id: 'c',
        type: SceneNodeTypes.sprite,
        name: 'C',
        x: 0,
        y: 0,
        mesh: 'chest',
      ),
    ]);
    final data = args['data']! as Float32List;
    expect(args['meshes'], ['chest', 'crate']);
    double meshIndexOf(int node) => data[SceneGlFramePacker.vpFloats +
        node * SceneGlFramePacker.nodeStride +
        SceneGlFramePacker.meshOffset];
    expect([meshIndexOf(0), meshIndexOf(1), meshIndexOf(2)], [0, 1, 0]);
  });

  test('node list is capped at maxNodesPerFrame', () async {
    final nodes = <SceneNode>[
      for (var i = 0; i < 200; i++)
        SceneNode(
          id: 'n$i',
          type: SceneNodeTypes.sprite,
          name: 'N$i',
          x: i.toDouble(),
          y: 0,
        ),
    ];
    final args = await sync(nodes);
    final data = args['data']! as Float32List;
    expect(args['count'], SceneGlController.maxNodesPerFrame);
    expect(
      data.length,
      SceneGlFramePacker.vpFloats +
          SceneGlController.maxNodesPerFrame * SceneGlFramePacker.nodeStride,
    );
  });

  test('camera node drives the view and is not drawn as a node', () async {
    final doc = SceneDoc(name: 't', nodes: const [
      SceneNode(
        id: 'c',
        type: SceneNodeTypes.camera,
        name: 'Cam',
        x: 64,
        y: 64,
        z: -384,
        fov: 70,
        near: 0.5,
        far: 2000,
      ),
      // In front of the camera and inside the far plane (depth ≈ 384).
      SceneNode(id: 'a', type: SceneNodeTypes.sprite, name: 'A', x: 40, y: 40),
    ]);
    final args = await syncDoc(doc);
    final data = args['data']! as Float32List;
    expect(args['count'], 1);
    expectViewProjection(
      data,
      SceneGlFramePacker.cameraFor(doc).viewProjectionMatrix().m,
    );
    // And it really is the camera node's view, not the fallback.
    final fit = SceneGlFramePacker.fitStageCam(doc).viewProjectionMatrix().m;
    expect(
      [for (var i = 0; i < 16; i++) (data[i] - fit[i]).abs()].reduce(
        (a, b) => a > b ? a : b,
      ),
      greaterThan(1e-3),
    );
  });

  test('without a camera node the stage-fit camera is used', () async {
    final doc = SceneDoc(name: 't', nodes: const [
      SceneNode(id: 'a', type: SceneNodeTypes.sprite, name: 'A', x: 0, y: 0),
    ]);
    final args = await syncDoc(doc);
    expectViewProjection(
      args['data']! as Float32List,
      SceneGlFramePacker.fitStageCam(doc).viewProjectionMatrix().m,
    );
  });

  test('custom meshes that left the scene are unloaded', () async {
    final doc = SceneDoc(name: 't', nodes: const [
      SceneNode(id: 'a', type: SceneNodeTypes.sprite, name: 'A', x: 0, y: 0),
    ]);
    final controller = SceneGlController();
    await controller.initialize();
    await controller.uploadCustomMesh(
      'gone',
      const [0, 0, 0, 1, 0, 0, 0, 1, 0],
      const [0, 1, 2],
    );
    await controller.syncScene(doc, ScenePlayState.fromDoc(doc));
    final unload = calls.lastWhere((c) => c.method == 'unloadMeshes');
    expect((unload.arguments as Map<Object?, Object?>)['activeMeshIds'], [
      'crate',
    ]);
    controller.dispose();
  });

  test('texture keeps the stage aspect instead of a square', () {
    final portrait = SceneGlController.textureSizeFor(
      SceneDoc(name: 't', nodes: const []),
    );
    expect((portrait.width, portrait.height), (360, 640));

    final landscape = SceneGlController.textureSizeFor(
      SceneDoc(name: 't', nodes: const [], width: 1280, height: 720),
    );
    expect((landscape.width, landscape.height), (640, 360));
  });

  test('initialize sends width and height to create', () async {
    final controller = SceneGlController();
    await controller.initialize(width: 360, height: 640);
    final create = calls.lastWhere((c) => c.method == 'create');
    expect(create.arguments, {'width': 360, 'height': 640});
    controller.dispose();
  });

  test('isMeshUploaded lets the play loop skip re-sending VBOs', () async {
    final controller = SceneGlController();
    await controller.initialize();
    expect(controller.isMeshUploaded('knight'), isFalse);

    const List<double> verts = [0, 0, 0, 1, 0, 0, 0, 1, 0];
    const List<int> idx = [0, 1, 2];
    await controller.uploadCustomMesh('knight', verts, idx);

    // The Scene tab guards on this flag, so one asset = one VBO upload per GL
    // context instead of one per pack (~30/s while playing).
    expect(controller.isMeshUploaded('knight'), isTrue);
    expect(calls.where((c) => c.method == 'uploadMesh').length, 1);
    controller.dispose();
  });

  test('invalid custom mesh is rejected before native acknowledgement',
      () async {
    final controller = SceneGlController();
    await controller.initialize();
    final verts = List<double>.generate(
      (SceneMeshGpu.maxVertices + 1) * 3,
      (_) => 0.0,
    );
    await expectLater(
      controller.uploadCustomMesh('too_big', verts, const [0, 1, 2]),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'MESH',
        ),
      ),
    );
    expect(controller.isMeshUploaded('too_big'), isFalse);
    expect(calls.where((c) => c.method == 'uploadMesh'), isEmpty);
    controller.dispose();
  });

  test('rejected custom mesh re-upload clears uploaded bookkeeping', () async {
    final controller = SceneGlController();
    await controller.initialize();
    const verts = <double>[0, 0, 0, 1, 0, 0, 0, 1, 0];
    const idx = <int>[0, 1, 2];
    await controller.uploadCustomMesh('knight', verts, idx);
    expect(controller.isMeshUploaded('knight'), isTrue);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'uploadMesh') {
        throw PlatformException(code: 'MESH', message: 'native rejection');
      }
      return null;
    });
    await expectLater(
      controller.uploadCustomMesh('knight', verts, idx),
      throwsA(isA<PlatformException>()),
    );
    expect(controller.isMeshUploaded('knight'), isFalse);
    controller.dispose();
  });

  test('textureSizeFor keeps the stage aspect inside the 2 GB caps', () {
    SceneDoc doc(int w, int h) =>
        SceneDoc(name: 't', nodes: const [], width: w, height: h);

    final portrait = SceneGlController.textureSizeFor(doc(720, 1280));
    expect((portrait.width, portrait.height), (360, 640));

    // A caller asking for a 4096 px long side still gets a target the phone can
    // afford: <=1024 per side and <=409,600 px, same budget as the native clamp.
    final huge =
        SceneGlController.textureSizeFor(doc(1280, 720), longSide: 4096);
    expect(huge.width, lessThanOrEqualTo(SceneGlController.maxTextureSide));
    expect(huge.height, lessThanOrEqualTo(SceneGlController.maxTextureSide));
    expect(
      huge.width * huge.height,
      lessThanOrEqualTo(SceneGlController.maxTexturePixels),
    );
    expect(huge.width / huge.height, closeTo(16 / 9, 0.02));

    // Degenerate stages stay square-safe instead of collapsing to 0 px.
    final tiny = SceneGlController.textureSizeFor(doc(1, 1), longSide: 32);
    expect((tiny.width, tiny.height), (64, 64));
  });

  test('lifecycle pause/resume are idempotent and need a live texture',
      () async {
    final controller = SceneGlController();
    // No texture yet: the hint must not reach the channel.
    await controller.pause();
    expect(calls.where((c) => c.method == 'pause'), isEmpty);

    await controller.initialize();
    await controller.pause();
    // Android sends `inactive` then `paused` for one background transition.
    await controller.pause();
    expect(calls.where((c) => c.method == 'pause').length, 1);

    await controller.resume();
    await controller.resume();
    expect(calls.where((c) => c.method == 'resume').length, 1);

    controller.dispose();
    await controller.pause();
    expect(calls.where((c) => c.method == 'pause').length, 1);
  });

  test('dispose forgets the texture id and uploaded meshes', () async {
    final controller = SceneGlController();
    await controller.initialize();
    const List<double> verts = [0, 0, 0, 1, 0, 0, 0, 1, 0];
    const List<int> idx = [0, 1, 2];
    await controller.uploadCustomMesh('knight', verts, idx);
    expect(controller.isMeshUploaded('knight'), isTrue);

    controller.dispose();
    // Nothing from the torn-down GL context may be reused by the next one.
    expect(controller.textureId, isNull);
    expect(controller.isMeshUploaded('knight'), isFalse);
  });

  // Teardown racing an active frame: the tab can be disposed (mode switch,
  // tab switch, backgrounding) while `syncFrame` is still on the channel.
  // The in-flight future must complete without throwing and the controller
  // must end up fully torn down.
  test('dispose during an in-flight syncScene completes cleanly', () async {
    final releaseSync = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'create') return 7;
      if (call.method == 'syncFrame') await releaseSync.future;
      return null;
    });

    final controller = SceneGlController();
    await controller.initialize();
    final doc = SceneDoc(name: 't', nodes: const [
      SceneNode(id: 'a', type: SceneNodeTypes.sprite, name: 'A', x: 1, y: 2),
    ]);

    final sync = controller.syncScene(doc, ScenePlayState.fromDoc(doc));
    // Let syncFrame reach the (now blocked) platform side.
    await Future<void>.delayed(Duration.zero);
    controller.dispose();
    releaseSync.complete();
    await sync.timeout(const Duration(seconds: 2));

    expect(controller.textureId, isNull);
    expect(calls.any((c) => c.method == 'dispose'), isTrue,
        reason: 'native GL must be torn down even mid-frame');
    // Restore the default mock for any later test in this file.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'create' ? 7 : null;
    });
  });

  group('captureFrame', () {
    test('returns the native PNG path and issues one captureFrame call',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'create') return 7;
        if (call.method == 'captureFrame') {
          return '/data/user/0/app/cache/scene_captures/scene_1_1.png';
        }
        return null;
      });

      final controller = SceneGlController();
      await controller.initialize();
      final path = await controller.captureFrame();

      expect(path, '/data/user/0/app/cache/scene_captures/scene_1_1.png');
      expect(
        calls.where((c) => c.method == 'captureFrame').length,
        1,
        reason: 'exactly one channel round-trip per screenshot',
      );
      final capture = calls.singleWhere((c) => c.method == 'captureFrame');
      final args = capture.arguments as Map<Object?, Object?>;
      expect(
        args['transparent'],
        isFalse,
        reason: 'default captures keep the opaque background',
      );
      expect(args['scale'], 1, reason: 'default stays on the screen buffer');
      controller.dispose();
    });

    test('scale 2 reaches the channel and invalid scales are rejected',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'create') return 7;
        if (call.method == 'captureFrame') {
          return '/data/user/0/app/cache/scene_captures/scene_2_1@2x.png';
        }
        return null;
      });

      final controller = SceneGlController();
      await controller.initialize();
      final path = await controller.captureFrame(scale: 2);

      expect(path, contains('@2x'));
      final capture = calls.singleWhere((c) => c.method == 'captureFrame');
      expect((capture.arguments as Map<Object?, Object?>)['scale'], 2);

      await expectLater(
        controller.captureFrame(scale: 3),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        controller.captureFrame(scale: 0),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        calls.where((c) => c.method == 'captureFrame').length,
        1,
        reason: 'rejected scales must never reach the channel',
      );
      controller.dispose();
    });

    test('transparent flag reaches the channel verbatim', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'create') return 7;
        if (call.method == 'captureFrame') {
          return '/data/user/0/app/cache/scene_captures/scene_2_1.png';
        }
        return null;
      });

      final controller = SceneGlController();
      await controller.initialize();
      await controller.captureFrame(transparent: true);

      final capture = calls.singleWhere((c) => c.method == 'captureFrame');
      expect(
        (capture.arguments as Map<Object?, Object?>)['transparent'],
        isTrue,
      );
      controller.dispose();
    });

    test('propagates PlatformException so callers can describeError it',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'create') return 7;
        throw PlatformException(code: 'CAPTURE', message: 'Screenshot failed');
      });

      final controller = SceneGlController();
      await controller.initialize();
      await expectLater(
        controller.captureFrame(),
        throwsA(
          isA<PlatformException>()
              .having((e) => e.code, 'code', 'CAPTURE')
              .having((e) => e.message, 'message', 'Screenshot failed'),
        ),
      );
      expect(
          SceneGlController.describeError(
            PlatformException(code: 'CAPTURE', message: 'Screenshot failed'),
          ),
          'Screenshot failed');
      controller.dispose();
    });

    test('fails fast with StateError when no scene is active', () async {
      final controller = SceneGlController();
      await expectLater(
        controller.captureFrame(),
        throwsA(isA<StateError>()),
      );
      controller.dispose();
    });

    test('treats an empty native reply as a failure, not a blank path',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'create') return 7;
        return call.method == 'captureFrame' ? '' : null;
      });

      final controller = SceneGlController();
      await controller.initialize();
      await expectLater(
        controller.captureFrame(),
        throwsA(isA<StateError>()),
      );
      controller.dispose();
    });
  });
}
