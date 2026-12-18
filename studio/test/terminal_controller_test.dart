import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/terminal/terminal_controller.dart';
import 'package:nexus_studio/services/embedded_runtime.dart';

void main() {
  test(
      'TerminalController executes commands, handles cd/clear, and tracks history',
      () async {
    String? lastDir;
    final ctrl = TerminalController(
      execFn: (cmd, {String? workingDir, int timeoutSec = 60}) async {
        lastDir = workingDir;
        return CommandResult(
          exitCode: 0,
          stdout: 'ran: $cmd',
          stderr: '',
          timedOut: false,
        );
      },
    );

    await ctrl.run('cd /home/project');
    expect(ctrl.workingDir, '/home/project');

    await ctrl.run('ls -la');
    expect(lastDir, '/home/project');
    expect(ctrl.entries.last.stdout, 'ran: ls -la');

    await ctrl.run('cd ..');
    expect(ctrl.workingDir, '/home');

    expect(ctrl.historyUp(), 'cd ..');
    expect(ctrl.historyUp(), 'ls -la');
    expect(ctrl.historyDown(), 'cd ..');
    expect(ctrl.historyDown(), '');

    await ctrl.run('clear');
    expect(ctrl.entries, isEmpty);
    ctrl.dispose();
  });

  // Switching away from the Terminal tab disposes this controller while the
  // native proot child is still alive (commands run up to `timeoutSec`).
  // dispose() must request a stop — otherwise the process keeps running with
  // no Stop button left to reach it, and its output keeps streaming into the
  // shared runtime output stream.
  test('dispose during an in-flight command stops the native proot child',
      () async {
    var stopCalls = 0;
    final hold = Completer<void>();
    final ctrl = TerminalController(
      execFn: (cmd, {String? workingDir, int timeoutSec = 60}) async {
        await hold.future;
        return CommandResult(
          exitCode: 0,
          stdout: '',
          stderr: '',
          timedOut: false,
        );
      },
      stopFn: () async {
        stopCalls++;
        if (!hold.isCompleted) hold.complete();
        return true;
      },
    );

    final running = ctrl.run('sleep 999');
    expect(ctrl.running, isTrue, reason: 'command reached the exec stage');

    ctrl.dispose();
    expect(stopCalls, 1, reason: 'dispose must stop the in-flight proot child');

    // run() finishes cleanly after the stop and must not notify listeners
    // on the disposed ChangeNotifier.
    await running.timeout(const Duration(seconds: 2));
    expect(ctrl.running, isFalse);
  });
}
