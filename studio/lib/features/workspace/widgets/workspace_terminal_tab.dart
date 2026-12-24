import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/features/workspace/terminal/terminal_controller.dart';
import 'package:nexus_studio/features/workspace/widgets/package_installer_sheet.dart';

class WorkspaceTerminalTab extends StatefulWidget {
  const WorkspaceTerminalTab(
      {super.key, this.controller, this.onPackageInstalled});

  final TerminalController? controller;

  /// Forwarded to the package installer sheet: called with the package
  /// name after a successful install so the workspace can record it on
  /// the current project's settings.
  final Future<void> Function(String packageName)? onPackageInstalled;

  @override
  State<WorkspaceTerminalTab> createState() => _WorkspaceTerminalTabState();
}

class _WorkspaceTerminalTabState extends State<WorkspaceTerminalTab> {
  late final TerminalController _ctrl;
  late final bool _ownsCtrl;
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();

  static const _quickCommands = [
    'python3 --version',
    'clang++ --version',
    'pip list',
    'ls -la',
  ];

  @override
  void initState() {
    super.initState();
    _ownsCtrl = widget.controller == null;
    _ctrl = widget.controller ?? TerminalController();
    _ctrl.addListener(_onUpdate);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onUpdate);
    if (_ownsCtrl) _ctrl.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onUpdate() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  void _submit([String? override]) {
    final cmd = (override ?? _input.text).trim();
    if (cmd.isEmpty || _ctrl.running) return;
    if (override == null) _input.clear();
    _ctrl.run(cmd);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = theme.textTheme.bodySmall?.copyWith(
      fontFamily: 'monospace',
      height: 1.35,
      color: const Color(0xFFE6EDF3),
    );

    return ColoredBox(
      color: const Color(0xFF0D0F17),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                const Icon(Icons.terminal, size: 16, color: Color(0xFF7EE787)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'proot:${_ctrl.workingDir}',
                    style: mono?.copyWith(color: const Color(0xFF7EE787)),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_ctrl.running)
                  TextButton.icon(
                    onPressed: _ctrl.stop,
                    icon: const Icon(Icons.stop, size: 16),
                    label: const Text('Stop'),
                  ),
                IconButton(
                  tooltip: 'Package installer',
                  icon: const Icon(Icons.inventory_2_outlined, size: 18),
                  onPressed: () => showPackageInstallerSheet(
                    context,
                    onInstalled: widget.onPackageInstalled,
                  ),
                ),
                IconButton(
                  tooltip: 'Clear terminal',
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                  onPressed: _ctrl.entries.isEmpty ? null : _ctrl.clear,
                ),
              ],
            ),
          ),
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              itemCount: _quickCommands.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (_, i) {
                final cmd = _quickCommands[i];
                return ActionChip(
                  label: Text(cmd, style: const TextStyle(fontSize: 11)),
                  visualDensity: VisualDensity.compact,
                  onPressed: _ctrl.running ? null : () => _submit(cmd),
                );
              },
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _ctrl.entries.isEmpty
                ? Center(
                    child: Text(
                      'proot shell ready. Run a command or tap a chip above.',
                      style: mono?.copyWith(color: Colors.white54),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(10),
                    itemCount: _ctrl.entries.length,
                    itemBuilder: (_, i) {
                      final e = _ctrl.entries[i];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SelectableText(
                              '\$ ${e.command}',
                              style: mono?.copyWith(
                                color: const Color(0xFF79C0FF),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (e.stdout.isNotEmpty)
                              SelectableText(e.stdout.trimRight(), style: mono),
                            if (e.stderr.isNotEmpty)
                              SelectableText(
                                e.stderr.trimRight(),
                                style: mono?.copyWith(
                                    color: const Color(0xFFFF7B72)),
                              ),
                            if (e.exitCode != 0)
                              Text(
                                'exit ${e.exitCode} (${e.durationMs} ms)',
                                style: mono?.copyWith(
                                  color: const Color(0xFFFFA657),
                                  fontSize: 11,
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Previous command',
                  icon: const Icon(Icons.keyboard_arrow_up, size: 20),
                  onPressed: () {
                    final prev = _ctrl.historyUp();
                    if (prev != null) {
                      _input.text = prev;
                      _input.selection =
                          TextSelection.collapsed(offset: prev.length);
                    }
                  },
                ),
                IconButton(
                  tooltip: 'Next command',
                  icon: const Icon(Icons.keyboard_arrow_down, size: 20),
                  onPressed: () {
                    final next = _ctrl.historyDown();
                    if (next != null) {
                      _input.text = next;
                      _input.selection =
                          TextSelection.collapsed(offset: next.length);
                    }
                  },
                ),
                Expanded(
                  child: TextField(
                    controller: _input,
                    style: mono,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _submit(),
                    decoration: const InputDecoration(
                      hintText: 'Enter command (e.g. pip install ...)',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton.filled(
                  tooltip: 'Run command',
                  icon: _ctrl.running
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send, size: 18),
                  onPressed: _ctrl.running ? null : () => _submit(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
