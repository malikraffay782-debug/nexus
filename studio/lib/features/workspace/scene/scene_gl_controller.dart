import 'dart:async';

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

  Future<void> initialize({int size = 512}) async {
    if (_disposed || _textureId != null) return;
    final id = await _channel.invokeMethod<int>('create', {'size': size});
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

  @override
  void dispose() {
    _disposed = true;
    unawaited(_channel.invokeMethod<void>('dispose').catchError((_) {}));
    super.dispose();
  }
}
