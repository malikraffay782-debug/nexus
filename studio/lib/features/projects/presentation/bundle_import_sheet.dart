import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexus_studio/features/projects/application/projects_providers.dart';
import 'package:nexus_studio/features/projects/data/bundle_service.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';
import 'package:nexus_studio/features/projects/presentation/bundle_issue_list.dart';

/// Opens a bottom sheet to import a runnable bundle from a local `.zip` path.
///
/// There is no platform file picker in this build, so the user supplies the
/// absolute path of the bundle zip via a validated text field. Import is always
/// user-triggered; it never auto-runs and never auto-installs packages.
Future<void> showBundleImportSheet(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const BundleImportSheet(),
  );
}

class BundleImportSheet extends ConsumerStatefulWidget {
  const BundleImportSheet({super.key});

  @override
  ConsumerState<BundleImportSheet> createState() => _BundleImportSheetState();
}

class _BundleImportSheetState extends ConsumerState<BundleImportSheet> {
  final _formKey = GlobalKey<FormState>();
  final _pathController = TextEditingController();
  bool _busy = false;
  BundleOperationResult? _result;

  @override
  void dispose() {
    _pathController.dispose();
    super.dispose();
  }

  String? _validatePath(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Enter the bundle zip path';
    if (!v.toLowerCase().endsWith('.zip')) return 'Path must point to a .zip';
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

    setState(() => _busy = true);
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
            'Enter the absolute path to a previously exported .zip bundle.',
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
          const SizedBox(height: 16),
          FilledButton(
            key: const Key('bundle-import-action'),
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Import'),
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
