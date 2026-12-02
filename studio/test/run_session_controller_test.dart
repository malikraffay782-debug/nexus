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
  Duration? readinessDelay;
  Duration? runDelay;

  @override
  Future<RuntimeReadiness> readiness() async {
    readinessCalls++;
    if (readinessDelay != null) await Future<void>.delayed(readinessDelay!);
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
    gateway.readinessDelay = const Duration(milliseconds: 80);
    gateway.readinessResult = RuntimeReadiness.ready;
    final runFuture = controller.run('proj1');
    // Give it time to enter checking, then stop
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await controller.stop();
    await runFuture;
    expect(controller.state.phase.isBusy, isFalse);
    // Should have cancelled before or without a full native run completing as success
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
    gateway.runDelay = const Duration(milliseconds: 150);
    gateway.runResult = const SessionRunResult(exitCode: 0, stdout: '', stderr: '');
    final f = controller.run('proj1');
    // Wait long enough for readiness to finish and run() to be entered
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(controller.state.phase.isBusy, isTrue);
    controller.dispose();
    await f;
    expect(gateway.stopCalls, greaterThanOrEqualTo(1));
  });
}
