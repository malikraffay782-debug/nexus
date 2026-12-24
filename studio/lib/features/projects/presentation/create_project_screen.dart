import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/languages/language_registry.dart';
import '../application/projects_providers.dart';
import '../domain/project.dart';

class CreateProjectScreen extends ConsumerStatefulWidget {
  const CreateProjectScreen({super.key});

  @override
  ConsumerState<CreateProjectScreen> createState() =>
      _CreateProjectScreenState();
}

class _CreateProjectScreenState extends ConsumerState<CreateProjectScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  ProjectType _type = ProjectType.game;
  String _language = 'python';
  bool _busy = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      final project = await ref.read(projectsProvider.notifier).create(
            name: _nameCtrl.text,
            type: _type,
            language: _language,
          );
      if (!mounted) return;
      // Confirm project is readable before opening workspace
      final verified =
          await ref.read(projectRepositoryProvider).getById(project.id);
      if (!mounted) return;
      if (verified == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Project created but could not be verified on disk'),
          ),
        );
        return;
      }
      _nameCtrl.clear();
      context.push('/workspace/${verified.id}');
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not create project: $e')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Create Project')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _nameCtrl,
                  textInputAction: TextInputAction.done,
                  maxLength: 40,
                  decoration: const InputDecoration(labelText: 'Project name'),
                  validator: (v) => Project.validateName(v),
                  onFieldSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: 16),
                Text('Type', style: Theme.of(context).textTheme.labelLarge),
                const SizedBox(height: 8),
                SegmentedButton<ProjectType>(
                  segments: const [
                    ButtonSegment(
                      value: ProjectType.game,
                      icon: Icon(Icons.sports_esports),
                      label: Text('Game'),
                    ),
                    ButtonSegment(
                      value: ProjectType.app,
                      icon: Icon(Icons.phone_android),
                      label: Text('App'),
                    ),
                  ],
                  selected: {_type},
                  onSelectionChanged: (s) => setState(() => _type = s.first),
                ),
                const SizedBox(height: 16),
                Text('Language', style: Theme.of(context).textTheme.labelLarge),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: _language,
                  items: [
                    for (final spec in LanguageRegistry.builtIn)
                      DropdownMenuItem(
                        value: spec.id,
                        child: Text(spec.displayName),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _language = v ?? 'python'),
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _busy ? null : _submit,
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check),
                  label: const Text('Create'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
