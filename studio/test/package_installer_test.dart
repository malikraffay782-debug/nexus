import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/core/languages/language_registry.dart';
import 'package:nexus_studio/features/workspace/packages/package_installer_controller.dart';
import 'package:nexus_studio/features/workspace/widgets/package_installer_sheet.dart';
import 'package:nexus_studio/services/embedded_runtime.dart';

void main() {
  test('LanguageRegistry validates package names and rejects shell injection',
      () {
    expect(LanguageRegistry.python.buildInstallPackageCommand('numpy'),
        'pip install numpy');
    // Version operators are single-quoted so shell cannot interpret redirection/glob.
    expect(LanguageRegistry.python.buildInstallPackageCommand('flask==3.0.0'),
        "pip install 'flask==3.0.0'");
    expect(
        LanguageRegistry.python.buildInstallPackageCommand('numpy; rm -rf /'),
        isNull);
    expect(LanguageRegistry.python.buildRemovePackageCommand('numpy'),
        'pip uninstall -y numpy');
  });

  test(
      'PackageInstallerController installs, lists, and removes packages safely',
      () async {
    final ran = <String>[];
    final ctrl = PackageInstallerController(
      execFn: (cmd, {String? workingDir, int timeoutSec = 60}) async {
        ran.add(cmd);
        return CommandResult(
          exitCode: 0,
          stdout: 'ok: $cmd',
          stderr: '',
          timedOut: false,
        );
      },
    );

    expect(await ctrl.installPackage('bad;cmd'), isFalse);
    expect(ctrl.error, contains('Invalid package name'));
    expect(ran, isEmpty);

    expect(await ctrl.installPackage('numpy'), isTrue);
    await ctrl.refreshInstalled();
    expect(await ctrl.removePackage('numpy'), isTrue);

    expect(ran, [
      'pip install numpy',
      'pip list --format=columns',
      'pip uninstall -y numpy',
    ]);
    ctrl.dispose();
  });

  test('timedOut/stoppedByUser fail even when exitCode is 0', () async {
    Future<void> expectFailure(CommandResult result, String error) async {
      final ctrl = PackageInstallerController(
        execFn: (cmd, {String? workingDir, int timeoutSec = 60}) async {
          return result;
        },
      );
      expect(await ctrl.installPackage('numpy'), isFalse);
      expect(ctrl.error, error);
      ctrl.dispose();
    }

    await expectFailure(
      CommandResult(exitCode: 0, stdout: '', stderr: '', timedOut: true),
      'Command timed out',
    );
    await expectFailure(
      CommandResult(
        exitCode: 0,
        stdout: '',
        stderr: '',
        timedOut: false,
        stoppedByUser: true,
      ),
      'Command stopped by user',
    );
  });

  testWidgets('sheet reports a successful install through onInstalled',
      (tester) async {
    final installed = <String>[];
    final ctrl = PackageInstallerController(
      execFn: (cmd, {String? workingDir, int timeoutSec = 60}) async =>
          CommandResult(exitCode: 0, stdout: 'ok', stderr: '', timedOut: false),
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PackageInstallerSheet(
          controller: ctrl,
          onInstalled: (pkg) async {
            installed.add(pkg);
          },
        ),
      ),
    ));

    await tester.enterText(find.byType(TextField).first, 'numpy');
    await tester.tap(find.widgetWithText(FilledButton, 'Install'));
    await tester.pumpAndSettle();

    expect(installed, ['numpy']);
    expect(tester.takeException(), isNull);
    ctrl.dispose();
  });
}
