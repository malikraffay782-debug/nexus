import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/core/languages/language_registry.dart';
import 'package:nexus_studio/features/projects/data/project_repository.dart';
import 'package:nexus_studio/features/projects/domain/project.dart';
import 'package:nexus_studio/features/projects/domain/project_settings.dart';

/// Opens the per-project settings bottom sheet and returns true if saved.
Future<bool> showProjectSettingsSheet(
  BuildContext context, {
  required Project project,
  ProjectRepository? repository,
}) async {
  final repo = repository ?? ProjectRepository();
  final updated = await showModalBottomSheet<ProjectSettings>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => ProjectSettingsSheet(initial: project.settings),
  );
  if (updated == null) return false;
  await repo.updateProjectSettings(project, updated);
  return true;
}

class ProjectSettingsSheet extends StatefulWidget {
  const ProjectSettingsSheet({super.key, required this.initial});

  final ProjectSettings initial;

  @override
  State<ProjectSettingsSheet> createState() => _ProjectSettingsSheetState();
}

class _ProjectSettingsSheetState extends State<ProjectSettingsSheet> {
  late ProjectSettings _draft;
  late final Map<String, TextEditingController> _entryControllers;

  @override
  void initState() {
    super.initState();
    _draft = widget.initial;
    _entryControllers = {
      for (final spec in LanguageRegistry.builtIn)
        spec.id: TextEditingController(text: _draft.entryFor(spec.id)),
    };
  }

  @override
  void dispose() {
    for (final c in _entryControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final entries = <String, String>{};
    for (final id in _draft.enabledLanguages) {
      final raw = _entryControllers[id]?.text.trim() ?? '';
      entries[id] = raw.isNotEmpty ? raw : LanguageRegistry.defaultEntryFor(id);
    }
    Navigator.of(context).pop(_draft.copyWith(entryPoints: entries));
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
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Project settings',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _save,
                  child: const Text('Save'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text('Languages', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            for (final spec in LanguageRegistry.builtIn) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(spec.displayName),
                subtitle: Text('Default: ${spec.defaultEntry}'),
                value: _draft.enabledLanguages.contains(spec.id),
                onChanged: (val) {
                  setState(() {
                    _draft = _draft.withLanguageEnabled(spec.id, val);
                  });
                },
              ),
              if (_draft.enabledLanguages.contains(spec.id))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    controller: _entryControllers[spec.id],
                    decoration: InputDecoration(
                      labelText: '${spec.displayName} entry file',
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 8),
            Text('Active run target', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final id in _draft.enabledLanguages)
                  ChoiceChip(
                    label: Text(LanguageRegistry.byId(id)?.displayName ?? id),
                    selected: _draft.activeLanguage == id,
                    onSelected: (_) {
                      setState(() {
                        _draft = _draft.copyWith(activeLanguage: id);
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Engine defaults', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'soft', label: Text('Soft')),
                ButtonSegment(value: 'ndc', label: Text('NDC')),
                ButtonSegment(value: 'gpu', label: Text('GPU')),
              ],
              selected: {_draft.renderMode},
              onSelectionChanged: (sel) {
                setState(() {
                  _draft = _draft.copyWith(renderMode: sel.first);
                });
              },
            ),
            const SizedBox(height: 12),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 30, label: Text('30 FPS')),
                ButtonSegment(value: 60, label: Text('60 FPS')),
              ],
              selected: {_draft.targetFps},
              onSelectionChanged: (sel) {
                setState(() {
                  _draft = _draft.copyWith(targetFps: sel.first);
                });
              },
            ),
          ],
        ),
      ),
    );
  }
}
