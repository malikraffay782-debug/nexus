import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/data/project_exporter.dart';

void main() {
  test('plain names become safe zip names', () {
    expect(ProjectExporter.zipFileName('My Game!', 'abc'), 'My_Game.zip');
    expect(ProjectExporter.zipFileName('snake-v2.1', 'abc'), 'snake-v2.1.zip');
  });

  test('names with no usable characters fall back to the project id', () {
    expect(ProjectExporter.zipFileName('नमस्ते', 'proj_1'), 'proj_1.zip');
    expect(ProjectExporter.zipFileName('   ', 'proj_1'), 'proj_1.zip');
  });

  test('leading and trailing dots or underscores are stripped', () {
    expect(ProjectExporter.zipFileName('..secret..', 'abc'), 'secret.zip');
    expect(ProjectExporter.zipFileName('__x__', 'abc'), 'x.zip');
  });

  test('path separators can never reach the file name', () {
    final name = ProjectExporter.zipFileName('../../etc/passwd', 'abc');
    expect(name.contains('/'), isFalse);
    expect(name.contains('..'), isFalse);
  });

  test('long names are capped', () {
    final name = ProjectExporter.zipFileName('a' * 200, 'abc');
    expect(name.length, ProjectExporter.maxNameChars + '.zip'.length);
  });
}
