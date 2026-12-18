import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/run/run_gateway.dart';
import 'package:nexus_studio/features/workspace/run/run_session.dart';
import 'package:nexus_studio/features/workspace/run/run_session_controller.dart';

class _MultiFakeGateway implements RunGateway, MultiLanguageRunGateway {
  String? lastReadinessLang;
  String? lastRunLang;
  String? lastEntry;

  @override
  Future<RuntimeReadiness> readiness() => readinessFor('python');

  @override
  Future<RuntimeReadiness> readinessFor(String language) async {
    lastReadinessLang = language;
    return RuntimeReadiness.ready;
  }

  @override
  Future<SessionRunResult> run(String projectId, {required int timeoutSec}) {
    return runWithLanguage(
      projectId,
      language: 'python',
      entryPoint: 'src/main.py',
      timeoutSec: timeoutSec,
    );
  }

  @override
  Future<SessionRunResult> runWithLanguage(
    String projectId, {
    required String language,
    required String entryPoint,
    required int timeoutSec,
  }) async {
    lastRunLang = language;
    lastEntry = entryPoint;
    return const SessionRunResult(exitCode: 0, stdout: 'cpp ok');
  }

  @override
  Future<bool> stop() async => true;
}

void main() {
  test(
      'RunSessionController forwards activeLanguage and entryPoint to MultiLanguageRunGateway',
      () async {
    final gw = _MultiFakeGateway();
    final ctrl = RunSessionController(gw);

    await ctrl.run(
      'proj_1',
      timeoutSec: 30,
      language: 'cpp',
      entryPoint: 'src/custom.cpp',
    );

    expect(gw.lastReadinessLang, 'cpp');
    expect(gw.lastRunLang, 'cpp');
    expect(gw.lastEntry, 'src/custom.cpp');
    expect(ctrl.state.phase, RunPhase.finished);
    expect(ctrl.state.stdout, 'cpp ok');
    ctrl.dispose();
  });
}
