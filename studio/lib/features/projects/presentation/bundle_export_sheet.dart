import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexus_studio/core/languages/language_registry.dart';
import 'package:nexus_studio/features/projects/application/projects_providers.dart';
import 'package:nexus_studio/features/projects/data/bundle_service.dart';
import 'package:nexus_studio/features/projects/domain/project.dart';
import 'package:nexus_studio/features/projects/presentation/bundle_issue_list.dart';
import 'package:path/path.dart' as p;

/// Opens a bottom sheet to configure and run a runnable bundle export for
/// [project]. This is a separate surface from the existing "Export project
/// (zip)" share action and never auto-runs or auto-installs anything.
Future<void> showBundleExportSheet(
  BuildContext context, {
  required Project project,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => BundleExportSheet(project: project),
  );
}

class BundleExportSheet extends ConsumerStatefulWidget {
  const BundleExportSheet({super.key, required this.project});

  final Project project;

  @override
  ConsumerState<BundleExportSheet> createState() => _BundleExportSheetState();
}

class _BundleExportSheetState extends ConsumerState<BundleExportSheet> {
  final _formKey = GlobalKey<FormState>();
  late String _language;
  late TextEditingController _entryController;
  late TextEditingController _packagesController;
  late TextEditingController _fileNameController;
  bool _busy = false;
  BundleOperationResult? _result;

  @override
  void initState() {
    super.initState();
    final settings = widget.project.settings;
    _language = settings.activeLanguage.isNotEmpty
        ? settings.activeLanguage
        : LanguageRegistry.builtIn.first.id;
    _entryController =
        TextEditingController(text: settings.entryFor(_language));
    // Prefill from the persisted per-project list (design §5) — the user
    // can still edit what this particular export declares.
    _packagesController = TextEditingController(
      text: settings.packages.join(', '),
    );
    // Default to the aligned extension: open-with (P4) only routes
    // `.nexusbundle`, so a `.zip` default would never reach the import sheet
    // on a receiving device. `.zip` stays accepted for compatibility.
    _fileNameController = TextEditingController(
      text: '${widget.project.id}-bundle.nexusbundle',
    );
  }

  @override
  void dispose() {
    _entryController.dispose();
    _packagesController.dispose();
    _fileNameController.dispose();
    super.dispose();
  }

  String? _validateEntry(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Entry file is required';
    if (v.startsWith('/') || v.contains('\\')) return 'Use a relative path';
    return null;
  }

  String? _validateFileName(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Output file name is required';
    if (v.contains('/') || v.contains('\\')) {
      return 'Use a file name only, not a path';
    }
    // Both extensions produce a valid bundle archive; `.nexusbundle` is the
    // aligned default (open-with + spec), `.zip` keeps older flows working.
    final lower = v.toLowerCase();
    if (!lower.endsWith('.nexusbundle') && !lower.endsWith('.zip')) {
      return 'Use a .nexusbundle or .zip file name';
    }
    return null;
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _busy = true);

    final messenger = ScaffoldMessenger.of(context);
    try {
      final root = await ref.read(projectRepositoryProvider).rootPath();
      if (!mounted) return;

      final packages = _packagesController.text
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();

      final request = ExportBundleRequest(
        projectPath: widget.project.path,
        outputPath: p.join(root, _fileNameController.text.trim()),
        projectId: widget.project.id,
        entryPoint: _entryController.text.trim(),
        language: _language,
        packages: packages.isNotEmpty ? packages : null,
      );

      final result =
          await ref.read(bundleServiceProvider).exportBundle(request);
      if (!mounted) return;
      setState(() => _result = result);
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Export failed: ${_safeMessage(e)}')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _safeMessage(Object e) => 'operation error';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Export bundle', style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            if (_result == null) _buildForm(theme) else _buildResult(theme),
          ],
        ),
      ),
    );
  }

  Widget _buildForm(ThemeData theme) {
    final languages = LanguageRegistry.builtIn;
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Language',
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          DropdownButtonFormField<String>(
            initialValue: _language,
            isExpanded: true,
            items: [
              for (final spec in languages)
                DropdownMenuItem(
                  value: spec.id,
                  child: Text(spec.displayName),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value == null) return;
                    setState(() {
                      _language = value;
                      _entryController.text =
                          widget.project.settings.entryFor(value);
                    });
                  },
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _entryController,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: 'Entry file',
              hintText: 'src/main.py',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            validator: _validateEntry,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _packagesController,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: 'Packages (optional, comma separated)',
              hintText: 'requests, numpy',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _fileNameController,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: 'Output file name',
              hintText: 'my-project-bundle.nexusbundle',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            validator: _validateFileName,
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Export bundle'),
          ),
        ],
      ),
    );
  }

  Widget _buildResult(ThemeData theme) {
    final result = _result!;
    final messenger = ScaffoldMessenger.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (result.ok)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Bundle exported',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                if (result.outputPath != null)
                  Text(
                    'Saved to: ${result.outputPath}',
                    softWrap: true,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 3,
                    style: theme.textTheme.bodySmall,
                  ),
                const SizedBox(height: 6),
                Text(
                  'No packages were installed automatically.',
                  style: theme.textTheme.bodySmall,
                ),
                Text(
                  'No code was run automatically.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          )
        else ...[
          Text(
            'Export failed',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          BundleIssueList(issues: result.issues),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () {
            if (!mounted) return;
            if (result.ok) {
              Navigator.of(context).pop();
            } else {
              setState(() => _result = null);
            }
          },
          child: Text(result.ok ? 'Done' : 'Back'),
        ),
        if (!result.ok)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton(
              onPressed: () {
                try {
                  messenger.hideCurrentSnackBar();
                } catch (_) {}
                Navigator.of(context).pop();
              },
              child: const Text('Cancel'),
            ),
          ),
      ],
    );
  }
}
