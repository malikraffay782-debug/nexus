import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/files/workspace_file_service.dart';
import 'package:nexus_studio/features/workspace/files/workspace_paths.dart';
import 'package:nexus_studio/features/workspace/files/workspace_files_controller.dart';

/// Real-FS service whose first write can be held open, so the in-flight
/// save race is reproducible deterministically.
class _HoldableService extends WorkspaceFileService {
  _HoldableService(String projectPath) : super(projectPath);

  Completer<void>? holdFirstWrite;
  int writeCalls = 0;
  String? failFirstWriteWith;

  @override
  Future<void> writeText(String rel, String content) async {
    writeCalls++;
    if (writeCalls == 1) {
      final hold = holdFirstWrite;
      if (hold != null && !hold.isCompleted) await hold.future;
      final fail = failFirstWriteWith;
      if (fail != null) throw WorkspaceException(fail);
    }
    return super.writeText(rel, content);
  }
}

void main() {
  late Directory tmp;
  late _HoldableService svc;
  late WorkspaceFilesController ctrl;

  String disk() => File('${tmp.path}/src/main.py').readAsStringSync();

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('nexus_save_race');
    Directory('${tmp.path}/src').createSync();
    File('${tmp.path}/src/main.py').writeAsStringSync('original');
    svc = _HoldableService(tmp.path);
    ctrl = WorkspaceFilesController(tmp.path, service: svc);
    final err = await ctrl.openFile('src/main.py');
    expect(err, isNull);
  });

  tearDown(() {
    final hold = svc.holdFirstWrite;
    if (hold != null && !hold.isCompleted) hold.complete();
    try {
      ctrl.dispose();
    } catch (_) {}
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('plain save writes the file and clears dirty', () async {
    ctrl.text.text = 'v1';
    expect(ctrl.dirty, isTrue);
    expect(await ctrl.save(), isNull);
    expect(ctrl.dirty, isFalse);
    expect(svc.writeCalls, 1);
    expect(disk(), 'v1');
  });

  test('save with no open file returns null without writing', () async {
    ctrl.closeFile();
    expect(await ctrl.save(), isNull);
    expect(svc.writeCalls, 0);
  });

  test('second save waits for the in-flight write, not a false success',
      () async {
    svc.holdFirstWrite = Completer<void>();
    ctrl.text.text = 'v1';

    final f1 = ctrl.save();
    var secondDone = false;
    final f2 = ctrl.save().then((v) {
      secondDone = true;
      return v;
    });

    await Future<void>.delayed(Duration.zero);
    expect(secondDone, isFalse,
        reason: 'must not report before the write completes');
    expect(ctrl.saving, isTrue);

    svc.holdFirstWrite!.complete();
    expect(await f1, isNull);
    expect(await f2, isNull);
    expect(svc.writeCalls, 1);
    expect(disk(), 'v1');
    expect(ctrl.saving, isFalse);
  });

  test('second save receives the real error of a failed in-flight write',
      () async {
    svc.holdFirstWrite = Completer<void>();
    svc.failFirstWriteWith = 'disk full';
    ctrl.text.text = 'v1';

    final f1 = ctrl.save();
    final f2 = ctrl.save();
    svc.holdFirstWrite!.complete();

    expect(await f1, 'disk full');
    expect(await f2, 'disk full');
    expect(svc.writeCalls, 1, reason: 'a failed write must not be retried');
    expect(ctrl.dirty, isTrue);
  });

  test('save during in-flight still writes newer edits before succeeding',
      () async {
    svc.holdFirstWrite = Completer<void>();
    ctrl.text.text = 'v1';

    final f1 = ctrl.save();
    ctrl.text.text = 'v2'; // newer edit while the first write is held
    final f2 = ctrl.save();
    svc.holdFirstWrite!.complete();

    expect(await f1, isNull);
    expect(await f2, isNull);
    expect(svc.writeCalls, 2, reason: 'the newer text must be written too');
    expect(disk(), 'v2');
    expect(ctrl.dirty, isFalse);
  });
}
