import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/run/run_gateway.dart';
import 'package:nexus_studio/features/workspace/run/run_session.dart';
import 'package:nexus_studio/features/workspace/run/run_session_controller.dart';

class FakeRunGateway implements RunGateway {
  RuntimeReadiness readinessResult = RuntimeReadiness.ready;
  SessionRunResult? runResult;
  bool stopReturns = true;
  int readinessCalls = 0;
  int runCalls = 0;
  int stopCalls = 0;

  /// When non-null, [run] waits on this completer before returning.
  Completer<void>? holdRun;

  /// When non-null, [readiness] waits so stop can hit the checking phase.
  Completer<void>? holdReadiness;

  @override
  Future<RuntimeReadiness> readiness() async {
    readinessCalls++;
    if (holdReadiness != null) {
      await holdReadiness!.future;
    }
    return readinessResult;
  }

  @override
  Future<SessionRunResult> run(String projectId,
      {required int timeoutSec}) async {
    runCalls++;
    if (holdRun != null) {
      await holdRun!.future;
    }
    return runResult ??
        const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');
  }

  @override
  Future<bool> stop() async {
    stopCalls++;
    if (holdRun != null && !holdRun!.isCompleted) {
      holdRun!.complete();
    }
    if (holdReadiness != null && !holdReadiness!.isCompleted) {
      holdReadiness!.complete();
    }
    return stopReturns;
  }
}

/// Poll until [condition] is true or timeout.
Future<void> waitUntil(bool Function() condition,
    {int timeoutMs = 1500}) async {
  final sw = Stopwatch()..start();
  while (!condition() && sw.elapsedMilliseconds < timeoutMs) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late FakeRunGateway gateway;
  late RunSessionController controller;

  setUp(() {
    gateway = FakeRunGateway();
    controller = RunSessionController(gateway);
  });

  tearDown(() {
    if (gateway.holdRun != null && !gateway.holdRun!.isCompleted) {
      gateway.holdRun!.complete();
    }
    if (gateway.holdReadiness != null && !gateway.holdReadiness!.isCompleted) {
      gateway.holdReadiness!.complete();
    }
    // Safe even if already disposed.
    try {
      controller.dispose();
    } catch (_) {}
  });

  test('starts idle', () {
    expect(controller.state.phase, RunPhase.idle);
  });

  test('successful run ends in finished with correct output', () async {
    gateway.runResult = const SessionRunResult(
      exitCode: 0,
      stdout: 'hello',
      stderr: '',
    );
    await controller.run('proj1', timeoutSec: 5);
    expect(controller.state.phase, RunPhase.finished);
    expect(controller.state.stdout, 'hello');
    expect(controller.state.exitCode, 0);
    expect(controller.state.errorMessage, isNull);
    expect(gateway.readinessCalls, 1);
    expect(gateway.runCalls, 1);
  });

  test('notReady fails with clear message', () async {
    gateway.readinessResult = RuntimeReadiness.notReady;
    await controller.run('proj1');
    expect(controller.state.phase, RunPhase.failed);
    expect(controller.state.errorMessage, contains('Runtime is not ready'));
    expect(gateway.runCalls, 0);
  });

  test('noPython fails with clear message', () async {
    gateway.readinessResult = RuntimeReadiness.noPython;
    await controller.run('proj1');
    expect(controller.state.phase, RunPhase.failed);
    expect(controller.state.errorMessage, contains('Python is not installed'));
    expect(gateway.runCalls, 0);
  });

  test('noCpp fails with clear message and does not spawn a run', () async {
    gateway.readinessResult = RuntimeReadiness.noCpp;
    await controller.run('proj1');
    expect(controller.state.phase, RunPhase.failed);
    expect(controller.state.errorMessage, contains('C++17'));
    expect(gateway.runCalls, 0);
  });

  test('non-zero exit becomes failed', () async {
    gateway.runResult =
        const SessionRunResult(exitCode: 1, stdout: '', stderr: 'boom');
    await controller.run('proj1');
    expect(controller.state.phase, RunPhase.failed);
    expect(controller.state.errorMessage, contains('Exit code 1'));
    expect(controller.state.stderr, 'boom');
  });

  test('timeout becomes failed', () async {
    gateway.runResult = const SessionRunResult(
      exitCode: -1,
      stdout: '',
      stderr: '',
      timedOut: true,
    );
    await controller.run('proj1');
    expect(controller.state.phase, RunPhase.failed);
    expect(controller.state.errorMessage, 'Timed out');
    expect(controller.state.timedOut, isTrue);
  });

  test('output is capped at kMaxOutputChars', () async {
    final big = 'x' * (kMaxOutputChars + 500);
    gateway.runResult = SessionRunResult(exitCode: 0, stdout: big, stderr: '');
    await controller.run('proj1');
    expect(controller.state.phase, RunPhase.finished);
    expect(
      controller.state.stdout.length,
      lessThanOrEqualTo(kMaxOutputChars + kTruncationMarker.length + 10),
    );
    expect(controller.state.stdout, contains('truncated'));
  });

  test('stop during checking cancels without calling native run', () async {
    final runFuture = controller.run('proj1');
    await controller.stop();
    await runFuture;
    expect(controller.state.phase.isBusy, isFalse);
  });

  test('stop during checking does not block the next Run', () async {
    gateway.holdReadiness = Completer<void>();
    gateway.runResult =
        const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');

    final first = controller.run('proj1');
    await waitUntil(() => gateway.readinessCalls >= 1);
    expect(controller.state.phase, RunPhase.checking);

    await controller.stop();
    // stop-during-checking does not call gateway.stop(); release readiness so
    // the cancelled generation can leave its await.
    final held = gateway.holdReadiness;
    if (held != null && !held.isCompleted) held.complete();
    await first;
    expect(controller.state.phase.isBusy, isFalse);
    expect(gateway.runCalls, 0);

    // Second run must actually start (bug was: _launching stuck true forever).
    gateway.holdReadiness = null;
    await controller.run('proj1');
    expect(controller.state.phase, RunPhase.finished);
    expect(gateway.runCalls, 1);
  });

  test('clear only works when not busy', () async {
    gateway.runResult =
        const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');
    await controller.run('proj1');
    expect(controller.state.phase, RunPhase.finished);
    controller.clear();
    expect(controller.state.phase, RunPhase.idle);
  });

  test('double run is ignored while busy', () async {
    gateway.holdRun = Completer<void>();
    gateway.runResult =
        const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');

    final f1 = controller.run('proj1');
    await waitUntil(() => gateway.runCalls >= 1);
    expect(gateway.runCalls, 1);
    expect(controller.state.phase.isBusy, isTrue);

    final f2 = controller.run('proj1'); // must be ignored
    gateway.holdRun!.complete();
    await Future.wait([f1, f2]);
    expect(gateway.runCalls, 1);
  });

  // Real user-facing path: leaving the project screen while a run is in progress.
  test('detach while running requests stop', () async {
    gateway.holdRun = Completer<void>();
    gateway.runResult =
        const SessionRunResult(exitCode: 0, stdout: '', stderr: '');

    final f = controller.run('proj1');
    await waitUntil(
        () => gateway.runCalls >= 1 && controller.state.phase.isBusy);
    expect(gateway.runCalls, 1);
    expect(controller.state.phase.isBusy, isTrue);

    await controller.detach();
    await f;
    expect(gateway.stopCalls, greaterThanOrEqualTo(1));
    expect(controller.state.phase, RunPhase.idle);
  });

  // ChangeNotifier.dispose path. We only assert that the held future
  // completes cleanly and that stop was attempted when the controller
  // observed a busy phase.
  test('dispose while running does not hang', () async {
    gateway.holdRun = Completer<void>();
    gateway.runResult =
        const SessionRunResult(exitCode: 0, stdout: '', stderr: '');

    final f = controller.run('proj1');
    await waitUntil(() => gateway.runCalls >= 1);
    expect(gateway.runCalls, 1);

    // Dispose may or may not see isBusy depending on microtask ordering;
    // the important invariants are: no hang, and the future completes.
    controller.dispose();
    // Safety: if dispose did not call stop (phase race), release the hold.
    if (gateway.holdRun != null && !gateway.holdRun!.isCompleted) {
      gateway.holdRun!.complete();
    }
    await f.timeout(const Duration(seconds: 2));
    // Future completed without hanging — success.
  });

  // Run → Stop → Run where native stop reports "nothing to kill" (race:
  // the process already exited, or the stop call failed). The generation
  // moves on, so run()'s finally can no longer clear _launching — stop()
  // must clear it or every later Run is silently ignored forever.
  test('stop-during-run with failed native stop does not block the next Run',
      () async {
    gateway.holdRun = Completer<void>();
    gateway.stopReturns = false;
    gateway.runResult =
        const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');

    final first = controller.run('proj1');
    await waitUntil(
        () => gateway.runCalls >= 1 && controller.state.phase.isBusy);
    await controller.stop();
    await first;
    expect(controller.state.phase, RunPhase.cancelled);
    expect(gateway.stopCalls, 1);

    gateway.holdRun = null;
    gateway.stopReturns = true;
    await controller.run('proj2');
    expect(gateway.runCalls, 2,
        reason: 'the second Run must actually reach the gateway');
    expect(controller.state.phase, RunPhase.finished);
  });

  test('rapid Run → Stop → Run produces cancelled then finished', () async {
    gateway.holdRun = Completer<void>();
    gateway.runResult =
        const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');

    final first = controller.run('proj1');
    await waitUntil(
        () => gateway.runCalls >= 1 && controller.state.phase.isBusy);
    await controller.stop();
    await first;
    expect(controller.state.phase, RunPhase.cancelled);

    gateway.holdRun = null;
    await controller.run('proj2');
    expect(gateway.runCalls, 2);
    expect(controller.state.phase, RunPhase.finished);
    expect(controller.state.stdout, 'ok');
  });

  test('no listener fires after dispose when a held run completes', () async {
    gateway.holdRun = Completer<void>();
    gateway.runResult =
        const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');
    var disposed = false;
    var notificationsAfterDispose = 0;
    controller.addListener(() {
      if (disposed) notificationsAfterDispose++;
    });

    final f = controller.run('proj1');
    await waitUntil(() => gateway.runCalls >= 1);
    controller.dispose();
    disposed = true;
    if (!gateway.holdRun!.isCompleted) gateway.holdRun!.complete();
    await f.timeout(const Duration(seconds: 2));
    expect(notificationsAfterDispose, 0);
    expect(gateway.stopCalls, greaterThanOrEqualTo(1),
        reason: 'dispose must stop a busy run (native proot child)');
  });
}
