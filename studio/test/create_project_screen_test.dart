import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/application/projects_providers.dart';
import 'package:nexus_studio/features/projects/data/project_repository.dart';
import 'package:nexus_studio/features/projects/domain/project.dart';
import 'package:nexus_studio/features/projects/presentation/create_project_screen.dart';

class _CapturingProjectsController extends ProjectsController {
  String? lastLanguage;
  ProjectType? lastType;
  String? lastName;

  @override
  Future<List<Project>> build() async => const [];

  @override
  Future<Project> create({
    required String name,
    required ProjectType type,
    String language = 'python',
  }) async {
    lastName = name;
    lastType = type;
    lastLanguage = language;
    return Project(
      id: 'p1',
      name: name,
      type: type,
      createdAt: DateTime(2024, 1, 1),
      path: '/tmp/p1',
    );
  }
}

/// getById returns null so the screen stops after creation (no router push
/// in the test harness).
class _NullVerifyRepo extends ProjectRepository {
  @override
  Future<Project?> getById(String id) async => null;
}

void main() {
  testWidgets('creating a Nex project passes the language through',
      (tester) async {
    final projects = _CapturingProjectsController();

    await tester.pumpWidget(ProviderScope(
      overrides: [
        projectsProvider.overrideWith(() => projects),
        projectRepositoryProvider.overrideWithValue(_NullVerifyRepo()),
      ],
      child: const MaterialApp(home: CreateProjectScreen()),
    ));

    await tester.enterText(find.byType(TextFormField), 'My Nex Game');

    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nex'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await tester.pumpAndSettle();

    expect(projects.lastName, 'My Nex Game');
    expect(projects.lastType, ProjectType.game);
    expect(projects.lastLanguage, 'nex');
    expect(
      find.textContaining('could not be verified'),
      findsOneWidget,
      reason: 'screen stops before the router push',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('language defaults to Python 3', (tester) async {
    final projects = _CapturingProjectsController();

    await tester.pumpWidget(ProviderScope(
      overrides: [
        projectsProvider.overrideWith(() => projects),
        projectRepositoryProvider.overrideWithValue(_NullVerifyRepo()),
      ],
      child: const MaterialApp(home: CreateProjectScreen()),
    ));

    expect(
      find.widgetWithText(DropdownButtonFormField<String>, 'Python 3'),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextFormField), 'Plain App');
    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await tester.pumpAndSettle();

    expect(projects.lastLanguage, 'python');
    expect(projects.lastType, ProjectType.game);
    expect(tester.takeException(), isNull);
  });
}
