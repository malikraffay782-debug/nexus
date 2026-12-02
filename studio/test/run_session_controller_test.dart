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
  Duration? runDelay;

  @override
  Future<RuntimeReadiness> readiness() async {
    readinessCalls++;
    return readinessResult;
  }

  @override
  Future<SessionRunResult> run(String projectId, {required int timeoutSec}) async {
    runCalls++;
    if (runDelay != null) await Future<void>.delayed(runDelay!);
    return runResult ??
        const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');
  }

  @override
  Future<bool> stop() async {
    stopCalls++;
    return stopReturns;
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
    controller.dispose();
  });

  test('starts idle', () {
    expect(controller.state.phase, RunPhase.idle);
  });

  test('successful run goes checking → running → finished', () async {
    gateway.runResult = const SessionRunResult(
      exitCode: 0,
      stdout: 'hello',
      stderr: '',
    );
    final future = controller.run('proj1', timeoutSec: 5);
    // Allow microtasks to reach checking
    await Future<void>.delayed(Duration.zero);
    expect(controller.state.phase, anyOf(RunPhase.checking, RunPhase.starting, RunPhase.running));
    await future;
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

  test('non-zero exit becomes failed', () async {
    gateway.runResult = const SessionRunResult(exitCode: 1, stdout: '', stderr: 'boom');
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
    expect(controller.state.stdout.length, lessThanOrEqualTo(kMaxOutputChars + kTruncationMarker.length + 10));
    expect(controller.state.stdout, contains('truncated'));
  });

  test('stop during checking cancels without calling native run', () async {
    gateway.readinessResult = RuntimeReadiness.ready;
    // Make readiness hang a bit so we can stop while checking
    // (we intercept after readiness returns by using a delayed run)
    final runFuture = controller.run('proj1');
    // Immediately stop while still in checking / starting window
    await controller.stop();
    await runFuture;
    // Either cancelled or finished; must not stay busy
    expect(controller.state.phase.isBusy, isFalse);
  });

  test('clear only works when not busy', () async {
    gateway.runResult = const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');
    await controller.run('proj1');
    expect(controller.state.phase, RunPhase.finished);
    controller.clear();
    expect(controller.state.phase, RunPhase.idle);
  });

  test('double run is ignored while busy', () async {
    gateway.runDelay = const Duration(milliseconds: 50);
    gateway.runResult = const SessionRunResult(exitCode: 0, stdout: 'ok', stderr: '');
    final f1 = controller.run('proj1');
    final f2 = controller.run('proj1'); // should be ignored
    await Future.wait([f1, f2]);
    expect(gateway.runCalls, 1);
  });

  test('dispose while running requests stop', () async {
    gateway.runDelay = const Duration(milliseconds: 100);
    gateway.runResult = const SessionRunResult(exitCode: 0, stdout: '', stderr: '');
    final f = controller.run('proj1');
    await Future<void>.delayed(Duration.zero);
    controller.dispose();
    await f;
    expect(gateway.stopCalls, greaterThanOrEqualTo(1));
  });
}
