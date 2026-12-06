import 'scene_gl_frame.dart';
import 'scene_model.dart';

/// Low-end scene budgets (2 GB phones). Soft = warn; hard = GPU packer cap.
class SceneBudget {
  SceneBudget._();

  /// GPU packer hard cap ([SceneGlFramePacker.maxNodes]).
  static const int hardNodeCap = SceneGlFramePacker.maxNodes;

  /// Soft warning threshold — editor still allows more until [hardNodeCap].
  static const int softNodeWarn = 96;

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

  static bool atOrOverHardCap(SceneDoc doc) => drawableCount(doc) >= hardNodeCap;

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
