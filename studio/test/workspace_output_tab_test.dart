import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/run/run_session.dart';
import 'package:nexus_studio/features/workspace/widgets/workspace_output_tab.dart';

void main() {
  test('parseAnsiSpans renders colored segments and resets cleanly', () {
    const base = TextStyle(color: Colors.white);
    final spans = WorkspaceOutputTab.parseAnsiSpans(
      '\x1B[32mOK\x1B[0m \x1B[31;1mFAIL\x1B[0m',
      base,
    );
    expect(
        spans.any(
            (s) => s.text == 'OK' && s.style?.color == const Color(0xFF69DB7C)),
        isTrue);
    expect(
      spans.any((s) =>
          s.text == 'FAIL' &&
          s.style?.color == const Color(0xFFFF6B6B) &&
          s.style?.fontWeight == FontWeight.bold),
      isTrue,
    );
  });

  testWidgets('WorkspaceOutputTab displays stdout, stderr, and status',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkspaceOutputTab(
            state: const RunSessionState(
              phase: RunPhase.failed,
              stdout: 'hello',
              stderr: 'boom',
              exitCode: 1,
              errorMessage: 'Exit code 1',
            ),
            onStop: () {},
            onClear: () {},
          ),
        ),
      ),
    );
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('boom'), findsOneWidget);
    expect(find.text('exit 1'), findsOneWidget);
  });
  testWidgets('Clear output is disabled while the run is stopping',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkspaceOutputTab(
            state: const RunSessionState(
              phase: RunPhase.stopping,
              stdout: 'partial output',
            ),
            onStop: () {},
            onClear: () {},
          ),
        ),
      ),
    );

    final clear = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.delete_outline),
    );
    expect(clear.onPressed, isNull);
  });

  test('parseColoredSpans auto-colors plain scene, bridge, and error lines',
      () {
    const base = TextStyle(color: Colors.white);
    final spans = WorkspaceOutputTab.parseColoredSpans(
      'Nexus scene: main\n@nexus:jump\nculled: Ground\n+----+\nError: bad',
      base,
    );
    expect(
      spans.any((s) =>
          s.text == 'Nexus scene: main' &&
          s.style?.color == const Color(0xFF66D9E8)),
      isTrue,
    );
    expect(
      spans.any((s) =>
          s.text == '@nexus:jump' && s.style?.color == const Color(0xFFE599F7)),
      isTrue,
    );
    expect(
      spans.any((s) =>
          s.text == 'culled: Ground' &&
          s.style?.color == const Color(0xFFFFD43B)),
      isTrue,
    );
    expect(
      spans.any((s) =>
          s.text == '+----+' && s.style?.color == const Color(0xFF69DB7C)),
      isTrue,
    );
    expect(
      spans.any((s) =>
          s.text == 'Error: bad' && s.style?.color == const Color(0xFFFF6B6B)),
      isTrue,
    );
  });
}
