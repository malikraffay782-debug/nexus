import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../services/embedded_runtime.dart';
import '../../services/nxc_bridge.dart';
import '../projects/application/projects_providers.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _ready = false;
  bool _hasPython = false;
  bool _hasCpp = false;
  bool _loadingProbe = true;

  // NXC read-only status (no send/mine — avoids accidental fund movement)
  bool _nxcLoading = false;
  bool? _nxcAvailable;
  String? _nxcAddress;
  String? _nxcBalance;
  String? _nxcError;

  @override
  void initState() {
    super.initState();
    _refreshProbe();
  }

  Future<void> _refreshProbe() async {
    setState(() {
      _loadingProbe = true;
    });
    final probe = await EmbeddedRuntime.probeStatus();
    if (!mounted) return;
    setState(() {
      _ready = probe.ready;
      _hasPython = probe.hasPython;
      _hasCpp = probe.hasCpp;
      _loadingProbe = false;
    });
  }

  String _summaryLanguages() {
    final parts = <String>[];
    if (_hasPython) parts.add('Python');
    if (_hasCpp) parts.add('C++17');
    if (parts.isEmpty) {
      return 'Optional toolchains — tap to install only what you need';
    }
    return 'Installed: ${parts.join(', ')}';
  }

  Future<void> _refreshNxc() async {
    if (_nxcLoading) return;
    setState(() {
      _nxcLoading = true;
      _nxcError = null;
    });
    final available = await NxcBridge.isAvailable();
    if (!mounted) return;
    if (!available) {
      setState(() {
        _nxcAvailable = false;
        _nxcAddress = null;
        _nxcBalance = null;
        _nxcError = 'nexus-coin not installed in runtime';
        _nxcLoading = false;
      });
      return;
    }
    final addr = await NxcBridge.address();
    if (!mounted) return;
    final bal = await NxcBridge.balance();
    if (!mounted) return;
    setState(() {
      _nxcAvailable = true;
      _nxcAddress = addr.ok ? addr.value : null;
      _nxcBalance = bal.ok ? bal.value : null;
      if (!addr.ok || !bal.ok) {
        _nxcError = [addr.error, bal.error].whereType<String>().join('; ');
      }
      _nxcLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final root = ref.watch(projectsRootPathProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          const ListTile(
            leading: Icon(Icons.dark_mode_outlined),
            title: Text('Theme'),
            subtitle: Text('Dark'),
          ),
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: const Text('Projects folder'),
            subtitle: Text(root.when(
              data: (p) => p,
              loading: () => '…',
              error: (e, _) => 'Unavailable — $e',
            )),
            trailing: IconButton(
              tooltip: 'Retry',
              icon: const Icon(Icons.refresh),
              onPressed: () {
                ref.invalidate(projectsRootPathProvider);
                ref.invalidate(projectsProvider);
              },
            ),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.extension_outlined),
            title: const Text('Languages'),
            subtitle: Text(
              _loadingProbe
                  ? 'Checking runtime…'
                  : (!_ready
                      ? 'Runtime not ready — Initialize under Runtime first'
                      : _summaryLanguages()),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/languages'),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.currency_bitcoin),
            title: const Text('Nexus Coin (NXC)'),
            subtitle: Text(
              _nxcLoading
                  ? 'Checking…'
                  : (_nxcAvailable == true
                      ? 'Read-only · no send/mine from Settings'
                      : (_nxcError ??
                          'Not installed — optional runtime binary')),
            ),
            trailing: IconButton(
              tooltip: 'Refresh NXC',
              onPressed: _nxcLoading ? null : _refreshNxc,
              icon: const Icon(Icons.refresh),
            ),
          ),
          if (_nxcAvailable == true) ...[
            ListTile(
              dense: true,
              title: const Text('Address'),
              subtitle: Text(
                _nxcAddress ?? '—',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ListTile(
              dense: true,
              title: const Text('Balance'),
              subtitle: Text(
                _nxcBalance != null ? '$_nxcBalance NXC' : '—',
              ),
            ),
          ],
          if (_nxcError != null && _nxcAvailable != false)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                _nxcError!,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          ListTile(
            leading: const Icon(Icons.account_balance_wallet_outlined),
            title: const Text('Wallet'),
            subtitle:
                const Text('Send and receive NXC · needs the wallet library'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/wallet'),
          ),
          const Divider(),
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
