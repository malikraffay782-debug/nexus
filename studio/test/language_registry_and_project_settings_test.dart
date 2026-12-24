import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/core/languages/language_registry.dart';
import 'package:nexus_studio/features/projects/domain/project.dart';
import 'package:nexus_studio/features/projects/domain/project_settings.dart';

void main() {
  test('LanguageRegistry resolves built-in specs and extensions', () {
    expect(LanguageRegistry.byId('python')?.displayName, 'Python 3');
    expect(LanguageRegistry.byId('cpp')?.isCompiled, isTrue);
    expect(LanguageRegistry.forExtension('src/game.cpp')?.id, 'cpp');
    expect(LanguageRegistry.forExtension('main.py')?.id, 'python');
    expect(
      LanguageRegistry.cpp.buildRunCommand('src/main.cpp'),
      contains('clang++ -std=c++17'),
    );
  });

  test('Nex is a registered language slot end to end', () {
    expect(LanguageRegistry.builtIn.map((s) => s.id), contains('nex'));
    expect(LanguageRegistry.byId('nex')?.displayName, 'Nex');
    expect(LanguageRegistry.byId('nex')?.defaultEntry, 'src/main.nex');
    expect(LanguageRegistry.forExtension('scenes/demo.nex')?.id, 'nex');
    expect(LanguageRegistry.defaultEntryFor('nex'), 'src/main.nex');
    expect(
      LanguageRegistry.nex.buildRunCommand('src/main.nex'),
      'nex src/main.nex',
    );
  });

  test('ProjectSettings manages multiple languages and round-trips JSON', () {
    const base = ProjectSettings();
    final multi = base
        .withLanguageEnabled('cpp', true)
        .copyWith(activeLanguage: 'cpp', renderMode: 'gpu', targetFps: 60);

    expect(multi.enabledLanguages, ['python', 'cpp']);
    expect(multi.activeLanguage, 'cpp');
    expect(multi.entryFor('cpp'), 'src/main.cpp');

    final decoded = ProjectSettings.fromJson(multi.toJson());
    expect(decoded.enabledLanguages, ['python', 'cpp']);
    expect(decoded.activeLanguage, 'cpp');
    expect(decoded.renderMode, 'gpu');
    expect(decoded.targetFps, 60);

    // Disabling active language falls back cleanly to remaining enabled language.
    final fallback = decoded.withLanguageEnabled('cpp', false);
    expect(fallback.enabledLanguages, ['python']);
    expect(fallback.activeLanguage, 'python');
  });

  test('Project.fromJson stays backward compatible when settings are omitted',
      () {
    final legacy = Project.fromJson(
      {
        'id': 'demo_1',
        'name': 'Demo',
        'type': 'game',
        'createdAt': '2026-12-16T00:00:00Z',
      },
      path: '/tmp/demo_1',
    );
    expect(legacy.settings.enabledLanguages, ['python']);
    expect(legacy.settings.activeLanguage, 'python');
    expect(legacy.toJson()['settings'] is Map<String, dynamic>, isTrue);
  });
}
