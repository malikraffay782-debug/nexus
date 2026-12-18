import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_pose.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_node_chrome.dart';

void main() {
  test('parented drag delta is converted to rotated parent-local axes', () {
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
      x: 20,
      y: 30,
      w: 20,
      h: 20,
      parentId: 'parent',
    );
    final pose = ScenePose.resolve(parent, byId: ScenePose.index([parent, child]));

    // A stage-down 10px gesture is +X in the parent's local frame at +90°.
    expect(
      sceneDragDeltaToParentLocal(
        const Offset(0, 30),
        scaleX: 2,
        scaleY: 3,
        parentPose: pose,
      ).dx,
      closeTo(10, 1e-6),
    );
    expect(
      sceneDragDeltaToParentLocal(
        const Offset(0, 30),
        scaleX: 2,
        scaleY: 3,
        parentPose: pose,
      ).dy,
      closeTo(0, 1e-6),
    );
  });

  test('root drag keeps stage axes and edge-on parent falls back safely', () {
    expect(
      sceneDragDeltaToParentLocal(
        const Offset(12, -18),
        scaleX: 2,
        scaleY: 3,
      ),
      const Offset(6, -6),
    );
    const edgeOn = SceneWorldPose(
      cx: 0,
      cy: 0,
      cz: 0,
      r00: 0,
      r01: 0,
      r02: 0,
      r10: 0,
      r11: 0,
      r12: 0,
      r20: 0,
      r21: 0,
      r22: 1,
    );
    expect(
      sceneDragDeltaToParentLocal(
        const Offset(12, -18),
        scaleX: 2,
        scaleY: 3,
        parentPose: edgeOn,
      ),
      const Offset(6, -6),
    );
  });
}
