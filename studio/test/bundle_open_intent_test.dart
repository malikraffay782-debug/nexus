import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/application/projects_providers.dart';
import 'package:nexus_studio/features/projects/data/bundle_service.dart';
import 'package:nexus_studio/features/projects/data/project_repository.dart';
import 'package:nexus_studio/features/projects/domain/project.dart';
import 'package:nexus_studio/features/projects/presentation/bundle_import_sheet.dart';
import 'package:nexus_studio/features/projects/presentation/projects_screen.dart';

/// P4 regression suite: a `.nexusbundle` VIEW intent must route into the
/// EXISTING import sheet as a prefill only — never auto-import, never
/// auto-install packages, never run code.

class FakeBundleService implements BundleService {
  final List<ImportBundleRequest> importArgs = [];
  final List<ImportBundleRequest> inspectArgs = [];
  int importCalls = 0;
  int inspectCalls = 0;
  int exportCalls = 0;

  @override
  Future<BundleOperationResult> exportBundle(
      ExportBundleRequest request) async {
    exportCalls++;
    return const BundleOperationResult(ok: true, issues: []);
  }

  @override
  Future<BundleOperationResult> importBundle(
      ImportBundleRequest request) async {
    importCalls++;
    importArgs.add(request);
    return const BundleOperationResult(ok: true, issues: []);
  }

  @override
  Future<BundleOperationResult> inspectBundle(
      ImportBundleRequest request) async {
    inspectCalls++;
    inspectArgs.add(request);
    return const BundleOperationResult(ok: true, issues: []);
  }
}

class FakeProjectsController extends ProjectsController {
  @override
  Future<List<Project>> build() async => const [];

  /// Avoids ProjectRepository._root -> EmbeddedRuntime (platform call +
  /// 5s timer) inside the widget-test fake async zone.
  @override
  Future<void> refresh() async {
    state = const AsyncData([]);
  }
}

class FakeProjectRepository extends ProjectRepository {
  FakeProjectRepository(this.rootPathValue);
  final String rootPathValue;

  @override
  Future<String> rootPath() async => rootPathValue;
}

/// Records every method call that reaches the real platform channel, and
/// answers `takePendingBundle` from [takeResult].
class ChannelProbe {
  ChannelProbe(this.takeResult);
  final Map<Object?, Object?>? takeResult;
  final List<String> methods = [];

  Future<Object?> handle(MethodCall call) async {
    methods.add(call.method);
    if (call.method == kMethodTakePendingBundleOpen) return takeResult;
    return null;
  }

  bool get onlyTookPending =>
      methods.every((m) => m == kMethodTakePendingBundleOpen);
}

Widget _host({
  required Widget child,
  required FakeBundleService bundle,
  required String root,
}) {
  return ProviderScope(
    overrides: [
      bundleServiceProvider.overrideWithValue(bundle),
      projectsProvider.overrideWith(() => FakeProjectsController()),
      projectRepositoryProvider.overrideWithValue(FakeProjectRepository(root)),
      projectsRootPathProvider.overrideWith((ref) async => root),
    ],
    child: MaterialApp(
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ChannelProbe probe;

  Future<void> mockChannel(WidgetTester tester, ChannelProbe p) async {
    probe = p;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      kBundleOpenChannel,
      p.handle,
    );
  }

  /// Simulates the native `onBundleOpen` push.
  Future<void> pushBundleOpen(WidgetTester tester, String path) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      kBundleChannelName,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(kEventBundleOpen, <String, Object?>{
          'path': path,
          'name': 'demo.nexusbundle',
        }),
      ),
      (ByteData? _) {},
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets('cold start: pending path prefills the sheet, nothing runs',
      (tester) async {
    await mockChannel(
      tester,
      ChannelProbe(<Object?, Object?>{
        'path': '/cache/bundle_open/demo.nexusbundle',
        'name': 'demo.nexusbundle',
      }),
    );
    final bundle = FakeBundleService();

    await tester.pumpWidget(
      _host(
        child: const ProjectsScreen(),
        bundle: bundle,
        root: '/tmp/projects',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // The import sheet is up, prefilled with the intent path.
    expect(find.byType(BundleImportSheet), findsOneWidget);
    final field = tester.widget<TextFormField>(find.byType(TextFormField));
    expect(field.controller?.text, '/cache/bundle_open/demo.nexusbundle');

    // Regression: showing the sheet must not run ANY operation.
    expect(bundle.importCalls, 0);
    expect(bundle.inspectCalls, 0);
    expect(bundle.exportCalls, 0);
    expect(find.byKey(const Key('import-install-packages')), findsNothing);
    expect(probe.onlyTookPending, isTrue,
        reason: 'channel may only be used to take the pending path');
  });

  testWidgets('after open-with, pressing Import runs the normal flow',
      (tester) async {
    await mockChannel(
      tester,
      ChannelProbe(<Object?, Object?>{
        'path': '/cache/bundle_open/demo.nexusbundle',
      }),
    );
    final bundle = FakeBundleService();

    await tester.pumpWidget(
      _host(
        child: const ProjectsScreen(),
        bundle: bundle,
        root: '/tmp/projects',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(BundleImportSheet), findsOneWidget);

    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(bundle.importCalls, 1);
    expect(bundle.importArgs.single.zipPath,
        '/cache/bundle_open/demo.nexusbundle');
    // Import success shows the standard "nothing ran automatically" copy.
    expect(
        find.text('No packages were installed automatically.'), findsOneWidget);
    expect(find.text('No code was run automatically.'), findsOneWidget);
  });

  testWidgets('validator accepts .nexusbundle and .zip, rejects others',
      (tester) async {
    await mockChannel(tester, ChannelProbe(null));
    final bundle = FakeBundleService();

    await tester.pumpWidget(
      _host(
        child: const ProjectsScreen(),
        bundle: bundle,
        root: '/tmp/projects',
      ),
    );
    await tester.pump();

    // Open the sheet via the in-app button (no intent involved).
    await tester.tap(find.byTooltip('Import bundle'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(BundleImportSheet), findsOneWidget);

    final field = find.byType(TextFormField);

    await tester.enterText(field, '/tmp/evil.txt');
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pump();
    expect(
        find.text('Path must point to a .zip or .nexusbundle'), findsOneWidget);
    expect(bundle.importCalls, 0, reason: 'invalid path must not import');

    await tester.enterText(field, '/tmp/demo.nexusbundle');
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
        find.text('Path must point to a .zip or .nexusbundle'), findsNothing);
    expect(bundle.importCalls, 1);
  });

  testWidgets('native push event opens the prefilled sheet', (tester) async {
    await mockChannel(tester, ChannelProbe(null));
    final bundle = FakeBundleService();

    await tester.pumpWidget(
      _host(
        child: const ProjectsScreen(),
        bundle: bundle,
        root: '/tmp/projects',
      ),
    );
    await tester.pump();

    expect(find.byType(BundleImportSheet), findsNothing);

    await pushBundleOpen(tester, '/cache/bundle_open/from-push.nexusbundle');

    expect(find.byType(BundleImportSheet), findsOneWidget);
    final field = tester.widget<TextFormField>(find.byType(TextFormField));
    expect(field.controller?.text, '/cache/bundle_open/from-push.nexusbundle');
    expect(bundle.importCalls, 0);
    expect(bundle.inspectCalls, 0);
  });

  testWidgets('no pending path and no push -> no sheet appears',
      (tester) async {
    await mockChannel(tester, ChannelProbe(null));
    final bundle = FakeBundleService();

    await tester.pumpWidget(
      _host(
        child: const ProjectsScreen(),
        bundle: bundle,
        root: '/tmp/projects',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byType(BundleImportSheet), findsNothing);
    expect(bundle.importCalls, 0);
    expect(probe.methods, [kMethodTakePendingBundleOpen]);
  });

  testWidgets('take + push double delivery opens exactly one sheet',
      (tester) async {
    await mockChannel(
      tester,
      ChannelProbe(<Object?, Object?>{
        'path': '/cache/bundle_open/demo.nexusbundle',
      }),
    );
    final bundle = FakeBundleService();

    await tester.pumpWidget(
      _host(
        child: const ProjectsScreen(),
        bundle: bundle,
        root: '/tmp/projects',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // Same path arrives again as a push while the sheet is already up.
    await pushBundleOpen(tester, '/cache/bundle_open/demo.nexusbundle');

    expect(find.byType(BundleImportSheet), findsOneWidget);
    expect(bundle.importCalls, 0);
    expect(bundle.inspectCalls, 0);
  });

  testWidgets('sheet opened from the in-app button never auto-imports',
      (tester) async {
    await mockChannel(tester, ChannelProbe(null));
    final bundle = FakeBundleService();

    await tester.pumpWidget(
      _host(
        child: const ProjectsScreen(),
        bundle: bundle,
        root: '/tmp/projects',
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Import bundle'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byType(BundleImportSheet), findsOneWidget);
    expect(bundle.importCalls, 0);
    expect(bundle.inspectCalls, 0);
    expect(find.byKey(const Key('import-install-packages')), findsNothing);
  });
}
