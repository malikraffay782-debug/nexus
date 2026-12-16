import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/data/project_repository.dart';
import 'package:nexus_studio/features/projects/domain/project.dart';
import 'package:nexus_studio/features/projects/domain/project_settings.dart';

void main() {
  test('ProjectRepository.updateProjectSettings persists multi-language config atomically', () async {
    final tmpDir = await Directory.systemTemp.createTemp('nexus_proj_settings_');
    try {
      final project = Project(
        id: 'proj_1',
        name: 'Test Game',
        type: ProjectType.game,
        createdAt: DateTime.utc(2026, 12, 16),
        path: tmpDir.path,
      );
      final repo = ProjectRepository();
      final nextSettings = project.settings
          .withLanguageEnabled('cpp', true)
          .copyWith(activeLanguage: 'cpp', renderMode: 'gpu', targetFps: 60);

      final updated = await repo.updateProjectSettings(project, nextSettings);
      expect(updated.settings.enabledLanguages, ['python', 'cpp']);
      expect(updated.settings.activeLanguage, 'cpp');

      final raw = await File('${tmpDir.path}/project.json').readAsString();
      final decoded = Project.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
        path: tmpDir.path,
      );
      expect(decoded.settings.enabledLanguages, ['python', 'cpp']);
      expect(decoded.settings.activeLanguage, 'cpp');
      expect(decoded.settings.entryFor('cpp'), 'src/main.cpp');
      expect(decoded.settings.renderMode, 'gpu');
      expect(decoded.settings.targetFps, 60);
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });
}
