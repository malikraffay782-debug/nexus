import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'scene_model.dart';
import 'scene_play_state.dart';

class SceneGlController extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('com.nexus/gl_scene');
  static const int maxNodesPerFrame = 128;

  int? _textureId;
  int? get textureId => _textureId;

  bool _disposed = false;
  final Set<String> _uploadedCustomMeshes = <String>{};

  Future<void> initialize({int size = 512}) async {
    if (_disposed || _textureId != null) return;
    final id = await _channel.invokeMethod<int>('create', {'size': size});
    if (!_disposed) {
      _textureId = id;
      notifyListeners();
    }
  }

  Future<void> syncScene(SceneDoc doc, ScenePlayState playState) async {
    if (_disposed || _textureId == null) return;

    SceneNode? camNode;
    for (final node in doc.nodes) {
      if (node.isCamera) {
        camNode = node;
        break;
      }
    }

    final activeMeshes = <String>{};
    final nodesPayload = <Map<String, Object>>[];

    for (final node in doc.nodes) {
      if (node.isCamera) continue;
      if (nodesPayload.length >= maxNodesPerFrame) break;

      final meshId = node.mesh.isEmpty ? 'crate' : node.mesh;
      activeMeshes.add(meshId);

      // Uses playState.runtimeOffset & worldZ to fix B25 on GPU mesh path
      final offset = playState.runtimeOffset(node);
      final z = playState.worldZ(node);
      final c = node.color;

      nodesPayload.add({
        'id': node.id,
        'meshId': meshId,
        'x': (node.x + offset.dx) / 64.0,
        'y': -(node.y + offset.dy) / 64.0,
        'z': z / 64.0,
        'sx': (node.w / 64.0).clamp(0.1, 20.0),
        'sy': (node.h / 64.0).clamp(0.1, 20.0),
        'sz': (node.zDepth / 64.0).clamp(0.1, 20.0),
        'rx': node.rx,
        'ry': node.ry,
        // Editor/CPU roll is canvas.rotate(+rz): clockwise on screen (y down).
        // GL rotates +z counter-clockwise (y up), so negate to match the editor.
        // rx/ry have no CPU ground truth (the editor only foreshortens them).
        'rz': -node.rz,
        'r': ((c >> 16) & 0xFF) / 255.0,
        'g': ((c >> 8) & 0xFF) / 255.0,
        'b': (c & 0xFF) / 255.0,
        'a': ((c >> 24) & 0xFF) / 255.0,
      });
    }

    await _channel.invokeMethod<void>('syncScene', {
      'camera': {
        'x': (camNode?.x ?? 0.0) / 64.0,
        'y': -(camNode?.y ?? 0.0) / 64.0,
        'z': (camNode?.z ?? -384.0) / 64.0,
        'fov': camNode?.fov ?? 55.0,
        'near': camNode?.near ?? 0.1,
        'far': camNode?.far ?? 100.0,
      },
      'nodes': nodesPayload,
    });

    if (_uploadedCustomMeshes.any((id) => !activeMeshes.contains(id))) {
      await _channel.invokeMethod<void>('unloadMeshes', {
        'activeMeshIds': activeMeshes.toList(),
      });
      _uploadedCustomMeshes.retainWhere(activeMeshes.contains);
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
