import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/data/project_repository.dart';
import 'package:nexus_studio/features/projects/domain/project.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('nexus_create_');
  });

  tearDown(() async {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  ProjectRepository repo() => ProjectRepository(rootOverride: () async => root);

  test('default creation stays python (regression)', () async {
    final project = await repo().create(name: 'Demo', type: ProjectType.app);

    expect(File('${project.path}/src/main.py').existsSync(), isTrue);
    expect(project.settings.activeLanguage, 'python');
    expect(project.settings.enabledLanguages, ['python']);
    expect(project.settings.entryFor('python'), 'src/main.py');
  });

  test('game creation keeps scenes and the python runner (regression)',
      () async {
    final project = await repo().create(name: 'Game', type: ProjectType.game);

    expect(File('${project.path}/scenes/main.json').existsSync(), isTrue);
    expect(File('${project.path}/src/main.py').existsSync(), isTrue);
    expect(File('${project.path}/src/scene_draw.py').existsSync(), isTrue);
    expect(project.settings.activeLanguage, 'python');
  });

  test('nex projects scaffold src/main.nex and nex settings', () async {
    final project = await repo().create(
      name: 'Nex App',
      type: ProjectType.app,
      language: 'nex',
    );

    final nex = File('${project.path}/src/main.nex');
    expect(nex.existsSync(), isTrue);
    expect(nex.readAsStringSync(), contains('screen width'));
    expect(nex.readAsStringSync(), contains('camera pos'));
    expect(
      File('${project.path}/src/main.py').existsSync(),
      isFalse,
      reason: 'no dead python entry in a nex project',
    );

    expect(project.settings.activeLanguage, 'nex');
    expect(project.settings.enabledLanguages, ['nex']);
    expect(project.settings.entryFor('nex'), 'src/main.nex');

    final reloaded = await repo().getById(project.id);
    expect(reloaded, isNotNull);
    expect(reloaded!.settings.activeLanguage, 'nex');
    expect(reloaded.settings.entryFor('nex'), 'src/main.nex');
  });

  test('nex game keeps the stage scene but no python runner', () async {
    final project = await repo().create(
      name: 'Nex Game',
      type: ProjectType.game,
      language: 'nex',
    );

    expect(File('${project.path}/scenes/main.json').existsSync(), isTrue,
        reason: 'the stage scene is language-agnostic data');
    expect(File('${project.path}/src/main.nex').existsSync(), isTrue);
    expect(File('${project.path}/src/main.py').existsSync(), isFalse);
    expect(File('${project.path}/src/scene_draw.py').existsSync(), isFalse);
    expect(project.settings.activeLanguage, 'nex');
  });

  test('cpp projects scaffold src/main.cpp', () async {
    final project = await repo().create(
      name: 'Cpp App',
      type: ProjectType.app,
      language: 'cpp',
    );

    expect(File('${project.path}/src/main.cpp').existsSync(), isTrue);
    expect(File('${project.path}/src/main.py').existsSync(), isFalse);
    expect(project.settings.activeLanguage, 'cpp');
    expect(project.settings.entryFor('cpp'), 'src/main.cpp');
  });

  test('unknown language is rejected before touching disk', () async {
    await expectLater(
      repo().create(name: 'Nope', type: ProjectType.app, language: 'ruby'),
      throwsA(isA<ArgumentError>()),
    );
    expect(root.listSync(), isEmpty, reason: 'no project dirs created');
  });
}
