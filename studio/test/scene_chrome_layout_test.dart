import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_pose.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_chrome_layout.dart';

void main() {
  test('parented rect chrome uses the painted world pose', () {
    const parent = SceneNode(
      id: 'parent',
      type: SceneNodeTypes.sprite,
      name: 'Parent',
      x: 100,
      y: 100,
      w: 100,
      h: 100,
      rz: 90,
    );
    const child = SceneNode(
      id: 'child',
      type: SceneNodeTypes.sprite,
      name: 'Child',
      x: 40,
      y: -10,
      w: 20,
      h: 16,
      rx: 20,
      ry: 30,
      rz: 10,
      parentId: 'parent',
    );
    final doc = SceneDoc(
      name: 'chrome',
      width: 800,
      height: 600,
      nodes: const [parent, child],
    );
    final pose = ScenePose.resolve(
      child,
      byId: ScenePose.index(doc.nodes),
    );
    const scaleX = 2.0;
    const scaleY = 3.0;

    final layout = resolveSceneChromeLayout(
      child,
      scaleX: scaleX,
      scaleY: scaleY,
      pose: pose,
    );

    expect(layout.left, (pose.cx - child.w * 0.5) * scaleX);
    expect(layout.top, (pose.cy - child.h * 0.5) * scaleY);
    expect(layout.rollDegrees, pose.screenRzDeg);
    expect(layout.squash, pose.screenForeshorten);
    expect(layout.left, isNot(child.x * scaleX));
    expect(layout.top, isNot(child.y * scaleY));
  });

  test('root chrome keeps the authored layout exactly', () {
    const root = SceneNode(
      id: 'root',
      type: SceneNodeTypes.sprite,
      name: 'Root',
      x: 17.25,
      y: -4.5,
      w: 32,
      h: 24,
      rx: 20,
      ry: 30,
      rz: 40,
    );
    // Even a resolver result for a root must not opt it into the composed path.
    final rootPose = ScenePose.resolve(root, byId: ScenePose.index([root]));
    const scaleX = 1.75;
    const scaleY = 2.25;

    final layout = resolveSceneChromeLayout(
      root,
      scaleX: scaleX,
      scaleY: scaleY,
      pose: rootPose,
    );

    expect(layout.left, root.x * scaleX);
    expect(layout.top, root.y * scaleY);
    expect(layout.rollDegrees, root.rz);
    expect(layout.squash, SceneNode.foreshorten(root.rx, root.ry));
  });
}
