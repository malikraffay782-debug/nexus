import 'package:nexus_studio/services/embedded_runtime.dart';
import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../projects/application/projects_providers.dart';
import '../../projects/data/project_exporter.dart';
import '../../projects/domain/project.dart';
import '../widgets/run_guard.dart';
import '../widgets/file_tree_panel.dart';
import '../run/run_gateway.dart';
import '../run/run_session.dart';
import '../run/run_session_controller.dart';
import '../scene/scene_code_bridge.dart';
import '../files/workspace_files_provider.dart';
import '../widgets/workspace_code_tab.dart';
import '../widgets/workspace_output_tab.dart';
import '../widgets/workspace_scene_tab.dart';
import '../widgets/bridge_diagnostics.dart';
import 'package:nexus_studio/features/workspace/widgets/project_settings_sheet.dart';
import 'package:nexus_studio/features/workspace/widgets/workspace_terminal_tab.dart';
import 'package:nexus_studio/features/projects/presentation/bundle_export_sheet.dart';

class WorkspaceScreen extends ConsumerStatefulWidget {
  const WorkspaceScreen({super.key, required this.projectId});

  final String projectId;

  @override
  ConsumerState<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends ConsumerState<WorkspaceScreen> {
  ProviderSubscription<AsyncValue<Project?>>? _sub;
  bool _left = false;

  @override
  void initState() {
    super.initState();
    _sub = ref.listenManual<AsyncValue<Project?>>(
      projectByIdProvider(widget.projectId),
      (prev, next) {
        next.whenData((project) {
          if (project == null && mounted && !_left) {
            _left = true;
            context.go('/projects');
          }
        });
      },
    );
  }

  @override
  void dispose() {
    _sub?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(projectByIdProvider(widget.projectId));
    return async.when(
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (e, _) => Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('$e', textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => context.go('/projects'),
                  child: const Text('Back to projects'),
                ),
              ],
            ),
          ),
        ),
      ),
      data: (project) {
        if (project == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Project')),
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('This project no longer exists.'),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => context.go('/projects'),
                      child: const Text('Back to projects'),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        return _WorkspaceView(project: project);
      },
    );
  }
}

class _WorkspaceView extends ConsumerStatefulWidget {
  const _WorkspaceView({required this.project});

  final Project project;

  @override
  ConsumerState<_WorkspaceView> createState() => _WorkspaceViewState();
}

class _WorkspaceViewState extends ConsumerState<_WorkspaceView> {
  late final RunSessionController _runCtrl;
  late final SceneBridgeController _sceneBridge;

  /// Single consumer of [SceneBridgeController.drainToolResults]: attached
  /// here for the whole workspace lifetime (not the Output tab page), so
  /// results are drained even while another tab is visible — event-driven
  /// via the bridge's notifications, never polled on a timer.
  late final BridgeDiagnosticsStore _bridgeDiag;
  StreamSubscription<RuntimeOutputChunk>? _outputSub;
  Timer? _bridgeDebounce;

  /// Stdout not yet handed to the bridge. Only NEW text is ever fed — the
  /// old design re-fed a front-trimmed 64 KB buffer through a length
  /// cursor, which misaligned after the trim, dropped every command past
  /// 64 KB, and re-parsed the whole run at finish.
  final StringBuffer _bridgePending = StringBuffer();
  TabController? _tabCtrl;
  bool _sceneDirty = false;

  bool get _isGame => widget.project.type == ProjectType.game;

  /// Package installer → per-project record (design: runnable-bundle §5).
  /// Reloads the project first so back-to-back installs never overwrite
  /// each other's additions; recording is best-effort — the install itself
  /// has already succeeded when this runs.
  Future<void> _recordInstalledPackage(String packageName) async {
    final repo = ref.read(projectRepositoryProvider);
    try {
      final fresh = await repo.getById(widget.project.id);
      if (fresh == null) return;
      final packages = List<String>.from(fresh.settings.packages);
      if (!packages.contains(packageName)) packages.add(packageName);
      await repo.updateProjectSettings(
        fresh,
        fresh.settings.copyWith(packages: packages),
      );
    } catch (_) {
      // Best-effort bookkeeping — never surface over a successful install.
    }
  }

  @override
  void initState() {
    super.initState();
    _runCtrl = RunSessionController(const DefaultRunGateway());
    _sceneBridge = SceneBridgeController();
    _bridgeDiag = BridgeDiagnosticsStore()..attach(_sceneBridge);
    _runCtrl.addListener(_onRunForBridge);
    _outputSub = EmbeddedRuntime.outputStream.listen(
      (chunk) {
        if (chunk.isStderr || chunk.chunk.isEmpty) return;
        // The output stream is the single source of truth for bridge
        // commands — terminal and install output share it, so there is no
        // finish-time catch-up pass to reconcile against.
        _bridgePending.write(chunk.chunk);
        _bridgeDebounce ??= Timer(const Duration(milliseconds: 64), () {
          _bridgeDebounce = null;
          if (!mounted) return;
          _flushBridgePending();
        });
      },
      onError: (_) {},
    );
  }

  @override
  void dispose() {
    _bridgeDebounce?.cancel();
    _bridgeDebounce = null;
    _outputSub?.cancel();
    _runCtrl.removeListener(_onRunForBridge);
    // Detach the diagnostics consumer before the bridge goes away.
    _bridgeDiag.dispose();
    _sceneBridge.dispose();
    _runCtrl.detach();
    _runCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _WorkspaceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project.path == widget.project.path) return;
    // This State survives an in-place /workspace/:id change: drop every
    // buffered byte and queued bridge line of the outgoing project so
    // legacy `@nexus:` lines can never drain into the incoming scene.
    // (Tool requests are epoch-tagged and flush as stale_epoch instead.)
    _bridgeDebounce?.cancel();
    _bridgeDebounce = null;
    _bridgePending.clear();
    _sceneBridge.resetOutputCursor();
    _bridgeDiag.clear();
  }

  Future<void> _exportProject(Project project) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final count = await ProjectExporter.exportAndShare(project);
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Share sheet opened ($count files zipped)')),
      );
    } on ProjectExportException catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  void _flushBridgePending() {
    if (_bridgePending.isEmpty) return;
    final text = _bridgePending.toString();
    _bridgePending.clear();
    _sceneBridge.ingestOutput(text);
  }

  void _onRunForBridge() {
    final s = _runCtrl.state;
    if (s.phase == RunPhase.starting) {
      // New run: drop anything queued from the previous one so a stale
      // partial line can never complete against this run's output. The
      // diagnostics section resets with it (safe cleanup on run reset).
      _bridgeDebounce?.cancel();
      _bridgeDebounce = null;
      _bridgePending.clear();
      _sceneBridge.resetOutputCursor();
      _bridgeDiag.clear();
      return;
    }
    if (s.phase == RunPhase.finished ||
        s.phase == RunPhase.failed ||
        s.phase == RunPhase.cancelled) {
      // Flush whatever is still queued so the final commands run now
      // instead of waiting for another debounce tick. No full-buffer
      // re-ingest: the stream already delivered every chunk.
      _flushBridgePending();
    }
  }

  Future<void> _run() async {
    if (_runCtrl.state.phase.isBusy) return;

    final files =
        ref.read(workspaceFilesControllerProvider(widget.project.path));
    final proceed = await confirmRunWithUnsavedChanges(context, files);
    if (!proceed || !mounted) return;
    if (_runCtrl.state.phase.isBusy) return;

    _tabCtrl?.animateTo(2);
    final settings = widget.project.settings;
    await _runCtrl.run(
      widget.project.id,
      timeoutSec: 60,
      language: settings.activeLanguage,
      entryPoint: settings.entryFor(settings.activeLanguage),
    );
  }

  @override
  Widget build(BuildContext context) {
    final project = widget.project;
    final files = ref.watch(workspaceFilesControllerProvider(project.path));
    final tabs = <({String label, IconData icon, String hint})>[
      _isGame
          ? (
              label: 'Scene',
              icon: Icons.landscape,
              hint: 'Scene editor goes here'
            )
          : (
              label: 'Screens',
              icon: Icons.view_quilt,
              hint: 'Screen designer goes here'
            ),
      (label: 'Code', icon: Icons.code, hint: 'Code editor goes here'),
      (label: 'Output', icon: Icons.article_outlined, hint: 'Live run output'),
      (label: 'Terminal', icon: Icons.terminal, hint: 'proot shell'),
      (
        label: 'Assets',
        icon: Icons.image_outlined,
        hint: 'Asset manager goes here'
      ),
    ];

    final hasUnsaved = files.dirty || _sceneDirty;
    return PopScope(
      canPop: !hasUnsaved,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (!files.dirty && !_sceneDirty) return;
        final discard = await confirmDiscardChanges(context);
        if (discard && context.mounted) {
          if (files.dirty) files.closeFile();
          _sceneDirty = false;
          if (context.mounted) context.pop();
        }
      },
      child: DefaultTabController(
        length: tabs.length,
        animationDuration: Duration.zero,
        child: Builder(
          builder: (tabCtx) {
            _tabCtrl = DefaultTabController.maybeOf(tabCtx);
            return Scaffold(
              resizeToAvoidBottomInset: true,
              appBar: AppBar(
                title: Text(project.name, overflow: TextOverflow.ellipsis),
                actions: [
                  IconButton(
                    tooltip: 'Export bundle',
                    icon: const Icon(Icons.archive_outlined),
                    onPressed: () =>
                        showBundleExportSheet(context, project: project),
                  ),
                  IconButton(
                    tooltip: 'Export project (zip)',
                    icon: const Icon(Icons.ios_share),
                    onPressed: () => _exportProject(project),
                  ),
                  IconButton(
                    tooltip: 'Project settings',
                    icon: const Icon(Icons.tune),
                    onPressed: () async {
                      final saved = await showProjectSettingsSheet(
                        context,
                        project: project,
                      );
                      if (saved && context.mounted) {
                        ref.invalidate(projectByIdProvider(project.id));
                      }
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: ListenableBuilder(
                      listenable: _runCtrl,
                      builder: (context, _) {
                        final runState = _runCtrl.state;
                        final busy = runState.phase.isBusy;
                        if (runState.phase == RunPhase.running ||
                            runState.phase == RunPhase.starting) {
                          return FilledButton.tonalIcon(
                            onPressed: () => _runCtrl.stop(),
                            icon: const Icon(Icons.stop),
                            label: const Text('Stop'),
                          );
                        }
                        return FilledButton.icon(
                          onPressed: busy ? null : _run,
                          icon: busy
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.play_arrow),
                          label: Text(busy ? 'Running…' : 'Run'),
                        );
                      },
                    ),
                  ),
                ],
                bottom: TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [for (final t in tabs) Tab(text: t.label)],
                ),
              ),
              body: TabBarView(
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (final t in tabs)
                    if (t.label == 'Code')
                      WorkspaceCodeTab(controller: files)
                    else if (t.label == 'Output')
                      ListenableBuilder(
                        listenable: _runCtrl,
                        builder: (context, _) => WorkspaceOutputTab(
                          state: _runCtrl.state,
                          diagnostics: _bridgeDiag,
                          onStop: () => _runCtrl.stop(),
                          onClear: () {
                            if (!_runCtrl.state.phase.isBusy) {
                              _runCtrl.clear();
                              _bridgeDiag.clear();
                            }
                          },
                        ),
                      )
                    else if (t.label == 'Terminal')
                      WorkspaceTerminalTab(
                        key: ValueKey('term-${project.path}'),
                        onPackageInstalled: _recordInstalledPackage,
                      )
                    else if (t.label == 'Scene')
                      WorkspaceSceneTab(
                        key: ValueKey('scene-${project.path}'),
                        projectPath: project.path,
                        bridge: _sceneBridge,
                        diagnostics: _bridgeDiag,
                        initialRenderMode: project.settings.renderMode,
                        onDirtyChanged: (dirty) {
                          if (_sceneDirty == dirty) return;
                          setState(() => _sceneDirty = dirty);
                        },
                      )
                    else
                      _Placeholder(icon: t.icon, title: t.label, hint: t.hint),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({
    required this.icon,
    required this.title,
    required this.hint,
  });

  final IconData icon;
  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 56, color: scheme.outline),
          const SizedBox(height: 12),
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(hint, style: TextStyle(color: scheme.outline)),
        ],
      ),
    );
  }
}
