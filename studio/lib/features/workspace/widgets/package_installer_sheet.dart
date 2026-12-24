import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/core/languages/language_registry.dart';
import 'package:nexus_studio/features/workspace/packages/package_installer_controller.dart';

Future<void> showPackageInstallerSheet(
  BuildContext context, {
  String initialLanguageId = 'python',
  List<String> initialPackages = const [],
  Future<void> Function(String packageName)? onInstalled,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => PackageInstallerSheet(
      initialLanguageId: initialLanguageId,
      initialPackages: initialPackages,
      onInstalled: onInstalled,
    ),
  );
}

class PackageInstallerSheet extends StatefulWidget {
  const PackageInstallerSheet({
    super.key,
    this.initialLanguageId = 'python',
    this.initialPackages = const [],
    this.controller,
    this.onInstalled,
  });

  final String initialLanguageId;

  /// Package names declared by an imported bundle: shown above the input
  /// and the first one prefills it. Installing stays strictly manual.
  final List<String> initialPackages;
  final PackageInstallerController? controller;

  /// Called after a successful install with the package name — lets the
  /// caller record the requirement on the current project (design §5).
  final Future<void> Function(String packageName)? onInstalled;

  @override
  State<PackageInstallerSheet> createState() => _PackageInstallerSheetState();
}

class _PackageInstallerSheetState extends State<PackageInstallerSheet> {
  late final PackageInstallerController _ctrl;
  late final bool _ownsCtrl;
  final TextEditingController _pkgInput = TextEditingController();

  @override
  void initState() {
    super.initState();
    _ownsCtrl = widget.controller == null;
    _ctrl = widget.controller ??
        PackageInstallerController(initialLanguageId: widget.initialLanguageId);
    _ctrl.addListener(_onChanged);
    if (widget.initialPackages.isNotEmpty) {
      _pkgInput.text = widget.initialPackages.first;
    }
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onChanged);
    if (_ownsCtrl) _ctrl.dispose();
    _pkgInput.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _install() async {
    final name = _pkgInput.text.trim();
    final ok = await _ctrl.installPackage(name);
    if (ok && mounted) {
      await widget.onInstalled?.call(name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final specs = LanguageRegistry.builtIn
        .where((s) => s.packageManagerName != null)
        .toList();

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottomInset),
      child: SizedBox(
        height: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Package installer',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                TextButton.icon(
                  onPressed: _ctrl.busy ? null : _ctrl.refreshInstalled,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('List installed'),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final s in specs)
                  ChoiceChip(
                    label: Text('${s.displayName} (${s.packageManagerName})'),
                    selected: _ctrl.languageId == s.id,
                    onSelected:
                        _ctrl.busy ? null : (_) => _ctrl.selectLanguage(s.id),
                  ),
              ],
            ),
            if (widget.initialPackages.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                'This bundle requires: ${widget.initialPackages.join(', ')}',
                key: const ValueKey('installer-required-packages'),
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _pkgInput,
                    enabled: !_ctrl.busy,
                    decoration: const InputDecoration(
                      labelText: 'Package name (e.g. numpy)',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _install(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _ctrl.busy ? null : _install,
                  child: const Text('Install'),
                ),
                const SizedBox(width: 6),
                OutlinedButton(
                  onPressed: _ctrl.busy
                      ? null
                      : () => _ctrl.removePackage(_pkgInput.text),
                  child: const Text('Remove'),
                ),
              ],
            ),
            if (_ctrl.error != null) ...[
              const SizedBox(height: 8),
              Text(
                _ctrl.error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D0F17),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _ctrl.output.isEmpty
                        ? 'Enter a package name to install, or tap "List installed".'
                        : _ctrl.output,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: const Color(0xFFE6EDF3),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
