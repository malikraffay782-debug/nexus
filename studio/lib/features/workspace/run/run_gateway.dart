import '../../../services/embedded_runtime.dart';

enum RuntimeReadiness { notReady, noPython, noCpp, ready }

class SessionRunResult {
  const SessionRunResult({
    required this.exitCode,
    this.stdout = '',
    this.stderr = '',
    this.timedOut = false,
    this.stoppedByUser = false,
    this.error,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;
  final bool stoppedByUser;
  final String? error;
}

/// Controller depends on this interface (easy to fake in tests).
abstract class RunGateway {
  Future<RuntimeReadiness> readiness();
  Future<SessionRunResult> run(String projectId, {required int timeoutSec});
  Future<bool> stop();
}

/// Optional multi-language extension so existing [RunGateway] fakes stay valid.
abstract class MultiLanguageRunGateway {
  Future<RuntimeReadiness> readinessFor(String language);
  Future<SessionRunResult> runWithLanguage(
    String projectId, {
    required String language,
    required String entryPoint,
    required int timeoutSec,
  });
}

class DefaultRunGateway implements RunGateway, MultiLanguageRunGateway {
  const DefaultRunGateway();

  @override
  Future<RuntimeReadiness> readiness() => readinessFor('python');

  @override
  Future<RuntimeReadiness> readinessFor(String language) async {
    // probeStatus is filesystem-only; keys: ready, hasPython (not "python")
    final status = await EmbeddedRuntime.probeStatus();
    if (status.ready != true) return RuntimeReadiness.notReady;
    if (language == 'python' && status.hasPython != true) {
      return RuntimeReadiness.noPython;
    }
    // C++ runs need clang; without this check the run only fails later with exit 127.
    if (language == 'cpp' && status.hasCpp != true) {
      return RuntimeReadiness.noCpp;
    }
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
    try {
      final m = await EmbeddedRuntime.runProject(
        projectId,
        timeoutSec: timeoutSec,
        language: language,
        entryPoint: entryPoint,
      );
      return SessionRunResult(
        exitCode: m.exitCode,
        stdout: m.stdout,
        stderr: m.stderr,
        timedOut: m.timedOut,
        stoppedByUser: m.stoppedByUser,
      );
    } catch (e) {
      return SessionRunResult(exitCode: -1, error: e.toString());
    }
  }

  @override
  Future<bool> stop() => EmbeddedRuntime.stopRun();
}
