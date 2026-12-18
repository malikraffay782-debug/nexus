import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_stage_canvas.dart';

void main() {
  testWidgets('SceneAxisGizmo renders and invokes onReset on tap',
      (tester) async {
    var resets = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SceneAxisGizmo(
              yawDeg: 20,
              pitchDeg: -10,
              onReset: () => resets++,
            ),
          ),
        ),
      ),
    );

    final gizmo = find.byKey(const Key('scene_axis_gizmo'));
    expect(gizmo, findsOneWidget);

    await tester.tap(gizmo);
    await tester.pump();
    expect(resets, 1);
  });
}
