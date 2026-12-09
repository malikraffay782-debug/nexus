import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'scene_gl_frame.dart';
import 'scene_model.dart';
import 'scene_play_state.dart';

class SceneGlController extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('com.nexus/gl_scene');
  static const int maxNodesPerFrame = SceneGlFramePacker.maxNodes;

  int? _textureId;
  int? get textureId => _textureId;

  bool _disposed = false;
  final Set<String> _uploadedCustomMeshes = <String>{};
  final SceneGlFramePacker _packer = SceneGlFramePacker();

  /// Render-target size that keeps the stage aspect (a portrait stage must not
  /// be drawn into a square and stretched), long side = [longSide]. The stage
  /// size comes from the same place the camera does. 720x1280 -> 360x640 =
  /// 230k px, less than the old 512x512 square (262k px).
  static ({int width, int height}) textureSizeFor(
    SceneDoc doc, {
    int longSide = 640,
  }) {
    final stage = SceneGlFramePacker.fitStageCam(doc);
    final scale = longSide / math.max(stage.stageW, stage.stageH);
    return (
      width: math.max(64, (stage.stageW * scale).round()),
      height: math.max(64, (stage.stageH * scale).round()),
    );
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
  /// [cameraId]); otherwise the doc's own camera is used.
  Future<void> syncScene(
    SceneDoc doc,
    ScenePlayState playState, {
    bool follow = false,
    String? cameraId,
  }) async {
    if (_disposed || _textureId == null) return;

    final frame = _packer.pack(
      cam: follow
          ? SceneGlFramePacker.cameraForPlay(
              doc,
              playState,
              preferredId: cameraId,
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
    await _channel.invokeMethod<void>('uploadMesh', {
      'meshId': meshId,
      'vertices': vertices,
      'indices': indices,
    });
    _uploadedCustomMeshes.add(meshId);
  }

  /// Pause the native GL loop (app backgrounded / surface hidden). Cheap for 2 GB.
  Future<void> pause() async {
    if (_disposed || _textureId == null) return;
    await _channel.invokeMethod<void>('pause');
  }

  Future<void> resume() async {
    if (_disposed || _textureId == null) return;
    await _channel.invokeMethod<void>('resume');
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

  /// Short user-facing text for a failed native call.
  static String describeError(Object e) =>
      e is PlatformException ? (e.message ?? e.code) : e.toString();

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_channel.invokeMethod<void>('dispose').catchError((_) {}));
    super.dispose();
  }
}
