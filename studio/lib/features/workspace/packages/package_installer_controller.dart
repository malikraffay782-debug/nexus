import 'package:flutter/foundation.dart';
import 'package:nexus_studio/core/languages/language_registry.dart';
import 'package:nexus_studio/services/embedded_runtime.dart';

typedef PackageExecFn = Future<CommandResult> Function(
  String command, {
  String? workingDir,
  int timeoutSec,
});

class PackageInstallerController extends ChangeNotifier {
  PackageInstallerController({
    PackageExecFn? execFn,
    String initialLanguageId = 'python',
  })  : _exec = execFn ?? EmbeddedRuntime.runCommand,
        _languageId = initialLanguageId;

  final PackageExecFn _exec;

  String _languageId;
  String get languageId => _languageId;

  bool _busy = false;
  bool get busy => _busy;

  String _output = '';
  String get output => _output;

  String? _error;
  String? get error => _error;

  bool _disposed = false;

  LanguageSpec? get activeSpec => LanguageRegistry.byId(_languageId);

  void selectLanguage(String id) {
    if (_languageId == id || _busy) return;
    _languageId = id;
    _error = null;
    notifyListeners();
  }

  Future<void> refreshInstalled() async {
    final spec = activeSpec;
    final cmd = spec?.listPackagesCmd;
    if (cmd == null) {
      _error = 'No package manager configured for $_languageId';
      notifyListeners();
      return;
    }
    await _run(cmd, timeoutSec: 60);
  }

  Future<bool> installPackage(String rawName) async {
    final spec = activeSpec;
    if (spec == null || spec.installPackageTemplate == null) {
      _error = 'Package install not supported for $_languageId';
      notifyListeners();
      return false;
    }
    final cmd = spec.buildInstallPackageCommand(rawName);
    if (cmd == null) {
      _error = 'Invalid package name: $rawName';
      notifyListeners();
      return false;
    }
    return _run(cmd, timeoutSec: 300);
  }

  Future<bool> removePackage(String rawName) async {
    final spec = activeSpec;
    if (spec == null || spec.removePackageTemplate == null) {
      _error = 'Package removal not supported for $_languageId';
      notifyListeners();
      return false;
    }
    final cmd = spec.buildRemovePackageCommand(rawName);
    if (cmd == null) {
      _error = 'Invalid package name: $rawName';
      notifyListeners();
      return false;
    }
    return _run(cmd, timeoutSec: 120);
  }

  Future<bool> _run(String cmd, {required int timeoutSec}) async {
    if (_busy) return false;
    _busy = true;
    _error = null;
    _output = '\$ $cmd\n';
    notifyListeners();

    try {
      final res = await _exec(cmd, workingDir: '/home', timeoutSec: timeoutSec);
      if (_disposed) return false;
      final buf = StringBuffer(_output);
      if (res.stdout.isNotEmpty) buf.writeln(res.stdout.trimRight());
      if (res.stderr.isNotEmpty)
        buf.writeln('[stderr]\n${res.stderr.trimRight()}');
      _output = buf.toString();
      if (res.isSuccess) return true;
      // timedOut/stoppedByUser can carry exitCode 0 (native stop race),
      // so judge the full CommandResult contract, not just the exit code.
      _error = res.timedOut
          ? 'Command timed out'
          : res.stoppedByUser
              ? 'Command stopped by user'
              : 'Command failed (exit ${res.exitCode})';
      return false;
    } catch (e) {
      if (_disposed) return false;
      _error = e.toString();
      return false;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
