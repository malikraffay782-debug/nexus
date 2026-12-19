import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/embedded_runtime.dart';
import 'language_catalog.dart';

enum LanguageInstallState {
  notInstalled,
  installing,
  installed,
  failed,
  timedOut,
  cancelled,
}

typedef LanguageProbe = ({
  bool ready,
  bool hasPython,
  bool hasCpp,
  String? error
});

final languageInstallControllerProvider =
    Provider<LanguageInstallController>((ref) {
  final controller = LanguageInstallController();
  ref.onDispose(controller.dispose);
  return controller;
});

class LanguageInstallController extends ChangeNotifier {
  LanguageInstallController({
    Future<LanguageProbe> Function() probe = EmbeddedRuntime.probeStatus,
    Future<PackageResult> Function(LanguageInstaller) install = _installRuntime,
    Future<PackageResult> Function() upgrade = EmbeddedRuntime.updatePackages,
  })  : _probe = probe,
        _install = install,
        _upgrade = upgrade;

  static Future<PackageResult> _installRuntime(LanguageInstaller installer) =>
      switch (installer) {
        LanguageInstaller.python =>
          EmbeddedRuntime.installPackages(const ['python']),
        LanguageInstaller.cpp => EmbeddedRuntime.installCpp(),
      };

  final Future<LanguageProbe> Function() _probe;
  final Future<PackageResult> Function(LanguageInstaller) _install;
  final Future<PackageResult> Function() _upgrade;
  final _states = <LanguageId, LanguageInstallState>{};
  final _details = <LanguageId, String>{};
  bool _disposed = false;
  bool _probing = false;
  LanguageId? _active;
  bool ready = false;
  bool upgrading = false;
  bool waitingForNative = false;
  String? probeError;
  String? upgradeNote;

  bool get busy => _active != null || upgrading || _probing;

  LanguageInstallState stateOf(LanguageId id) =>
      _states[id] ?? LanguageInstallState.notInstalled;

  String? detailOf(LanguageId id) => _details[id];

  bool _present(LanguageProbe probe, LanguageInstaller installer) =>
      probe.ready &&
      (switch (installer) {
        LanguageInstaller.python => probe.hasPython,
        LanguageInstaller.cpp => probe.hasCpp,
      });

  Future<LanguageProbe> _check() async {
    try {
      final probe = await _probe();
      ready = probe.ready && probe.error == null;
      probeError = probe.error;
      return probe;
    } catch (error) {
      ready = false;
      probeError = error.toString();
      return (ready: false, hasPython: false, hasCpp: false, error: probeError);
    }
  }

  Future<void> refresh() async {
    if (_disposed || busy) return;
    _probing = true;
    try {
      final probe = await _check();
      for (final entry in languageInstallers.entries) {
        final state = stateOf(entry.key);
        if (state == LanguageInstallState.notInstalled ||
            state == LanguageInstallState.installed) {
          _states[entry.key] =
              _present(probe, entry.value) && probe.error == null
                  ? LanguageInstallState.installed
                  : LanguageInstallState.notInstalled;
        }
      }
    } finally {
      _probing = false;
      _notify();
    }
  }

  Future<void> install(LanguageId id) async {
    final installer = languageInstallers[id];
    if (_disposed ||
        installer == null ||
        !ready ||
        busy ||
        stateOf(id) == LanguageInstallState.installed) return;
    _active = id;
    _states[id] = LanguageInstallState.installing;
    _details.remove(id);
    _notify();
    try {
      final result = await _install(installer);
      if (!result.success) {
        final detail = result.error.isNotEmpty ? result.error : result.output;
        final pending = result.pendingNativeInstall;
        final timedOut = pending != null ||
            RegExp(r'timed?\s*out|timeout', caseSensitive: false)
                .hasMatch(result.error) ||
            (installer == LanguageInstaller.cpp &&
                result.output.contains('[Timeout after '));
        _states[id] = timedOut
            ? LanguageInstallState.timedOut
            : LanguageInstallState.failed;
        _details[id] = detail.isEmpty ? 'Installation failed.' : detail;
        if (pending != null) {
          waitingForNative = true;
          _notify();
          await pending;
        }
      } else {
        final probe = await _check();
        if (probe.error == null && _present(probe, installer)) {
          _states[id] = LanguageInstallState.installed;
        } else {
          _states[id] = LanguageInstallState.failed;
          _details[id] = probe.error ??
              'The installer finished, but the runtime was not found.';
        }
      }
    } on TimeoutException catch (error) {
      _states[id] = LanguageInstallState.timedOut;
      _details[id] = error.toString();
    } catch (error) {
      _states[id] = LanguageInstallState.failed;
      _details[id] = error.toString();
    } finally {
      waitingForNative = false;
      _active = null;
      _notify();
    }
  }

  Future<void> upgradeAll() async {
    if (_disposed || busy || !ready) return;
    upgrading = true;
    upgradeNote = 'Upgrading all packages…';
    _notify();
    try {
      final result = await _upgrade();
      upgradeNote = result.success ? 'All packages upgraded.' : result.error;
    } catch (error) {
      upgradeNote = error.toString();
    } finally {
      upgrading = false;
      _notify();
    }
    await refresh();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
