import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/features/projects/application/projects_providers.dart';
import 'package:nexus_studio/features/projects/data/bundle_service.dart';
import 'package:nexus_studio/features/projects/data/project_repository.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';
import 'package:nexus_studio/features/projects/domain/project.dart';
import 'package:nexus_studio/features/projects/domain/project_settings.dart';
import 'package:nexus_studio/features/projects/presentation/bundle_export_sheet.dart';
import 'package:nexus_studio/features/projects/presentation/bundle_import_sheet.dart';
import 'package:nexus_studio/features/projects/presentation/bundle_issue_list.dart';

class FakeBundleService implements BundleService {
  FakeBundleService({this.exportResult, this.importResult, this.inspectResult});

  final BundleOperationResult? exportResult;
  final BundleOperationResult? importResult;
  Completer<BundleOperationResult>? pendingExport;
  Completer<BundleOperationResult>? pendingImport;
  final List<ExportBundleRequest> exportArgs = [];
  final List<ImportBundleRequest> importArgs = [];
  final List<ImportBundleRequest> inspectArgs = [];
  int exportCalls = 0;
  int importCalls = 0;
  int inspectCalls = 0;

  /// Returned by [inspectBundle]; defaults to a bare successful dry run.
  BundleOperationResult? inspectResult;

  /// Consumed FIFO before [importResult] — lets a test fail the first
  /// attempt (destination conflict) and succeed on the retry.
  final List<BundleOperationResult> importQueue = [];

  void completeExport(BundleOperationResult r) => pendingExport?.complete(r);
  void completeImport(BundleOperationResult r) => pendingImport?.complete(r);

  @override
  Future<BundleOperationResult> exportBundle(ExportBundleRequest request) {
    exportCalls++;
    exportArgs.add(request);
    if (pendingExport != null) return pendingExport!.future;
    return Future.value(
      exportResult ?? const BundleOperationResult(ok: true, issues: []),
    );
  }

  @override
  Future<BundleOperationResult> importBundle(ImportBundleRequest request) {
    importCalls++;
    importArgs.add(request);
    if (pendingImport != null) return pendingImport!.future;
    if (importQueue.isNotEmpty) {
      return Future.value(importQueue.removeAt(0));
    }
    return Future.value(
      importResult ?? const BundleOperationResult(ok: true, issues: []),
    );
  }

  @override
  Future<BundleOperationResult> inspectBundle(ImportBundleRequest request) {
    inspectCalls++;
    inspectArgs.add(request);
    return Future.value(
      inspectResult ?? const BundleOperationResult(ok: true, issues: []),
    );
  }
}

class FakeProjectsController extends ProjectsController {
  bool refreshed = false;

  @override
  Future<List<Project>> build() async => const [];

  @override
  Future<void> refresh() async {
    refreshed = true;
    state = const AsyncData([]);
  }
}

class FakeProjectRepository extends ProjectRepository {
  FakeProjectRepository(this.rootPathValue);
  final String rootPathValue;

  @override
  Future<String> rootPath() async => rootPathValue;
}

Project _project() => Project(
      id: 'test1',
      name: 'Test Project',
      type: ProjectType.app,
      createdAt: DateTime(2024, 1, 1),
      path: '/tmp/test1',
      settings: const ProjectSettings(),
    );

Widget _host({
  required Widget child,
  required FakeBundleService bundle,
  required FakeProjectsController projects,
  required String root,
  double textScale = 1.0,
  double width = 360,
}) {
  return ProviderScope(
    overrides: [
      bundleServiceProvider.overrideWithValue(bundle),
      projectsProvider.overrideWith(() => projects),
      projectRepositoryProvider.overrideWithValue(FakeProjectRepository(root)),
      projectsRootPathProvider.overrideWith((ref) async => root),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 800),
            textScaler: TextScaler.linear(textScale),
          ),
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  );
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('bundle_widget_');
  });

  tearDown(() {
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('issue list does not overflow at 360px and text scale 2.0',
      (tester) async {
    final longPath = 'a/very/long/path/that/should/wrap/and/ellipsize/'
        'properly/number_${'p' * 120}/with/more/segments/to/force/'
        'wrapping_${'x' * 120}.py';
    final longMessage = 'This is a very long message describing the issue in '
        'great detail so that it must wrap and ellipsize without overflowing the '
        'bounds of the available width at high text scale factors ${'y' * 200}';
    final issues = List.generate(
      60,
      (i) => BundleImportIssue(
        code: i.isEven
            ? BundleImportIssueCode.manifestMissing
            : BundleImportIssueCode.ioError,
        path: longPath,
        message: longMessage,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(2.0),
            ),
            child: SizedBox(
              width: 360,
              child: SingleChildScrollView(
                child: BundleIssueList(issues: issues),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('manifestMissing'), findsWidgets);
    expect(find.text('ioError'), findsWidgets);
    expect(find.text('and 10 more issues'), findsOneWidget);
  });

  testWidgets('import success shows summary and refreshes list',
      (tester) async {
    final bundle = FakeBundleService(
      importResult: const BundleOperationResult(
        ok: true,
        issues: [],
        projectId: 'imported1',
        skippedSymlinks: 2,
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/bundle.zip',
    );
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pumpAndSettle();

    expect(bundle.importCalls, 1);
    expect(projects.refreshed, isTrue);
    expect(find.text('Bundle imported'), findsOneWidget);
    expect(
        find.text('No packages were installed automatically.'), findsOneWidget);
    expect(find.text('No code was run automatically.'), findsOneWidget);
    expect(find.text('Project: imported1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('busy state ignores a second tap', (tester) async {
    final bundle = FakeBundleService();
    bundle.pendingImport = Completer<BundleOperationResult>();
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/bundle.zip',
    );
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pump();

    expect(bundle.importCalls, 1);

    bundle.completeImport(const BundleOperationResult(ok: true, issues: []));
    await tester.pumpAndSettle();
    expect(find.text('Bundle imported'), findsOneWidget);
  });

  testWidgets('import failure shows issue list', (tester) async {
    final bundle = FakeBundleService(
      importResult: const BundleOperationResult(
        ok: false,
        issues: [
          BundleImportIssue(
            code: BundleImportIssueCode.manifestMissing,
            path: 'bundle.manifest.json',
            message: 'Manifest is missing from the archive',
          ),
        ],
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/bundle.zip',
    );
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pumpAndSettle();

    expect(bundle.importCalls, 1);
    expect(projects.refreshed, isFalse);
    expect(find.text('Import failed'), findsOneWidget);
    expect(find.byType(BundleIssueList), findsOneWidget);
    expect(find.text('manifestMissing'), findsWidgets);
    expect(find.text('Manifest is missing from the archive'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('export failure shows issue list', (tester) async {
    final bundle = FakeBundleService(
      exportResult: const BundleOperationResult(
        ok: false,
        issues: [
          BundleImportIssue(
            code: BundleImportIssueCode.ioError,
            path: '',
            message: 'Export failed on the device',
          ),
        ],
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: BundleExportSheet(project: _project()),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    await tester.tap(find.widgetWithText(FilledButton, 'Export bundle'));
    await tester.pumpAndSettle();

    expect(bundle.exportCalls, 1);
    expect(find.text('Export failed'), findsOneWidget);
    expect(find.byType(BundleIssueList), findsOneWidget);
    expect(find.text('Export failed on the device'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('export success shows summary with no auto-run note',
      (tester) async {
    final bundle = FakeBundleService(
      exportResult: const BundleOperationResult(
        ok: true,
        issues: [],
        outputPath: '/root/my-bundle.zip',
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: BundleExportSheet(project: _project()),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    await tester.tap(find.widgetWithText(FilledButton, 'Export bundle'));
    await tester.pumpAndSettle();

    expect(bundle.exportCalls, 1);
    expect(find.text('Bundle exported'), findsOneWidget);
    expect(find.textContaining('/root/my-bundle.zip'), findsWidgets);
    expect(find.text('No code was run automatically.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('export prefills packages from project settings', (tester) async {
    final bundle = FakeBundleService();
    final projects = FakeProjectsController();
    final project = Project(
      id: 'test1',
      name: 'Test Project',
      type: ProjectType.app,
      createdAt: DateTime(2024, 1, 1),
      path: '/tmp/test1',
      settings: const ProjectSettings(packages: ['requests', 'numpy']),
    );

    await tester.pumpWidget(_host(
      child: BundleExportSheet(project: project),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    final seeded = tester
        .widgetList<TextFormField>(find.byType(TextFormField))
        .where((f) => f.controller?.text == 'requests, numpy');
    expect(
      seeded,
      hasLength(1),
      reason: 'the persisted requirement list seeds the export form',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('export defaults to a .nexusbundle output name', (tester) async {
    final bundle = FakeBundleService();
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: BundleExportSheet(project: _project()),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    // material_ui's TextFormField exposes `controller` but not `decoration`,
    // so target the field by its visible label.
    final nameField = find.ancestor(
      of: find.text('Output file name'),
      matching: find.byType(TextFormField),
    );
    expect(
      tester.widget<TextFormField>(nameField).controller?.text,
      'test1-bundle.nexusbundle',
      reason: 'the aligned extension is the default so open-with can route it',
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Export bundle'));
    await tester.pumpAndSettle();

    expect(bundle.exportCalls, 1);
    final out = bundle.exportArgs.single.outputPath;
    expect(out, endsWith('.nexusbundle'));
    expect(out, startsWith(tempDir.path));
    expect(tester.takeException(), isNull);
  });

  testWidgets('export filename accepts .nexusbundle and .zip, rejects others',
      (tester) async {
    final bundle = FakeBundleService();
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: BundleExportSheet(project: _project()),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    // material_ui's TextFormField exposes `controller` but not `decoration`,
    // so target the field by its visible label.
    final nameField = find.ancestor(
      of: find.text('Output file name'),
      matching: find.byType(TextFormField),
    );

    await tester.enterText(nameField, 'bundle.txt');
    await tester.tap(find.widgetWithText(FilledButton, 'Export bundle'));
    await tester.pump();
    expect(find.text('Use a .nexusbundle or .zip file name'), findsOneWidget);
    expect(bundle.exportCalls, 0, reason: 'invalid extension must not export');

    await tester.enterText(nameField, 'bundle.zip');
    await tester.tap(find.widgetWithText(FilledButton, 'Export bundle'));
    await tester.pumpAndSettle();
    expect(bundle.exportCalls, 1, reason: 'legacy .zip names keep working');
    expect(bundle.exportArgs.single.outputPath, endsWith('bundle.zip'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('import offers package install when the bundle requires packages',
      (tester) async {
    final bundle = FakeBundleService(
      importResult: const BundleOperationResult(
        ok: true,
        issues: [],
        projectId: 'imported1',
        packageCount: 2,
        language: 'python',
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/bundle.zip',
    );
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pumpAndSettle();

    expect(find.text('This bundle requires 2 package(s).'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('import-install-packages')));
    await tester.pumpAndSettle();

    expect(
      find.widgetWithText(FilledButton, 'Install'),
      findsOneWidget,
      reason: 'the package installer sheet opens for the import',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'success view lists package names and prefills the installer '
      '(still manual)', (tester) async {
    final bundle = FakeBundleService(
      importResult: const BundleOperationResult(
        ok: true,
        issues: [],
        projectId: 'imported1',
        packageCount: 2,
        packageNames: ['numpy', 'requests'],
        language: 'python',
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));

    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/bundle.zip',
    );
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pumpAndSettle();

    // Names from the manifest are shown, not just the count.
    expect(find.text('This bundle requires 2 package(s).'), findsOneWidget);
    expect(find.text('Required: numpy, requests'), findsOneWidget);

    // Wire-up: the installer opens with the FIRST required package prefilled
    // and the full list displayed. Installing stays strictly manual — no
    // controller install happens until the user taps Install.
    await tester.tap(find.byKey(const ValueKey('import-install-packages')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('installer-required-packages')),
      findsOneWidget,
      reason: 'the sheet shows the manifest package list',
    );
    final input = tester.widget<TextField>(find.byType(TextField).last);
    expect((input.controller?.text ?? ''), 'numpy');
    expect(tester.takeException(), isNull);
  });

  const destinationConflict = BundleOperationResult(
    ok: false,
    issues: [
      BundleImportIssue(
        code: BundleImportIssueCode.destinationExists,
        path: 'demo_app',
        message: 'Destination project already exists',
      ),
    ],
  );

  Future<void> submitImport(WidgetTester tester) async {
    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/bundle.zip',
    );
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pumpAndSettle();
  }

  testWidgets('destination conflict offers keep / replace / copy choices',
      (tester) async {
    final bundle = FakeBundleService(importResult: destinationConflict);
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));
    await submitImport(tester);

    expect(find.text('Import failed'), findsOneWidget);
    expect(find.byKey(const Key('bundle-conflict-keep')), findsOneWidget);
    expect(find.byKey(const Key('bundle-conflict-replace')), findsOneWidget);
    expect(find.byKey(const Key('bundle-conflict-copy')), findsOneWidget);
    expect(find.text('Keep existing'), findsOneWidget);
    expect(find.text('Replace existing'), findsOneWidget);
    expect(find.text('Import as a copy'), findsOneWidget);
    // No choice for failures that are not destination conflicts.
    expect(projects.refreshed, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('generic failure does not offer conflict choices',
      (tester) async {
    final bundle = FakeBundleService(
      importResult: const BundleOperationResult(
        ok: false,
        issues: [
          BundleImportIssue(
            code: BundleImportIssueCode.manifestMissing,
            path: 'bundle.manifest.json',
            message: 'Manifest is missing from the archive',
          ),
        ],
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));
    await submitImport(tester);

    expect(find.text('Import failed'), findsOneWidget);
    expect(find.byKey(const Key('bundle-conflict-keep')), findsNothing);
    expect(find.byKey(const Key('bundle-conflict-replace')), findsNothing);
    expect(find.byKey(const Key('bundle-conflict-copy')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('import-as-a-copy retry sends rename and shows the new id',
      (tester) async {
    final bundle = FakeBundleService(importResult: destinationConflict);
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));
    await submitImport(tester);
    expect(bundle.importCalls, 1);
    expect(bundle.importArgs.last.onConflict, BundleConflictPolicy.fail);
    bundle.importQueue.add(const BundleOperationResult(
      ok: true,
      issues: [],
      outputPath: '/root/demo_app-1',
      projectId: 'demo_app-1',
      conflict: BundleConflictPolicy.rename,
    ));

    await tester.tap(find.byKey(const Key('bundle-conflict-copy')));
    await tester.pumpAndSettle();

    expect(bundle.importCalls, 2);
    expect(bundle.importArgs.last.onConflict, BundleConflictPolicy.rename);
    expect(projects.refreshed, isTrue);
    expect(find.text('Bundle imported as a copy'), findsOneWidget);
    expect(find.text('Project: demo_app-1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keep-existing retry reports the untouched project',
      (tester) async {
    final bundle = FakeBundleService(importResult: destinationConflict);
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));
    await submitImport(tester);
    bundle.importQueue.add(const BundleOperationResult(
      ok: true,
      issues: [],
      projectId: 'demo_app',
      conflict: BundleConflictPolicy.skip,
    ));

    await tester.tap(find.byKey(const Key('bundle-conflict-keep')));
    await tester.pumpAndSettle();

    expect(bundle.importCalls, 2);
    expect(bundle.importArgs.last.onConflict, BundleConflictPolicy.skip);
    expect(find.text('Existing project kept'), findsOneWidget);
    expect(
      find.text(
        'Nothing was imported — the existing project was left untouched.',
      ),
      findsOneWidget,
    );
    // The skip note replaces the import-specific notes.
    expect(
        find.text('No packages were installed automatically.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('replace retry reports the replacement', (tester) async {
    final bundle = FakeBundleService(importResult: destinationConflict);
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));
    await submitImport(tester);
    bundle.importQueue.add(const BundleOperationResult(
      ok: true,
      issues: [],
      outputPath: '/root/demo_app',
      projectId: 'demo_app',
      conflict: BundleConflictPolicy.overwrite,
    ));

    await tester.tap(find.byKey(const Key('bundle-conflict-replace')));
    await tester.pumpAndSettle();

    expect(bundle.importCalls, 2);
    expect(bundle.importArgs.last.onConflict, BundleConflictPolicy.overwrite);
    expect(find.text('Existing project replaced'), findsOneWidget);
    expect(find.text('The previous project was replaced.'), findsOneWidget);
    expect(find.text('Project: demo_app'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('preview shows a compact summary without importing',
      (tester) async {
    final bundle = FakeBundleService(
      inspectResult: const BundleOperationResult(
        ok: true,
        issues: [],
        projectId: 'demo_app',
        filesCount: 7,
        entryPoint: 'src/main.py',
        language: 'python',
        packageCount: 1,
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));
    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/bundle.zip',
    );
    await tester.tap(find.byKey(const Key('bundle-import-preview')));
    await tester.pumpAndSettle();

    expect(bundle.inspectCalls, 1);
    expect(bundle.inspectArgs.single.zipPath, '${tempDir.path}/bundle.zip');
    expect(bundle.inspectArgs.single.projectsRoot, tempDir.path);
    // Nothing was imported — the form is still up.
    expect(bundle.importCalls, 0);
    expect(projects.refreshed, isFalse);
    expect(find.text('Project: demo_app'), findsOneWidget);
    expect(find.text('Entry point: src/main.py'), findsOneWidget);
    expect(find.text('Language: python'), findsOneWidget);
    expect(find.text('Packages: 1'), findsOneWidget);
    expect(find.text('Files: 7'), findsOneWidget);
    expect(find.text('Nothing has been imported yet.'), findsOneWidget);
    expect(find.text('Bundle imported'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed preview shows problems and import still works',
      (tester) async {
    final bundle = FakeBundleService(
      inspectResult: const BundleOperationResult(
        ok: false,
        issues: [
          BundleImportIssue(
            code: BundleImportIssueCode.manifestMissing,
            path: 'bundle.manifest.json',
            message: 'Manifest is missing from the archive',
          ),
        ],
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));
    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/bundle.zip',
    );
    await tester.tap(find.byKey(const Key('bundle-import-preview')));
    await tester.pumpAndSettle();

    expect(bundle.inspectCalls, 1);
    expect(find.text('Preview found problems'), findsOneWidget);
    expect(find.text('Manifest is missing from the archive'), findsOneWidget);
    // A failed preview never hijacks the import result view.
    expect(find.text('Import failed'), findsNothing);
    expect(find.text('Bundle imported'), findsNothing);

    // The form is still fully usable: import succeeds after a bad preview.
    await tester.tap(find.byKey(const Key('bundle-import-action')));
    await tester.pumpAndSettle();
    expect(bundle.importCalls, 1);
    expect(find.text('Bundle imported'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('changing the path clears the stale preview', (tester) async {
    final bundle = FakeBundleService(
      inspectResult: const BundleOperationResult(
        ok: true,
        issues: [],
        projectId: 'demo_app',
        filesCount: 7,
      ),
    );
    final projects = FakeProjectsController();

    await tester.pumpWidget(_host(
      child: const BundleImportSheet(),
      bundle: bundle,
      projects: projects,
      root: tempDir.path,
    ));
    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/bundle.zip',
    );
    await tester.tap(find.byKey(const Key('bundle-import-preview')));
    await tester.pumpAndSettle();
    expect(find.text('Nothing has been imported yet.'), findsOneWidget);

    await tester.enterText(
      find.byType(TextFormField),
      '${tempDir.path}/other.zip',
    );
    await tester.pumpAndSettle();

    expect(find.text('Nothing has been imported yet.'), findsNothing);
    expect(find.text('Project: demo_app'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
