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

  test('SceneDoc.starter nodes are in front of camera (not all culled)', () {
    final doc = SceneDoc.starter('demo');
    final cam = SceneCamFrame.fromNodes(
      doc.nodes,
      stageW: doc.width.toDouble(),
      stageH: doc.height.toDouble(),
    );
    expect(cam, isNotNull);
    expect(cam!.cz, lessThan(0));

    int visibleSoft = 0;
    for (final n in doc.nodes) {
      if (n.isCamera) continue;
      final ok = SceneProject.aabbVisible(
        cam,
        n.x,
        n.y,
        n.w,
        n.h,
        n.z,
        zDepth: n.zDepth,
        mode: SceneProjectMode.soft,
      );
      if (ok) visibleSoft++;
    }
    expect(visibleSoft, greaterThan(0));
  });

  test('ScenePlayController camera orbit clamps and resets on stop', () {
    final ctrl = ScenePlayController(_TestVsync());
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

  // The Scene tab can be disposed mid-frame (tab switch, mode switch, app
  // teardown) while the fixed-step ticker is live. dispose() must stop the
  // ticker first — a surviving Ticker fails the binding with "Ticker was
  // not disposed" and keeps the play loop running after the widget is gone.
  testWidgets('dispose during an active play ticker stops the loop cleanly',
      (tester) async {
    final ctrl = ScenePlayController(tester);
    final doc = SceneDoc.starter('t');
    try {
      expect(ctrl.toggle(doc), isTrue);
      expect(ctrl.playing, isTrue);
      // A ticker reports elapsed 0 on its first tick (it starts counting
      // from the first frame), and the playTime paint throttle drops ticks
      // under 1/30 s — so playTime only advances from the second frame on.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(ctrl.playTime.value, greaterThan(0),
          reason: 'ticker advanced the play clock');

      ctrl.dispose();
      final frozen = ctrl.playTime.value;

      // A surviving ticker would keep ticking (and set playTime on a disposed
      // ValueNotifier) as soon as frames are pumped.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(ctrl.playTime.value, frozen);
      expect(ctrl.playing, isFalse);
    } finally {
      // Always release the ticker, even when an expect above fails — an
      // undisposed ticker would leak into the next test in this file.
      try {
        ctrl.dispose();
      } catch (_) {}
    }
  });

  testWidgets('rapid play on/off/on then dispose leaves no live ticker',
      (tester) async {
    final ctrl = ScenePlayController(tester);
    final doc = SceneDoc.starter('t');
    try {
      expect(ctrl.toggle(doc), isTrue);
      ctrl.stop();
      expect(ctrl.toggle(doc), isTrue);
      expect(ctrl.toggle(doc), isFalse); // toggles off
      expect(ctrl.toggle(doc), isTrue); // and back on
      await tester.pump(const Duration(milliseconds: 33));

      ctrl.dispose();
      await tester.pump(const Duration(milliseconds: 50));
      expect(ctrl.playing, isFalse);
    } finally {
      try {
        ctrl.dispose();
      } catch (_) {}
    }
  });
}
