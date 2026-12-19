import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/features/languages/language_catalog.dart';
import 'package:nexus_studio/features/languages/language_install_controller.dart';
import 'package:nexus_studio/features/languages/language_manager_screen.dart';
import 'package:nexus_studio/services/embedded_runtime.dart';

class _Runtime {
  final calls = <LanguageInstaller>[];
  var result = Completer<PackageResult>();
  bool hasPython = false;

  Future<LanguageProbe> probe() async => (
        ready: true,
        hasPython: hasPython,
        hasCpp: false,
        error: null,
      );

  Future<PackageResult> install(LanguageInstaller installer) {
    calls.add(installer);
    return result.future;
  }
}

const _success = PackageResult(success: true, output: '', error: '');

void main() {
  late _Runtime runtime;
  late LanguageInstallController controller;

  setUp(() {
    runtime = _Runtime();
    controller = LanguageInstallController(
        probe: runtime.probe, install: runtime.install);
  });
  tearDown(() => controller.dispose());

  for (final outcome in [
    LanguageInstallState.installed,
    LanguageInstallState.failed,
    LanguageInstallState.timedOut
  ]) {
    test('installation transitions to ${outcome.name}', () async {
      await controller.refresh();
      expect(controller.stateOf(LanguageId.python),
          LanguageInstallState.notInstalled);
      expect(runtime.calls, isEmpty);
      final operation = controller.install(LanguageId.python);
      expect(controller.stateOf(LanguageId.python),
          LanguageInstallState.installing);
      await controller.install(LanguageId.python);
      expect(runtime.calls, [LanguageInstaller.python]);
      switch (outcome) {
        case LanguageInstallState.installed:
          runtime.hasPython = true;
          runtime.result.complete(_success);
        case LanguageInstallState.timedOut:
          runtime.result
              .completeError(TimeoutException('Native deadline expired'));
        default:
          runtime.result.complete(const PackageResult(
              success: false, output: '', error: 'Package rejected'));
      }
      await operation;
      expect(controller.stateOf(LanguageId.python), outcome);
      expect(controller.busy, isFalse);
    });
  }

  test('catalog-only options cannot invoke a backend', () async {
    await controller.refresh();
    expect(languageInstallers.keys,
        unorderedEquals([LanguageId.python, LanguageId.cpp]));
    for (final option in languageCatalog) {
      if (!languageInstallers.containsKey(option.id)) {
        await controller.install(option.id);
      }
    }
    expect(runtime.calls, isEmpty);
  });

  test('success without a runtime is a failure', () async {
    await controller.refresh();
    final operation = controller.install(LanguageId.python);
    runtime.result.complete(_success);
    await operation;
    expect(controller.stateOf(LanguageId.python), LanguageInstallState.failed);
    expect(controller.detailOf(LanguageId.python),
        contains('runtime was not found'));
  });

  test('channel timeout is terminal but blocks retry until native settles',
      () async {
    await controller.refresh();
    final operation = controller.install(LanguageId.python);
    final pending = Completer<void>();
    runtime.result.complete(PackageResult(
        success: false,
        output: '',
        error: 'Install timed out',
        pendingNativeInstall: pending.future));
    await Future<void>.delayed(Duration.zero);
    expect(
        controller.stateOf(LanguageId.python), LanguageInstallState.timedOut);
    await controller.install(LanguageId.python);
    expect(runtime.calls, [LanguageInstaller.python]);
    pending.complete();
    await operation;
    expect(controller.busy, isFalse);
    expect(runtime.calls, [LanguageInstaller.python]);
    runtime.result = Completer<PackageResult>();
    final retry = controller.install(LanguageId.python);
    runtime.hasPython = true;
    runtime.result.complete(_success);
    await retry;
    expect(runtime.calls, [LanguageInstaller.python, LanguageInstaller.python]);
    expect(
        controller.stateOf(LanguageId.python), LanguageInstallState.installed);
  });

  testWidgets('installation survives screen remount at 360px and 2x text',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final showLanguages = ValueNotifier(true);
    addTearDown(showLanguages.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          languageInstallControllerProvider.overrideWithValue(controller),
        ],
        child: MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(2),
            ),
            child: ValueListenableBuilder<bool>(
              valueListenable: showLanguages,
              builder: (context, visible, _) => visible
                  ? const LanguageManagerScreen()
                  : const Scaffold(body: Text('Editor')),
            ),
          ),
        ),
      ),
    );
    var phase = 'initial layout';
    try {
      await tester.pumpAndSettle();
      expect(runtime.calls, isEmpty);
      phase = 'tap Install';
      final install = find.text('Install').first;
      await tester.ensureVisible(install);
      await tester.tap(install);
      await tester.pump();
      expect(find.text('Installing…'), findsOneWidget);
      phase = 'unmount';
      showLanguages.value = false;
      await tester.pump();
      expect(find.byType(LanguageManagerScreen), findsNothing);
      expect(controller.stateOf(LanguageId.python),
          LanguageInstallState.installing);
      expect(runtime.result.isCompleted, isFalse);
      phase = 'remount';
      showLanguages.value = true;
      await tester.pump();
      expect(find.text('Installing…'), findsOneWidget);
      expect(runtime.calls, [LanguageInstaller.python]);
      phase = 'settle failure';
      runtime.result.complete(const PackageResult(
          success: false,
          output: '',
          error:
              'The package could not be verified. Check runtime status and try again.'));
      await tester.pumpAndSettle();
      expect(find.text('Failed'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      phase = 'scroll catalog';
      await tester.scrollUntilVisible(
        find.text('JavaScript (Node.js)'),
        260,
        scrollable: find.descendant(
          of: find.byType(LanguageManagerScreen),
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.text('Option — installer not available yet'), findsWidgets);
      expect(tester.takeException(), isNull);
    } catch (error) {
      print('Actual Language Manager widget test error in $phase: $error');
      rethrow;
    }
  });
}
