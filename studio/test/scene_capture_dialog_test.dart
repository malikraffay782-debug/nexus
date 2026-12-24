import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_capture_dialog.dart';

void main() {
  Future<void> openDialog(
    WidgetTester tester, {
    Future<void> Function()? onShare,
    Future<void> Function()? onSave,
    bool transparent = false,
    String fileName = 'scene_1_1.png',
  }) async {
    var shared = 0;
    var saved = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextButton(
            key: const ValueKey('open'),
            onPressed: () => showCaptureResultDialog(
              tester.element(find.byKey(const ValueKey('open'))),
              fileName: fileName,
              transparent: transparent,
              onShare: onShare ?? () async => shared++,
              onSave: onSave ?? () async => saved++,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();
  }

  testWidgets('shows the saved file with share / save / done choices',
      (tester) async {
    await openDialog(tester);

    expect(find.text('Screenshot saved'), findsOneWidget);
    expect(find.text('scene_1_1.png'), findsOneWidget);
    expect(find.byKey(const ValueKey('capture-share')), findsOneWidget);
    expect(find.byKey(const ValueKey('capture-save')), findsOneWidget);
    expect(find.byKey(const ValueKey('capture-done')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('share closes the dialog and runs the callback', (tester) async {
    var shared = 0;
    await openDialog(tester, onShare: () async => shared++);

    await tester.tap(find.byKey(const ValueKey('capture-share')));
    await tester.pumpAndSettle();

    expect(shared, 1);
    expect(find.text('Screenshot saved'), findsNothing,
        reason: 'dialog must close before the action runs');
    expect(tester.takeException(), isNull);
  });

  testWidgets('save closes the dialog and runs the callback', (tester) async {
    var saved = 0;
    await openDialog(tester, onSave: () async => saved++);

    await tester.tap(find.byKey(const ValueKey('capture-save')));
    await tester.pumpAndSettle();

    expect(saved, 1);
    expect(find.text('Screenshot saved'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('transparent captures are labelled in the dialog',
      (tester) async {
    await openDialog(tester, transparent: true);

    expect(find.text('scene_1_1.png (transparent background)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2× captures carry the @2x tag in the dialog', (tester) async {
    await openDialog(tester, fileName: 'scene_1_1@2x.png');

    expect(find.text('scene_1_1@2x.png (2×)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2× transparent captures list both tags', (tester) async {
    await openDialog(
      tester,
      fileName: 'scene_1_1@2x.png',
      transparent: true,
    );

    expect(
      find.text('scene_1_1@2x.png (transparent background, 2×)'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('done only closes the dialog', (tester) async {
    var shared = 0;
    var saved = 0;
    await openDialog(
      tester,
      onShare: () async => shared++,
      onSave: () async => saved++,
    );

    await tester.tap(find.byKey(const ValueKey('capture-done')));
    await tester.pumpAndSettle();

    expect(find.text('Screenshot saved'), findsNothing);
    expect(shared, 0);
    expect(saved, 0);
    expect(tester.takeException(), isNull);
  });
}
