import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/core/languages/language_registry.dart';
import 'package:nexus_studio/features/languages/language_manager_screen.dart';
import 'package:nexus_studio/features/workspace/packages/package_installer_controller.dart';
import 'package:nexus_studio/services/embedded_runtime.dart';

void main() {
  test('LanguageRegistry validates package names and rejects shell injection', () {
    expect(LanguageRegistry.python.buildInstallPackageCommand('numpy'), 'pip install numpy');
    // Version operators are single-quoted so shell cannot interpret redirection/glob.
    expect(LanguageRegistry.python.buildInstallPackageCommand('flask==3.0.0'),
        "pip install 'flask==3.0.0'");
    expect(LanguageRegistry.python.buildInstallPackageCommand('numpy; rm -rf /'), isNull);
    expect(LanguageRegistry.python.buildRemovePackageCommand('numpy'), 'pip uninstall -y numpy');
  });

  test('PackageInstallerController installs, lists, and removes packages safely', () async {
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

  test('PackageInstallerController treats timedOut as failure even with exitCode 0', () async {
    final ctrl = PackageInstallerController(
      execFn: (cmd, {String? workingDir, int timeoutSec = 60}) async =>
          CommandResult(
        exitCode: 0,
        stdout: '',
        stderr: '',
        timedOut: true,
      ),
    );

    expect(await ctrl.installPackage('numpy'), isFalse);
    expect(ctrl.error, 'Command timed out');
    ctrl.dispose();
  });

  test('PackageInstallerController treats stoppedByUser as failure even with exitCode 0', () async {
    final ctrl = PackageInstallerController(
      execFn: (cmd, {String? workingDir, int timeoutSec = 60}) async =>
          CommandResult(
        exitCode: 0,
        stdout: '',
        stderr: '',
        timedOut: false,
        stoppedByUser: true,
      ),
    );

    expect(await ctrl.installPackage('numpy'), isFalse);
    expect(ctrl.error, 'Command stopped by user');
    ctrl.dispose();
  });

  test('PackageInstallerController reports non-zero exit code', () async {
    final ctrl = PackageInstallerController(
      execFn: (cmd, {String? workingDir, int timeoutSec = 60}) async =>
          CommandResult(
        exitCode: 2,
        stdout: '',
        stderr: 'boom',
        timedOut: false,
      ),
    );

    expect(await ctrl.installPackage('numpy'), isFalse);
    expect(ctrl.error, 'Command failed (exit 2)');
    ctrl.dispose();
  });

  test('PackageInstallerController rejects concurrent calls while busy', () async {
    final completer = Completer<CommandResult>();
    final ran = <String>[];
    final ctrl = PackageInstallerController(
      execFn: (cmd, {String? workingDir, int timeoutSec = 60}) async {
        ran.add(cmd);
        return completer.future;
      },
    );

    final first = ctrl.installPackage('numpy');
    expect(ctrl.busy, isTrue);

    expect(await ctrl.installPackage('scipy'), isFalse);
    expect(ran, ['pip install numpy']);

    completer.complete(
      CommandResult(
        exitCode: 0,
        stdout: 'ok',
        stderr: '',
        timedOut: false,
      ),
    );
    expect(await first, isTrue);
    expect(ctrl.busy, isFalse);
    ctrl.dispose();
  });

  testWidgets('LanguageManagerScreen disables all actions while an install is in flight',
      (tester) async {
    const channel = MethodChannel('com.nexus/runtime');
    final installCompleter = Completer<Map<String, dynamic>>();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      switch (call.method) {
        case 'probeStatus':
          return <String, dynamic>{
            'ready': true,
            'hasPython': false,
            'hasCpp': false,
          };
        case 'installPackage':
          return installCompleter.future;
        default:
          return <String, dynamic>{'success': true, 'output': '', 'error': ''};
      }
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    await tester.pumpWidget(
      const MaterialApp(home: LanguageManagerScreen()),
    );
    await tester.pumpAndSettle();

    final installButtons = find.text('Install');
    expect(installButtons, findsNWidgets(2));
    final upgradeButton = find.widgetWithText(FilledButton, 'Upgrade All Packages');
    expect(upgradeButton, findsOneWidget);
    expect(tester.widget<FilledButton>(upgradeButton).onPressed, isNotNull);

    await tester.tap(installButtons.first);
    await tester.pump();

    // While Python install is in flight, C++ Install and Upgrade All are disabled.
    final cppInstallButton = find.widgetWithText(FilledButton, 'Install');
    expect(cppInstallButton, findsOneWidget);
    expect(tester.widget<FilledButton>(cppInstallButton).onPressed, isNull);
    expect(tester.widget<FilledButton>(upgradeButton).onPressed, isNull);

    installCompleter.complete(
      <String, dynamic>{'success': true, 'output': 'ok', 'error': ''},
    );
    await tester.pumpAndSettle();
  });
}
