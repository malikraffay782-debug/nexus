import 'package:flutter/foundation.dart';
import 'package:nexus_studio/services/embedded_runtime.dart';

typedef TerminalExecFn = Future<CommandResult> Function(
  String command, {
  String? workingDir,
  int timeoutSec,
});

typedef TerminalStopFn = Future<bool> Function();

class TerminalEntry {
  const TerminalEntry({
    required this.command,
    required this.workingDir,
    required this.stdout,
    required this.stderr,
    required this.exitCode,
    required this.durationMs,
    this.timedOut = false,
  });

  final String command;
  final String workingDir;
  final String stdout;
  final String stderr;
  final int exitCode;
  final int durationMs;
  final bool timedOut;
}

class TerminalController extends ChangeNotifier {
  TerminalController({
    TerminalExecFn? execFn,
    TerminalStopFn? stopFn,
    String initialDir = '/home',
  })  : _exec = execFn ?? EmbeddedRuntime.runCommand,
        _stop = stopFn ?? EmbeddedRuntime.stopRun,
        _workingDir = initialDir;

  final TerminalExecFn _exec;
  final TerminalStopFn _stop;

  static const int maxEntries = 200;
  static const int maxHistory = 50;

  final List<TerminalEntry> _entries = [];
  List<TerminalEntry> get entries => List.unmodifiable(_entries);

  final List<String> _history = [];
  List<String> get history => List.unmodifiable(_history);
  int _historyCursor = -1;

  String _workingDir;
  String get workingDir => _workingDir;

  bool _running = false;
  bool get running => _running;

  bool _disposed = false;

  void clear() {
    _entries.clear();
    notifyListeners();
  }

  String? historyUp() {
    if (_history.isEmpty) return null;
    if (_historyCursor == -1) {
      _historyCursor = _history.length - 1;
    } else if (_historyCursor > 0) {
      _historyCursor--;
    }
    return _history[_historyCursor];
  }

  String? historyDown() {
    if (_history.isEmpty || _historyCursor == -1) return null;
    if (_historyCursor < _history.length - 1) {
      _historyCursor++;
      return _history[_historyCursor];
    }
    _historyCursor = -1;
    return '';
  }

  Future<void> stop() async {
    if (!_running) return;
    await _stop();
  }

  Future<void> run(String rawCommand, {int timeoutSec = 120}) async {
    final cmd = rawCommand.trim();
    if (cmd.isEmpty || _running) return;

    _history.remove(cmd);
    _history.add(cmd);
    if (_history.length > maxHistory) _history.removeAt(0);
    _historyCursor = -1;

    if (cmd == 'clear') {
      clear();
      return;
    }

    if (cmd == 'cd' || cmd.startsWith('cd ')) {
      final target = cmd == 'cd' ? '/home' : cmd.substring(3).trim();
      final nextDir = _resolveCd(_workingDir, target);
      _workingDir = nextDir;
      _append(
        TerminalEntry(
          command: cmd,
          workingDir: _workingDir,
          stdout: '',
          stderr: '',
          exitCode: 0,
          durationMs: 0,
        ),
      );
      return;
    }

    _running = true;
    notifyListeners();

    final sw = Stopwatch()..start();
    try {
      final res = await _exec(
        cmd,
        workingDir: _workingDir,
        timeoutSec: timeoutSec,
      );
      sw.stop();
      if (_disposed) return;
      _append(
        TerminalEntry(
          command: cmd,
          workingDir: _workingDir,
          stdout: res.stdout,
          stderr: res.stderr,
          exitCode: res.exitCode,
          durationMs: sw.elapsedMilliseconds,
          timedOut: res.timedOut,
        ),
      );
    } catch (e) {
      sw.stop();
      if (_disposed) return;
      _append(
        TerminalEntry(
          command: cmd,
          workingDir: _workingDir,
          stdout: '',
          stderr: e.toString(),
          exitCode: -1,
          durationMs: sw.elapsedMilliseconds,
        ),
      );
    } finally {
      _running = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _append(TerminalEntry entry) {
    _entries.add(entry);
    if (_entries.length > maxEntries) {
      _entries.removeAt(0);
    }
    notifyListeners();
  }

  static String _resolveCd(String current, String target) {
    if (target.isEmpty || target == '~') return '/home';
    final base = target.startsWith('/')
        ? <String>[]
        : current.split('/').where((s) => s.isNotEmpty).toList();
    for (final part in target.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (base.isNotEmpty) base.removeLast();
      } else {
        base.add(part);
      }
    }
    return '/${base.join('/')}';
  }

  @override
  void dispose() {
    _disposed = true;
    // An in-flight command owns a native proot child (up to `timeoutSec`).
    // Without this, disposing the Terminal tab (tab switch / screen exit)
    // leaves that process running with no Stop button to reach it, and its
    // output keeps streaming into the shared runtime output stream.
    if (_running) {
      // Best-effort: never await a native kill from dispose.
      _stop().catchError((_) => false);
    }
    super.dispose();
  }
}
