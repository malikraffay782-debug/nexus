import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexus_studio/features/projects/application/projects_providers.dart';
import 'package:nexus_studio/features/projects/data/bundle_service.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';
import 'package:nexus_studio/features/projects/presentation/bundle_issue_list.dart';
import 'package:nexus_studio/features/workspace/widgets/package_installer_sheet.dart';

/// Opens a bottom sheet to import a runnable bundle from a local `.zip` path.
///
/// There is no platform file picker in this build, so the user supplies the
/// absolute path of the bundle zip via a validated text field. Import is always
/// user-triggered; it never auto-runs and never auto-installs packages.
Future<void> showBundleImportSheet(
  BuildContext context, {
  String? initialPath,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => BundleImportSheet(initialPath: initialPath),
  );
}

class BundleImportSheet extends ConsumerStatefulWidget {
  const BundleImportSheet({super.key, this.initialPath});

  /// Prefill for the P4 open-with route: the path a VIEW intent delivered.
  /// Prefill only — import still requires the user to press Import.
  final String? initialPath;

  @override
  ConsumerState<BundleImportSheet> createState() => _BundleImportSheetState();
}

class _BundleImportSheetState extends ConsumerState<BundleImportSheet> {
  final _formKey = GlobalKey<FormState>();
  final _pathController = TextEditingController();
  bool _busy = false;
  BundleOperationResult? _result;

  /// Dry-run preview shown inline on the form, cleared whenever the path
  /// changes (it describes the file that was checked, not any .zip).
  bool _previewing = false;
  BundleOperationResult? _preview;

  @override
  void initState() {
    super.initState();
    _pathController.addListener(_onPathChanged);
    final initial = widget.initialPath;
    if (initial != null && initial.isNotEmpty) {
      _pathController.text = initial;
    }
  }

  @override
  void dispose() {
    _pathController.removeListener(_onPathChanged);
    _pathController.dispose();
    super.dispose();
  }

  void _onPathChanged() {
    if (_preview != null && mounted) {
      setState(() => _preview = null);
    }
  }

  String? _validatePath(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Enter the bundle zip path';
    final lower = v.toLowerCase();
    if (!lower.endsWith('.zip') && !lower.endsWith('.nexusbundle')) {
      return 'Path must point to a .zip or .nexusbundle';
    }
    return null;
  }

  Future<void> _submit({
    BundleConflictPolicy onConflict = BundleConflictPolicy.fail,
  }) async {
    if (_busy) return;
    final path = _pathController.text.trim();
    if (path.isEmpty) {
      _formKey.currentState?.validate();
      return;
    }
    // The result view unmounts the Form, so conflict-choice retries run with
    // no form state: validate only when the form is actually mounted (the
    // path itself is already non-empty and was validated on first submit).
    final formState = _formKey.currentState;
    if (formState != null && !formState.validate()) return;

    setState(() {
      _busy = true;
      _preview = null;
    });
    ref.read(bundleImportActiveProvider.notifier).state = true;

    final messenger = ScaffoldMessenger.of(context);
    try {
      final root = await ref.read(projectsRootPathProvider.future);
      if (!mounted) return;

      final request = ImportBundleRequest(
        zipPath: path,
        projectsRoot: root,
        onConflict: onConflict,
      );
      final result =
          await ref.read(bundleServiceProvider).importBundle(request);
      if (!mounted) return;

      if (result.ok) {
        await ref.read(projectsProvider.notifier).refresh();
        if (!mounted) return;
        setState(() {
          _result = result;
        });
      } else {
        setState(() => _result = result);
      }
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Import failed: operation error')),
      );
    } finally {
      ref.read(bundleImportActiveProvider.notifier).state = false;
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Dry run: asks native to validate the bundle (manifest, paths, sizes,
  /// SHA-256) without publishing anything, then shows a compact summary on
  /// the form. Never navigates to the result view — nothing was imported.
  Future<void> _previewBundle() async {
    if (_busy || _previewing) return;
    final path = _pathController.text.trim();
    if (path.isEmpty) {
      _formKey.currentState?.validate();
      return;
    }
    final formState = _formKey.currentState;
    if (formState != null && !formState.validate()) return;

    setState(() {
      _previewing = true;
      _preview = null;
    });
    try {
      final root = await ref.read(projectsRootPathProvider.future);
      if (!mounted) return;
      final result = await ref.read(bundleServiceProvider).inspectBundle(
            ImportBundleRequest(zipPath: path, projectsRoot: root),
          );
      if (!mounted) return;
      setState(() => _preview = result);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _preview = const BundleOperationResult(
          ok: false,
          issues: [
            BundleImportIssue(
              code: BundleImportIssueCode.ioError,
              path: '',
              message: 'Preview is unavailable right now',
            ),
          ],
        );
      });
    } finally {
      if (mounted) setState(() => _previewing = false);
    }
  }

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
            Text('Import bundle', style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            if (_result == null) _buildForm(theme) else _buildResult(theme),
          ],
        ),
      ),
    );
  }

  /// The one conflict the native importer reports as a plain failure — it
  /// gets interactive retry choices instead of a dead end.
  bool _hasDestinationConflict(BundleOperationResult result) => result.issues
      .any((i) => i.code == BundleImportIssueCode.destinationExists);

  Widget _buildForm(ThemeData theme) {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Enter the absolute path to an exported .zip or .nexusbundle bundle.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _pathController,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Bundle zip path',
              hintText: '/storage/emulated/0/Download/my-bundle.zip',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            validator: _validatePath,
          ),
          if (_preview != null) ...[
            const SizedBox(height: 12),
            _PreviewSummary(result: _preview!),
          ],
          const SizedBox(height: 16),
          FilledButton(
            key: const Key('bundle-import-action'),
            onPressed: _busy || _previewing ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Import'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const Key('bundle-import-preview'),
            onPressed: _busy || _previewing ? null : _previewBundle,
            child: _previewing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Preview'),
          ),
        ],
      ),
    );
  }

  Widget _buildResult(ThemeData theme) {
    final result = _result!;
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
                  switch (result.conflict) {
                    null => 'Bundle imported',
                    BundleConflictPolicy.fail => 'Bundle imported',
                    BundleConflictPolicy.skip => 'Existing project kept',
                    BundleConflictPolicy.overwrite =>
                      'Existing project replaced',
                    BundleConflictPolicy.rename => 'Bundle imported as a copy',
                  },
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                if (result.conflict == BundleConflictPolicy.skip)
                  Text(
                    'Nothing was imported — the existing project was left '
                    'untouched.',
                    softWrap: true,
                    style: theme.textTheme.bodySmall,
                  )
                else ...[
                  if (result.projectId != null)
                    Text(
                      'Project: ${result.projectId}',
                      softWrap: true,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 2,
                      style: theme.textTheme.bodySmall,
                    ),
                  if (result.conflict == BundleConflictPolicy.overwrite)
                    Text(
                      'The previous project was replaced.',
                      style: theme.textTheme.bodySmall,
                    ),
                  if (result.skippedSymlinks > 0)
                    Text(
                      'Skipped ${result.skippedSymlinks} symlink(s).',
                      style: theme.textTheme.bodySmall,
                    ),
                  if ((result.packageCount ?? 0) > 0) ...[
                    Text(
                      'This bundle requires ${result.packageCount} '
                      'package(s).',
                      style: theme.textTheme.bodySmall,
                    ),
                    if (result.packageNames.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Required: ${result.packageNames.join(', ')}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                    const SizedBox(height: 6),
                    FilledButton.tonal(
                      key: const ValueKey('import-install-packages'),
                      onPressed: () => showPackageInstallerSheet(
                        context,
                        initialLanguageId: result.language ?? 'python',
                        initialPackages: result.packageNames,
                      ),
                      child: const Text('Install required packages'),
                    ),
                    const SizedBox(height: 6),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    'No packages were installed automatically.',
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    'No code was run automatically.',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'The projects list has been refreshed.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          )
        else ...[
          Text('Import failed', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          BundleIssueList(issues: result.issues),
          if (_hasDestinationConflict(result)) ...[
            const SizedBox(height: 12),
            Text(
              'A project with this id already exists. Choose how to '
              'continue:',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('bundle-conflict-keep'),
              onPressed: _busy
                  ? null
                  : () => _submit(onConflict: BundleConflictPolicy.skip),
              child: const Text('Keep existing'),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton(
                key: const Key('bundle-conflict-replace'),
                onPressed: _busy
                    ? null
                    : () => _submit(onConflict: BundleConflictPolicy.overwrite),
                child: const Text('Replace existing'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton(
                key: const Key('bundle-conflict-copy'),
                onPressed: _busy
                    ? null
                    : () => _submit(onConflict: BundleConflictPolicy.rename),
                child: const Text('Import as a copy'),
              ),
            ),
          ],
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () {
            if (!mounted) return;
            Navigator.of(context).pop();
          },
          child: const Text('Done'),
        ),
        if (!result.ok)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton(
              onPressed: () {
                if (!mounted) return;
                setState(() => _result = null);
              },
              child: const Text('Back'),
            ),
          ),
      ],
    );
  }
}

/// Compact dry-run summary shown under the path field: what the bundle
/// claims to be, plus any validation issues — never a navigation target,
/// because nothing has been imported yet.
class _PreviewSummary extends StatelessWidget {
  const _PreviewSummary({required this.result});

  final BundleOperationResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rows = <Widget>[];

    if (!result.ok) {
      rows.add(
        Text(
          'Preview found problems',
          style: TextStyle(
            color: theme.colorScheme.error,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    } else if (result.projectId == null &&
        result.entryPoint == null &&
        result.filesCount == null) {
      // Valid but no manifest summary (very old native or unusual reply).
      rows.add(const Text('The bundle passed validation.'));
    } else {
      rows.add(Text('Project: ${result.projectId ?? '—'}'));
      rows.add(Text('Entry point: ${result.entryPoint ?? '—'}'));
      rows.add(Text('Language: ${result.language ?? '—'}'));
      rows.add(Text('Packages: ${result.packageCount ?? 0}'));
      rows.add(Text('Files: ${result.filesCount ?? 0}'));
    }

    if (result.issues.isNotEmpty) {
      rows.add(const SizedBox(height: 8));
      rows.add(BundleIssueList(issues: result.issues));
    }

    if (result.ok) {
      rows.add(const SizedBox(height: 8));
      rows.add(
        Text(
          'Nothing has been imported yet.',
          style: theme.textTheme.bodySmall,
        ),
      );
    }

    return Container(
      width: double.maxFinite,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Preview', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          ...rows,
        ],
      ),
    );
  }
}
