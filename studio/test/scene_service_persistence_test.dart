import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/files/workspace_paths.dart';
import 'package:nexus_studio/features/workspace/scene/scene_service.dart';

void main() {
  late Directory tmp;
  late SceneService svc;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('nexus_scene_persist');
    svc = SceneService(tmp.path);
    Directory('${tmp.path}/scenes').createSync();
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  File sceneFile(String name) => File('${tmp.path}/scenes/$name');

  test('invalid UTF-8 scene bytes fail as WorkspaceException', () async {
    sceneFile('binary.json').writeAsBytesSync(const [0xFF, 0xFF, 0x7B]);
    await expectLater(
      svc.load('binary.json'),
      throwsA(isA<WorkspaceException>()),
    );
  });

  test('truncated scene JSON fails as WorkspaceException', () async {
    sceneFile('cut.json').writeAsStringSync('{"nodes": [');
    await expectLater(
      svc.load('cut.json'),
      throwsA(
        isA<WorkspaceException>().having(
          (e) => e.message,
          'message',
          contains('corrupt or invalid JSON'),
        ),
      ),
    );
  });

  test('non-object scene JSON fails as WorkspaceException', () async {
    sceneFile('list.json').writeAsStringSync('[]');
    await expectLater(
      svc.load('list.json'),
      throwsA(
        isA<WorkspaceException>().having(
          (e) => e.message,
          'message',
          contains('corrupt or invalid JSON'),
        ),
      ),
    );
  });

  test('oversized scene file is rejected before decoding', () async {
    final big = List<int>.filled(2 * 1024 * 1024 + 1, 0x61);
    sceneFile('big.json').writeAsBytesSync(big);
    await expectLater(
      svc.load('big.json'),
      throwsA(
        isA<WorkspaceException>().having(
          (e) => e.message,
          'message',
          contains('too large'),
        ),
      ),
    );
  });

  test('traversal-style scene names are rejected', () async {
    await expectLater(
      svc.load('sub/x.json'),
      throwsA(isA<WorkspaceException>()),
    );
    await expectLater(
      svc.load('../evil.json'),
      throwsA(isA<WorkspaceException>()),
    );
  });
}
