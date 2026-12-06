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
  Future<void> syncScene(SceneDoc doc, ScenePlayState playState) async {
    if (_disposed || _textureId == null) return;

    final frame = _packer.pack(
      cam: SceneGlFramePacker.cameraFor(doc),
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

  @override
  void dispose() {
    _disposed = true;
    unawaited(_channel.invokeMethod<void>('dispose').catchError((_) {}));
    super.dispose();
  }
}
