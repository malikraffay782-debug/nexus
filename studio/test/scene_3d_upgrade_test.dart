import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';

void main() {
  test('SceneDoc.starter nodes are in front of camera (not all culled)', () {
    final doc = SceneDoc.starter();
    final cam = SceneCamFrame.fromNodes(doc.nodes);
    expect(cam, isNotNull);
    expect(cam!.cz, lessThan(0));

    int visibleSoft = 0;
    for (final n in doc.nodes) {
      if (n.kind == SceneNodeKind.camera) continue;
      final ok = SceneProject.aabbVisible(
        cam,
        n.x,
        n.y,
        n.w,
        n.h,
        n.z,
        n.zDepth,
        mode: SceneProjectionMode.soft,
      );
      if (ok) visibleSoft++;
    }
    expect(visibleSoft, greaterThan(0));
  });

  test('ScenePlayController camera orbit clamps and resets on stop', () {
    final ctrl = ScenePlayController();
    addTearDown(ctrl.dispose);

    ctrl.adjustCameraOrbit(120, -90);
    expect(ctrl.camYawOffset, 60.0);
    expect(ctrl.camPitchOffset, -35.0);

    ctrl.resetCameraOrbit();
    expect(ctrl.camYawOffset, 0.0);
    expect(ctrl.camPitchOffset, 0.0);

    ctrl.adjustCameraOrbit(-15, 10);
    ctrl.stop();
    expect(ctrl.camYawOffset, 0.0);
    expect(ctrl.camPitchOffset, 0.0);
  });
}
