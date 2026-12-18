import '../scene/scene_model.dart';
import '../scene/scene_pose.dart';

/// Screen-space layout shared by the rect chrome and its parity tests.
class SceneChromeLayout {
  const SceneChromeLayout({
    required this.left,
    required this.top,
    required this.rollDegrees,
    required this.squash,
  });

  final double left;
  final double top;
  final double rollDegrees;
  final (double, double) squash;
}

/// Resolves the rect chrome transform without involving a BuildContext.
///
/// A null [pose] deliberately takes the original authored arithmetic. The
/// parent/point guards mirror [SceneStagePainter], so roots and polygon points
/// remain bit-for-bit on their existing path.
SceneChromeLayout resolveSceneChromeLayout(
  SceneNode node, {
  required double scaleX,
  required double scaleY,
  SceneWorldPose? pose,
}) {
  final authored = SceneChromeLayout(
    left: node.x * scaleX,
    top: node.y * scaleY,
    rollDegrees: node.rz,
    squash: node.isCamera
        ? (1.0, 1.0)
        : SceneNode.foreshorten(node.rx, node.ry),
  );
  if (pose == null) return authored;
  if (node.parentId.isEmpty || node.hasPoints) return authored;
  return SceneChromeLayout(
    left: (pose.cx - node.w * 0.5) * scaleX,
    top: (pose.cy - node.h * 0.5) * scaleY,
    rollDegrees: pose.screenRzDeg,
    squash: node.isCamera ? (1.0, 1.0) : pose.screenForeshorten,
  );
}
