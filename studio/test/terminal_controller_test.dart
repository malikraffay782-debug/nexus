import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/terminal/terminal_controller.dart';
import 'package:nexus_studio/services/embedded_runtime.dart';

void main() {
  test('TerminalController executes commands, handles cd/clear, and tracks history', () async {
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
}
