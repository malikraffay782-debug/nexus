import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:flutter/scheduler.dart';

import '../application/projects_providers.dart';
import '../data/bundle_service.dart';
import '../domain/project.dart';
import 'bundle_import_sheet.dart';

class ProjectsScreen extends ConsumerStatefulWidget {
  const ProjectsScreen({super.key});

  @override
  ConsumerState<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends ConsumerState<ProjectsScreen> {
  /// True while the import sheet opened by an open-with intent is up, so a
  /// take + push double delivery can never stack two sheets.
  bool _sheetShowing = false;

  @override
  void initState() {
    super.initState();
    // P4: a .nexusbundle VIEW intent is delivered here (push) or pulled on
    // first frame (cold start). Either way it only PREFILLS the import
    // sheet — never imports, never installs, never runs.
    setBundleOpenHandler(_onBundleOpen);
    SchedulerBinding.instance.addPostFrameCallback((_) => _pullPending());
  }

  @override
  void dispose() {
    kBundleOpenChannel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> _pullPending() async {
    final pending = await takeBundleOpenPending();
    if (pending == null || !mounted) return;
    await _openImportSheet(pending.path);
  }

  void _onBundleOpen(BundleOpenPending pending) {
    _openImportSheet(pending.path);
  }

  Future<void> _openImportSheet(String path) async {
    if (_sheetShowing || !mounted) return;
    _sheetShowing = true;
    try {
      await showBundleImportSheet(context, initialPath: path);
    } finally {
      _sheetShowing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final projects = ref.watch(projectsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Projects'),
        actions: [
          IconButton(
            tooltip: 'Import bundle',
            icon: const Icon(Icons.file_download_outlined),
            onPressed: () => showBundleImportSheet(context),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.go('/create'),
        icon: const Icon(Icons.add),
        label: const Text('New'),
      ),
      body: projects.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Could not load projects\n$e',
                    textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () =>
                      ref.read(projectsProvider.notifier).refresh(),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (items) {
          if (items.isEmpty) return const _EmptyState();
          return RefreshIndicator(
            onRefresh: () => ref.read(projectsProvider.notifier).refresh(),
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, i) => _ProjectTile(project: items[i]),
            ),
          );
        },
      ),
    );
  }
}

class _ProjectTile extends ConsumerWidget {
  const _ProjectTile({required this.project});

  final Project project;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isGame = project.type == ProjectType.game;
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          child: Icon(isGame ? Icons.sports_esports : Icons.phone_android),
        ),
        title: Text(project.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text('${project.type.label} · ${_fmt(project.createdAt)}'),
        onTap: () => context.push('/workspace/${project.id}'),
        trailing: PopupMenuButton<String>(
          onSelected: (v) {
            if (v == 'open') context.push('/workspace/${project.id}');
            if (v == 'delete') _confirmDelete(context, ref);
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'open', child: Text('Open')),
            PopupMenuItem(value: 'delete', child: Text('Delete')),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete project?'),
        content: Text(
          '"${project.name}" and all of its files will be permanently deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(projectsProvider.notifier).delete(project.id);
    }
  }

  static String _fmt(DateTime d) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.folder_open,
                size: 64, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 16),
            Text('No projects yet',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            const Text('Create your first game or app.'),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => context.go('/create'),
              child: const Text('Create project'),
            ),
          ],
        ),
      ),
    );
  }
}
