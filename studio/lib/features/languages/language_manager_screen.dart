import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../services/embedded_runtime.dart';

/// Language Manager: install, upgrade, and manage optional toolchains.
///
/// Shows each language's status, install progress, and action buttons.
class LanguageManagerScreen extends StatefulWidget {
  const LanguageManagerScreen({super.key});

  @override
  State<LanguageManagerScreen> createState() => _LanguageManagerScreenState();
}

class _LanguageManagerScreenState extends State<LanguageManagerScreen> {
  bool _ready = false;
  bool _hasPython = false;
  bool _hasCpp = false;
  bool _installingPython = false;
  bool _installingCpp = false;
  bool _upgrading = false;
  bool get _busy => _installingPython || _installingCpp || _upgrading;
  String? _statusNote;

  @override
  void initState() {
    super.initState();
    _refreshProbe();
  }

  Future<void> _refreshProbe() async {
    setState(() {
      _statusNote = null;
    });
    final probe = await EmbeddedRuntime.probeStatus();
    if (!mounted) return;
    setState(() {
      _ready = probe.ready;
      _hasPython = probe.hasPython;
      _hasCpp = probe.hasCpp;
      if (probe.error != null) {
        _statusNote = probe.error;
      }
    });
  }

  Future<void> _installPython() async {
    if (_busy) return;
    setState(() {
      _installingPython = true;
      _statusNote = 'Installing Python…';
    });
    final result = await EmbeddedRuntime.installPackages(const ['python']);
    if (!mounted) return;
    setState(() {
      _installingPython = false;
      _statusNote = result.success
          ? 'Python installed successfully.'
          : (result.error.isNotEmpty ? result.error : result.output);
    });
    await _refreshProbe();
  }

  Future<void> _installCpp() async {
    if (_busy) return;
    setState(() {
      _installingCpp = true;
      _statusNote = 'Downloading C++17 toolchain (clang)…';
    });
    final result = await EmbeddedRuntime.installCpp();
    if (!mounted) return;
    setState(() {
      _installingCpp = false;
      _statusNote = result.success
          ? 'C++17 toolchain installed.'
          : (result.error.isNotEmpty ? result.error : result.output);
    });
    await _refreshProbe();
  }

  Future<void> _upgradeAll() async {
    if (_busy) return;
    setState(() {
      _upgrading = true;
      _statusNote = 'Upgrading all packages…';
    });
    final result = await EmbeddedRuntime.updatePackages();
    if (!mounted) return;
    setState(() {
      _upgrading = false;
      _statusNote = result.success
          ? 'All packages upgraded.'
          : (result.error.isNotEmpty ? result.error : result.output);
    });
    await _refreshProbe();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Languages')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!_ready) ...[
            Card(
              child: ListTile(
                leading: const Icon(Icons.warning_amber_outlined),
                title: const Text('Runtime not initialized'),
                subtitle: const Text(
                  'Open Runtime and tap Initialize before installing languages.',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.go('/runtime'),
              ),
            ),
            const SizedBox(height: 12),
          ],
          // Python tile
          _LanguageTile(
            title: 'Python 3',
            subtitle: _ready
                ? 'Project runtime language'
                : 'Install after initializing the runtime',
            installed: _hasPython,
            busy: _installingPython,
            enabled: _ready && !_hasPython && !_busy,
            actionLabel: _hasPython ? 'Installed' : 'Install',
            onInstall: (_ready && !_hasPython) ? _installPython : null,
            scheme: scheme,
          ),
          const SizedBox(height: 12),
          // C++17 tile
          _LanguageTile(
            title: 'C++17 (clang++)',
            subtitle: _ready
                ? 'Optional — compile headers / native samples'
                : 'Install after initializing the runtime',
            installed: _hasCpp,
            busy: _installingCpp,
            enabled: _ready && !_hasCpp && !_busy,
            actionLabel: _hasCpp ? 'Installed' : 'Install',
            onInstall: (_ready && !_hasCpp) ? _installCpp : null,
            scheme: scheme,
          ),
          if (_statusNote != null) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Text(
                _statusNote!,
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.outline,
                ),
              ),
            ),
          ],
          // Upgrade button
          const Divider(),
          Center(
            child: FilledButton.tonalIcon(
              onPressed: _ready && !_busy ? _upgradeAll : null,
              icon: const Icon(Icons.system_update),
              label: const Text('Upgrade All Packages'),
            ),
          ),
          const SizedBox(height: 12),
          // Info
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('Nexus'),
            subtitle: Text(
              'Studio shell + Embedded Runtime · languages are optional',
            ),
          ),
        ],
      ),
    );
  }
}

/// Reusable language tile widget.
class _LanguageTile extends StatelessWidget {
  const _LanguageTile({
    required this.title,
    required this.subtitle,
    required this.installed,
    required this.busy,
    required this.enabled,
    required this.actionLabel,
    required this.onInstall,
    required this.scheme,
  });

  final String title;
  final String subtitle;
  final bool installed;
  final bool busy;
  final bool enabled;
  final String actionLabel;
  final VoidCallback? onInstall;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(
        installed ? Icons.check_circle : Icons.cloud_download_outlined,
        color: installed ? scheme.primary : scheme.outline,
      ),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: busy
          ? const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : (onInstall == null
              ? Text(
                  actionLabel,
                  style: TextStyle(fontSize: 12, color: scheme.outline),
                )
              : FilledButton.tonal(
                  onPressed: enabled ? onInstall : null,
                  child: Text(actionLabel),
                )),
    );
  }
}
