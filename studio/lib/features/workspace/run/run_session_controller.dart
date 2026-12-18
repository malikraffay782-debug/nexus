import 'package:flutter/foundation.dart';

import 'run_gateway.dart';
import 'run_session.dart';

class RunSessionController extends ChangeNotifier {
  RunSessionController(this._gateway);

  final RunGateway _gateway;

  RunSessionState _state = const RunSessionState(phase: RunPhase.idle);
  RunSessionState get state => _state;

  /// Set before any await — blocks double-tap race.
  bool _launching = false;

  int _generation = 0;
  bool _stopRequested = false;
  bool _disposed = false;

  Future<void> run(String projectId,
      {int timeoutSec = 60,
      String language = 'python',
      String? entryPoint}) async {
    if (_launching || _state.phase.isBusy) return;
    final gen = ++_generation;
    _launching = true;
    _stopRequested = false;

    try {
      _emit(const RunSessionState(phase: RunPhase.checking));
      final readiness = await (_gateway is MultiLanguageRunGateway
          ? (_gateway as MultiLanguageRunGateway).readinessFor(language)
          : _gateway.readiness());
      if (!_isCurrent(gen)) return;

      switch (readiness) {
        case RuntimeReadiness.notReady:
          _fail(
            gen,
            'Runtime is not ready. Open the Runtime tab and tap Initialize.',
          );
          return;
        case RuntimeReadiness.noPython:
          _fail(
            gen,
            'Python is not installed. Open the Runtime tab and tap Install Python.',
          );
          return;
        case RuntimeReadiness.noCpp:
          _fail(
            gen,
            'C++17 (clang++) is not installed. Open Settings -> Languages to install it.',
          );
          return;
        case RuntimeReadiness.ready:
          break;
      }

      final started = DateTime.now();
      _emit(RunSessionState(phase: RunPhase.starting, startedAt: started));
      if (!_isCurrent(gen)) return;
      _emit(RunSessionState(phase: RunPhase.running, startedAt: started));

      final result = await (_gateway is MultiLanguageRunGateway
          ? (_gateway as MultiLanguageRunGateway).runWithLanguage(projectId,
              language: language,
              entryPoint: entryPoint ??
                  (language == 'cpp' ? 'src/main.cpp' : 'src/main.py'),
              timeoutSec: timeoutSec)
          : _gateway.run(projectId, timeoutSec: timeoutSec));
      if (!_isCurrent(gen)) return;
      _finish(gen, result, started);
    } catch (e) {
      if (_isCurrent(gen)) {
        _fail(gen, 'Could not start run. $e');
      }
    } finally {
      // Only the generation that set _launching may clear it (Stop-in-checking race).
      if (gen == _generation) _launching = false;
    }
  }

  Future<void> stop() async {
    if (_stopRequested) return;
    final phase = _state.phase;

    if (phase == RunPhase.checking) {
      // Invalidate the in-flight run and clear the launch gate. The run()
      // finally only clears _launching when gen still matches, so without
      // this a stop-during-checking permanently blocks every later Run.
      _generation++;
      _launching = false;
      _emit(const RunSessionState(phase: RunPhase.idle));
      return;
    }
    if (phase != RunPhase.starting && phase != RunPhase.running) return;

    final gen = _generation;
    _stopRequested = true;
    _emit(RunSessionState(
      phase: RunPhase.stopping,
      startedAt: _state.startedAt,
      stdout: _state.stdout,
      stderr: _state.stderr,
    ));
    bool nativeStopped = false;
    try {
      nativeStopped = await _gateway.stop();
    } catch (_) {
      nativeStopped = false;
    }
    // If native had nothing to kill (race / already ended) and run() has not
    // finished yet, do not leave the UI stuck in stopping forever.
    if (!_isCurrent(gen)) return;
    if (_state.phase == RunPhase.stopping && !nativeStopped) {
      _generation++;
      // Invalidate the in-flight run() too: its finally only clears
      // _launching when gen still matches, so without this a stop that beat
      // the run's completion permanently blocks every later Run.
      _launching = false;
      _emit(RunSessionState(
        phase: RunPhase.cancelled,
        startedAt: _state.startedAt,
        stdout: _state.stdout,
        stderr: _state.stderr,
        errorMessage: 'Stopped by user',
        endedAt: DateTime.now(),
      ));
    }
    // Otherwise final phase still comes from run() completion (_finish).
  }

  /// Clear the run panel after a finished / failed / cancelled run.
  /// Does not touch the gateway (process already ended). Safe while idle too.
  void clear() {
    if (_state.phase.isBusy) return;
    _generation++;
    _stopRequested = false;
    _emit(const RunSessionState(phase: RunPhase.idle));
  }

  /// Call when leaving the project screen. Cancels an in-flight run if any.
  Future<void> detach() async {
    _generation++;
    _stopRequested = false;
    _launching = false;
    final wasBusy = _state.phase.isBusy;
    _emit(const RunSessionState(phase: RunPhase.idle));
    if (wasBusy) {
      try {
        await _gateway.stop();
      } catch (_) {}
    }
  }

  bool _isCurrent(int gen) => !_disposed && gen == _generation;

  void _fail(int gen, String message) {
    if (!_isCurrent(gen)) return;
    _emit(RunSessionState(
      phase: RunPhase.failed,
      stdout: _state.stdout,
      stderr: _state.stderr,
      errorMessage: message,
      startedAt: _state.startedAt,
      endedAt: DateTime.now(),
    ));
  }

  void _finish(int gen, SessionRunResult r, DateTime started) {
    final stdout = capOutput(r.stdout);
    final stderr = capOutput(r.stderr);
    final stopped = r.stoppedByUser || _stopRequested;

    final String? message;
    final RunPhase phase;

    if (stopped) {
      phase = RunPhase.cancelled;
      message = 'Stopped by user';
    } else if (r.timedOut) {
      phase = RunPhase.failed;
      message = 'Timed out';
    } else if (r.error != null) {
      phase = RunPhase.failed;
      message = r.error;
    } else if (r.exitCode == 127) {
      phase = RunPhase.failed;
      message =
          'Command not found (exit 127). Check the Runtime tab to install required tools.';
    } else if (r.exitCode != 0) {
      phase = RunPhase.failed;
      message = 'Exit code ${r.exitCode}';
    } else {
      phase = RunPhase.finished;
      message = null;
    }

    _emit(RunSessionState(
      phase: phase,
      stdout: stdout,
      stderr: stderr,
      exitCode: r.exitCode,
      timedOut: r.timedOut,
      errorMessage: message,
      startedAt: started,
      endedAt: DateTime.now(),
    ));
  }

  void _emit(RunSessionState next) {
    if (_disposed) return;
    _state = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    if (_state.phase.isBusy) {
      _gateway.stop().catchError((_) => false);
    }
    super.dispose();
  }
}
