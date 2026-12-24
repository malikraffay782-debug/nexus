import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'scene_gl_frame.dart';
import 'scene_gl_stats.dart';
import 'scene_mesh_gpu.dart';
import 'scene_model.dart';
import 'scene_play_state.dart';
import 'scene_sprite_cache.dart';

class SceneGlController extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('com.nexus/gl_scene');
  static const int maxNodesPerFrame = SceneGlFramePacker.maxNodes;

  int? _textureId;
  int? get textureId => _textureId;

  bool _disposed = false;

  /// Last lifecycle hint sent to the native loop; keeps `inactive` + `paused`
  /// from issuing two channel calls for one background transition.
  bool _paused = false;
  final Set<String> _uploadedCustomMeshes = <String>{};
  final Set<String> _uploadedTextures = <String>{};
  final Set<String> _uploadingTextures = <String>{};
  List<String> _lastNodeTextures = const <String>[];
  (double, double, double, double)? _lastLight;
  final SceneGlFramePacker _packer = SceneGlFramePacker();

  static const int minTextureSide = 64;

  /// Hard cap for 2 GB phones (a 1024² target is ~4 MB colour + 2 MB depth).
  static const int maxTextureSide = 1024;

  /// Mirrors `SceneGlPlugin.MAX_TEXTURE_PIXELS`; the native clamp uses the same
  /// budget, so the size asked for here is the size that actually gets created.
  static const int maxTexturePixels = 409600;

  /// Default long side of the GPU stage target.
  static const int textureLongSide = 640;

  /// Render-target size that keeps the stage aspect (a portrait stage must not
  /// be drawn into a square and stretched), long side = [longSide]. The stage
  /// size comes from the same place the camera does. 720x1280 -> 360x640 =
  /// 230k px, less than the old 512x512 square (262k px).
  ///
  /// Clamped exactly like the native side ([minTextureSide]...[maxTextureSide]
  /// per axis, then [maxTexturePixels] shared): a huge stage or a bad caller
  /// cannot ask for a target the phone cannot afford.
  static ({int width, int height}) textureSizeFor(
    SceneDoc doc, {
    int longSide = textureLongSide,
  }) {
    final stage = SceneGlFramePacker.fitStageCam(doc);
    final requested = longSide.clamp(minTextureSide, maxTextureSide).toDouble();
    final scale = requested / math.max(stage.stageW, stage.stageH);
    var w = math.max(minTextureSide, (stage.stageW * scale).round());
    var h = math.max(minTextureSide, (stage.stageH * scale).round());
    final pixels = w * h;
    if (pixels > maxTexturePixels) {
      final s = math.sqrt(maxTexturePixels / pixels);
      w = math.max(minTextureSide, (w * s).floor());
      h = math.max(minTextureSide, (h * s).floor());
    }
    return (width: w, height: h);
  }

  Future<void> initialize({int width = 360, int height = 640}) async {
    if (_disposed || _textureId != null) return;
    final id = await _channel.invokeMethod<int>('create', {
      'width': width,
      'height': height,
    });
    if (!_disposed) {
      _textureId = id;
      notifyListeners();
    }
  }

  /// Packs the scene in Dart (the single, tested source of every convention)
  /// and sends one `Float32List`; Kotlin only draws it. The packer reuses one
  /// buffer, which is safe because `invokeMethod` encodes its arguments
  /// synchronously, before any later `pack` can overwrite them.
  ///
  /// [follow] is true while playing: the camera then follows the Player like
  /// the CPU preview ([SceneGlFramePacker.cameraForPlay], honouring
  /// [cameraId] and the play orbit/zoom offsets); otherwise the doc's own
  /// camera is used.
  ///
  /// [yawOffset] / [pitchOffset] / [zoomOffset] are the Play-mode orbit state
  /// (`ScenePlayController.camYawOffset`, …). They are ignored unless [follow]
  /// is true, exactly like the CPU painter which only orbits while playing.
  Future<void> syncScene(
    SceneDoc doc,
    ScenePlayState playState, {
    bool follow = false,
    String? cameraId,
    SceneSpriteCache? sprites,
    double yawOffset = 0,
    double pitchOffset = 0,
    double zoomOffset = 0,
  }) async {
    if (_disposed || _textureId == null) return;

    final frame = _packer.pack(
      cam: follow
          ? SceneGlFramePacker.cameraForPlay(
              doc,
              playState,
              preferredId: cameraId,
              yawOffset: yawOffset,
              pitchOffset: pitchOffset,
              zoomOffset: zoomOffset,
            )
          : SceneGlFramePacker.cameraFor(doc),
      doc: doc,
      play: playState,
    );

    await _channel.invokeMethod<void>('syncFrame', {
      'data': frame.data,
      'count': frame.nodeCount,
      'meshes': frame.meshes,
    });

    if (_uploadedCustomMeshes.any((id) => !frame.meshes.contains(id))) {
      await _channel.invokeMethod<void>('unloadMeshes', {
        'activeMeshIds': frame.meshes,
      });
      _uploadedCustomMeshes.retainWhere(frame.meshes.contains);
    }

    final curLight = (doc.lightX, doc.lightY, doc.lightZ, doc.ambient);
    if (_lastLight != curLight) {
      _lastLight = curLight;
      await _channel.invokeMethod<void>('setLight', {
        'lx': doc.lightX,
        'ly': doc.lightY,
        'lz': doc.lightZ,
        'ambient': doc.ambient,
      });
    }

    if (sprites != null) {
      await _syncNodeTextures(doc, sprites,
          packedSpriteKeys: frame.nodeSpriteKeys);
    }
  }

  bool isTextureUploaded(String texId) => _uploadedTextures.contains(texId);

  Future<void> uploadTexture(String texId, ui.Image image) async {
    if (_disposed ||
        _textureId == null ||
        texId.isEmpty ||
        _uploadedTextures.contains(texId) ||
        _uploadingTextures.contains(texId)) {
      return;
    }
    final w = image.width;
    final h = image.height;
    if (w < 1 || w > 512 || h < 1 || h > 512) return;

    _uploadingTextures.add(texId);
    try {
      final bd = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bd == null || _disposed || _textureId == null) return;
      final rgba = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
      await _channel.invokeMethod<void>('uploadTexture', {
        'textureId': texId,
        'width': w,
        'height': h,
        'rgba': rgba,
      });
      _uploadedTextures.add(texId);
    } finally {
      _uploadingTextures.remove(texId);
    }
  }

  Future<void> _syncNodeTextures(SceneDoc doc, SceneSpriteCache sprites,
      {List<String>? packedSpriteKeys}) async {
    final active = <String>{};
    final perNode = <String>[];
    final keys = packedSpriteKeys ??
        doc.nodes
            .map((n) => SceneSprites.normalize(n.sprite))
            .toList(growable: false);
    for (final key in keys) {
      if (key.isEmpty) {
        perNode.add('');
        continue;
      }
      final img = sprites.get(key);
      if (img != null) {
        active.add(key);
        if (!isTextureUploaded(key)) {
          await uploadTexture(key, img);
        }
        perNode.add(isTextureUploaded(key) ? key : '');
      } else {
        sprites.prefer(key);
        perNode.add('');
      }
    }

    if (!listEquals(perNode, _lastNodeTextures)) {
      _lastNodeTextures = perNode;
      await _channel.invokeMethod<void>('setNodeTextures', {
        'textureIds': perNode,
      });
    }

    if (_uploadedTextures.any((id) => !active.contains(id))) {
      await _channel.invokeMethod<void>('unloadTextures', {
        'activeTextureIds': active.toList(),
      });
      _uploadedTextures.retainWhere(active.contains);
    }
  }

  /// True when [uploadCustomMesh] already sent this id on the current GL
  /// context. The Scene tab skips re-sending VBOs while playing (~30 fps).
  bool isMeshUploaded(String meshId) => _uploadedCustomMeshes.contains(meshId);

  Future<void> uploadCustomMesh(
    String meshId,
    List<double> vertices,
    List<int> indices,
  ) async {
    if (_disposed || _textureId == null) return;
    final rejection = SceneMeshGpu.validateMesh(vertices, indices);
    if (rejection != null) {
      _uploadedCustomMeshes.remove(meshId);
      throw PlatformException(code: 'MESH', message: rejection);
    }
    try {
      await _channel.invokeMethod<void>('uploadMesh', {
        'meshId': meshId,
        'vertices': vertices,
        'indices': indices,
      });
      // Kotlin acknowledges only a validated, queued upload. A PlatformException
      // (including MESH rejection) must never make this id look uploaded.
      _uploadedCustomMeshes.add(meshId);
    } catch (_) {
      _uploadedCustomMeshes.remove(meshId);
      rethrow;
    }
  }

  /// Pause the native GL loop (app backgrounded / surface hidden). Cheap for 2 GB.
  ///
  /// Idempotent: Android sends `inactive` then `paused` for one background
  /// transition, and both must not reach the render thread. Failures are
  /// swallowed on purpose — this is a best-effort hint, not scene state.
  Future<void> pause() async {
    if (_disposed || _textureId == null || _paused) return;
    _paused = true;
    try {
      await _channel.invokeMethod<void>('pause');
    } catch (_) {
      // Renderer already gone; nothing to resume into.
    }
  }

  Future<void> resume() async {
    if (_disposed || _textureId == null || !_paused) return;
    _paused = false;
    try {
      await _channel.invokeMethod<void>('resume');
    } catch (_) {
      // Renderer already gone; the CPU preview stays the fallback.
    }
  }

  /// Native renderer health after `create`. Returns an error message when the
  /// EGL / shader setup failed, or `null` when the renderer is ready (or still
  /// starting after [tries] checks). Setup runs on the native render thread, so
  /// this polls briefly instead of assuming `create` already finished it.
  Future<String?> startupError({
    int tries = 8,
    Duration every = const Duration(milliseconds: 100),
  }) async {
    for (var i = 0; i < tries; i++) {
      if (_disposed || _textureId == null) return null;
      final st = await _channel.invokeMapMethod<String, Object?>('status');
      final err = st?['error'];
      if (err is String && err.isNotEmpty) return err;
      if (st?['ready'] == true) return null;
      await Future<void>.delayed(every);
    }
    return null;
  }

  /// One-shot read of the additive draw stats from `status` (frustum culling
  /// observability). Debug-only: returns null on any channel error or when
  /// the native build predates the keys, and never throws — a missing stat
  /// must not fail the preview.
  Future<GlDrawStats?> drawStats() async {
    if (_disposed || _textureId == null) return null;
    try {
      final st = await _channel.invokeMapMethod<String, Object?>('status');
      return GlDrawStats.tryParse(st);
    } catch (_) {
      return null;
    }
  }

  /// Asks native for a screenshot of the scene: the render thread draws one
  /// fresh frame (even while paused), reads it back, and writes a PNG into
  /// the app cache. Resolves with that absolute path. With [transparent],
  /// that frame is drawn with an alpha-0 clear so the PNG keeps a
  /// transparent background (the on-screen preview is restored before the
  /// swap and never flickers). [scale] 2 renders through an offscreen
  /// pbuffer at twice the on-screen size for a crisper export — when the
  /// device cannot, native falls back to 1× and the returned path carries
  /// `@2x` only if the readback really was 2× (check the name, don't
  /// assume). Throws [PlatformException]
  /// (`NO_GL` / `NO_CONTEXT` / `CAPTURE`) or [StateError] when no scene is
  /// active — callers surface [describeError] text; [ArgumentError] for an
  /// unsupported [scale].
  Future<String> captureFrame({bool transparent = false, int scale = 1}) async {
    if (scale != 1 && scale != 2) {
      throw ArgumentError.value(scale, 'scale', 'only 1× and 2× are supported');
    }
    if (_disposed || _textureId == null) {
      throw StateError('The GPU scene is not active');
    }
    final path =
        await _channel.invokeMethod<String>('captureFrame', <String, Object?>{
      'transparent': transparent,
      'scale': scale,
    });
    if (path == null || path.isEmpty) {
      throw StateError('Screenshot capture returned no path');
    }
    return path;
  }

  /// Short user-facing text for a failed native call.
  static String describeError(Object e) =>
      e is PlatformException ? (e.message ?? e.code) : e.toString();

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // Drop the dead texture id + VBO bookkeeping: a late `syncScene`,
    // `isMeshUploaded` or a rebuild must not reuse ids from a torn-down GL
    // context (the next `create` starts a new one).
    _textureId = null;
    _paused = false;
    _uploadedCustomMeshes.clear();
    _uploadedTextures.clear();
    _uploadingTextures.clear();
    _lastNodeTextures = const <String>[];
    _lastLight = null;
    unawaited(_channel.invokeMethod<void>('dispose').catchError((_) {}));
    super.dispose();
  }
}
