import 'scene_gl_frame.dart';
import 'scene_mesh_gpu.dart';
import 'scene_model.dart';

/// Low-end scene budgets (2 GB phones). Soft = warn; hard = GPU packer cap.
class SceneBudget {
  SceneBudget._();

  /// GPU packer hard cap ([SceneGlFramePacker.maxNodes]).
  static const int hardNodeCap = SceneGlFramePacker.maxNodes;

  /// Soft warning threshold — editor still allows more until [hardNodeCap].
  static const int softNodeWarn = 96;

  /// Max vertices per packed frame (2 GB safe: ~256 KB for 128 nodes × 2 verts each).
  static const int maxVertsPerFrame = 32768;

  /// Max indices per packed frame (16-bit unsigned short: ~192 KB at 49152).
  static const int maxIndicesPerFrame = 49152;

  /// Max cached meshes (matches Kotlin MAX_CACHED_MESHES = 16).
  static const int maxMeshes = 16;

  /// Max vertices per individual mesh (shared by JSON and wire-generated meshes).
  static const int maxVertsPerMesh = SceneMeshGpu.maxVertices;

  /// Max indices per individual mesh (shared by JSON and wire-generated meshes).
  static const int maxIndicesPerMesh = SceneMeshGpu.maxIndices;

  /// Skip nodes whose approximate on-screen radius is below this many
  /// stage pixels (distance / size LOD). Keeps fill cheap on low-end GPUs.
  static const double minLodStagePx = 3.0;

  /// Non-camera node count for budget UI.
  static int drawableCount(SceneDoc doc) {
    var n = 0;
    for (final node in doc.nodes) {
      if (!node.isCamera) n++;
    }
    return n;
  }

  static bool overSoftWarn(SceneDoc doc) => drawableCount(doc) >= softNodeWarn;

  static bool atOrOverHardCap(SceneDoc doc) =>
      drawableCount(doc) >= hardNodeCap;

  /// Short status line for the stage toolbar / strip. Null when healthy.
  static String? warningMessage(SceneDoc doc) {
    final n = drawableCount(doc);
    if (n >= hardNodeCap) {
      return 'Node budget $n/$hardNodeCap — GPU draws first $hardNodeCap only';
    }
    if (n >= softNodeWarn) {
      return 'Node budget $n/$hardNodeCap — approaching low-end limit';
    }
    return null;
  }
}
