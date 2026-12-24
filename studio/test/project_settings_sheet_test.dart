import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/domain/project_settings.dart';
import 'package:nexus_studio/features/workspace/widgets/project_settings_sheet.dart';

void main() {
  testWidgets(
      'ProjectSettingsSheet edits languages, run target, and engine defaults',
      (tester) async {
    ProjectSettings? result;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showModalBottomSheet<ProjectSettings>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => const ProjectSettingsSheet(
                    initial: ProjectSettings(),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    // Enable C++17 (name-based: the sheet lists every built-in language)
    await tester.tap(find.widgetWithText(SwitchListTile, 'C++17'));
    await tester.pumpAndSettle();

    // Pick C++17 as active run target
    await tester.tap(find.widgetWithText(ChoiceChip, 'C++17'));
    await tester.pumpAndSettle();

    // Pick GPU and 60 FPS — the sheet scrolls, and the extra built-in
    // language row pushes these below the 800×600 test fold.
    await tester.ensureVisible(find.text('60 FPS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('GPU'));
    await tester.tap(find.text('60 FPS'));
    await tester.pumpAndSettle();

    // Save lives in the header row at the top — scroll back to it.
    await tester.ensureVisible(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.enabledLanguages, ['python', 'cpp']);
    expect(result!.activeLanguage, 'cpp');
    expect(result!.renderMode, 'gpu');
    expect(result!.targetFps, 60);
  });
}
