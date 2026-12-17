import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';

class _TestVsync implements TickerProvider {
  @override
  Ticker createTicker(TickerCallback onTick) => Ticker(onTick);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ScenePlayController camZoomOffset clamps and resets cleanly', () {
    final ctrl = ScenePlayController(_TestVsync());
    addTearDown(ctrl.dispose);

    ctrl.adjustCameraZoom(999);
    expect(ctrl.camZoomOffset, 350.0);

    ctrl.adjustCameraZoom(-2000);
    expect(ctrl.camZoomOffset, -400.0);

    ctrl.resetCameraOrbit();
    expect(ctrl.camZoomOffset, 0.0);

    ctrl.adjustCameraZoom(120);
    ctrl.stop();
    expect(ctrl.camZoomOffset, 0.0);
  });

  test('SceneCamFrame.withOrbit applies dZoom to cz', () {
    final doc = SceneDoc.starter('demo');
    final cam = SceneCamFrame.fromNodes(
      doc.nodes,
      stageW: doc.width.toDouble(),
      stageH: doc.height.toDouble(),
    )!;
    final zoomed = cam.withOrbit(10, -5, dZoom: 150);
    expect(zoomed.cz, cam.cz + 150);
    expect(zoomed.ry, cam.ry + 10);
    expect(zoomed.rx, cam.rx - 5);
  });
}
