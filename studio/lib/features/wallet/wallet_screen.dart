import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../services/nxc_ffi.dart';
import 'nxc_wallet_backend.dart';

/// Nexus Coin wallet: address, balance, and sending. Nothing is sent without an explicit confirmation,
/// and the secret key never leaves the device (transfers are signed locally by the wallet library).
class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key, this.backend, this.store});

  /// Injected by tests; the app uses the real library and the app's private storage.
  final NxcBackend? backend;
  final NxcWalletStore? store;

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> {
  final _nodeAddr = TextEditingController();
  final _nodeId = TextEditingController();
  final _to = TextEditingController();
  final _amount = TextEditingController();

  NxcBackend? _backend;
  NxcWalletStore? _store;
  NxcNodeConfig? _node;
  String? _address;
  int? _balance;
  String? _error;
  String? _notice;
  bool _ready = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _nodeAddr.dispose();
    _nodeId.dispose();
    _to.dispose();
    _amount.dispose();
    super.dispose();
  }

  String _friendly(Object e) {
    if (e is NxcException) {
      switch (e.code) {
        case nxcErrUnreachable:
          return 'Cannot reach the node. Check the address, your network, and that the node is running.';
        case nxcErrKeyMismatch:
          return 'REFUSED: the node at this address is not the node you saved (its key differs). Nothing was sent.';
        case nxcErrRejected:
          return 'The node refused it: ${e.message}';
        case nxcErrInvalid:
          return e.message;
        default:
          return 'Wallet error (${e.code}): ${e.message}';
      }
    }
    return 'Unexpected error: $e';
  }

  Future<void> _init() async {
    try {
      final store = widget.store ?? await FileNxcWalletStore.openDefault();
      final backend = widget.backend ?? FfiNxcBackend();
      _store = store;
      _backend = backend;
      final node = await store.loadNode();
      if (node != null) {
        _node = node;
        _nodeAddr.text = node.addr;
        _nodeId.text = node.nodeId;
      }
      if (backend.available) {
        _address = await backend.address(store.walletPath);
      }
    } catch (e) {
      _error = _friendly(e);
    }
    if (!mounted) return;
    setState(() => _ready = true);
    if (_node != null && _address != null) await _refresh();
  }

  Future<void> _refresh() async {
    final b = _backend;
    final s = _store;
    final n = _node;
    if (b == null || s == null || n == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final v = await b.balance(s.walletPath, n);
      if (!mounted) return;
      setState(() => _balance = v);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _friendly(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveNode() async {
    final problem = NxcNodeConfig.validate(_nodeAddr.text, _nodeId.text);
    if (problem != null) {
      setState(() {
        _error = problem;
        _notice = null;
      });
      return;
    }
    final node = NxcNodeConfig(
        addr: _nodeAddr.text.trim(), nodeId: _nodeId.text.trim().toLowerCase());
    try {
      await _store!.saveNode(node);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Could not save the node: $e');
      return;
    }
    if (!mounted) return;
    setState(() {
      _node = node;
      _error = null;
      _notice = 'Node saved.';
    });
    await _refresh();
  }

  Future<void> _send() async {
    if (_busy) return;
    final to = _to.text.trim().toLowerCase();
    final amount = parseNxcAmount(_amount.text);
    if (!isValidNxcAddress(to)) {
      setState(() {
        _error = 'Recipient address must be 64 lowercase hex characters.';
        _notice = null;
      });
      return;
    }
    if (to == _address) {
      setState(() {
        _error = 'That is your own address.';
        _notice = null;
      });
      return;
    }
    if (amount == null) {
      setState(() {
        _error = 'Amount must be a whole number from 1 to $nxcMaxAmount.';
        _notice = null;
      });
      return;
    }
    final b = _backend;
    final s = _store;
    final n = _node;
    if (b == null || s == null || n == null) {
      setState(() => _error = 'Save the node first.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Send coins?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('To'),
            SelectableText(to, key: const Key('confirm_to')),
            const SizedBox(height: 8),
            Text('Amount: $amount NXC', key: const Key('confirm_amount')),
            const SizedBox(height: 8),
            Text('Via node: ${n.addr}'),
            const SizedBox(height: 8),
            const Text('Transfers cannot be undone.'),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('cancel_send'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm_send'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Send'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    var sent = false;
    try {
      await b.send(s.walletPath, n, to, amount);
      sent = true;
    } catch (e) {
      if (mounted) setState(() => _error = _friendly(e));
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (sent) {
        _notice =
            'Accepted by the node. It counts once a miner includes it in a block.';
        _to.clear();
        _amount.clear();
      }
    });
    if (sent) await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final backend = _backend;
    final available = backend?.available ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('Wallet')),
      body: !_ready
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (!available)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        'The wallet library (libnexus_coin.so) is not installed in this build, '
                        'so the wallet is switched off. ${backend?.unavailableReason ?? ''}',
                        key: const Key('wallet_unavailable'),
                      ),
                    ),
                  ),
                if (available) ...[
                  Text('Your address', style: theme.textTheme.titleSmall),
                  Row(
                    children: [
                      Expanded(
                          child: SelectableText(_address ?? '—',
                              key: const Key('wallet_address'))),
                      IconButton(
                        tooltip: 'Copy address',
                        icon: const Icon(Icons.copy),
                        onPressed: _address == null
                            ? null
                            : () => Clipboard.setData(
                                ClipboardData(text: _address!)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Text('Balance: ', style: theme.textTheme.titleSmall),
                      Text(_balance != null ? '$_balance NXC' : '—',
                          key: const Key('wallet_balance')),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Refresh balance',
                        icon: const Icon(Icons.refresh),
                        onPressed: _busy || _node == null ? null : _refresh,
                      ),
                    ],
                  ),
                  const Divider(height: 32),
                  Text('Node', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 4),
                  Text(
                    'Use a node you run yourself: balances come from it, and the node id pins its key '
                    '(a node with another key is refused).',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('node_addr'),
                    controller: _nodeAddr,
                    decoration: const InputDecoration(
                        labelText: 'Node address (host:port)',
                        border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('node_id'),
                    controller: _nodeId,
                    decoration: const InputDecoration(
                        labelText: 'Node id (64 hex characters)',
                        border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonal(
                      key: const Key('save_node'),
                      onPressed: _busy ? null : _saveNode,
                      child: const Text('Save node'),
                    ),
                  ),
                  const Divider(height: 32),
                  Text('Send', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('send_to'),
                    controller: _to,
                    decoration: const InputDecoration(
                        labelText: 'Recipient address',
                        border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('send_amount'),
                    controller: _amount,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'Amount (whole coins)',
                        border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton(
                      key: const Key('send_button'),
                      onPressed: (_busy || _node == null) ? null : _send,
                      child: const Text('Send…'),
                    ),
                  ),
                ],
                if (_notice != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_notice!,
                        key: const Key('wallet_notice'),
                        style: TextStyle(color: theme.colorScheme.primary)),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!,
                        key: const Key('wallet_error'),
                        style: TextStyle(color: theme.colorScheme.error)),
                  ),
                const SizedBox(height: 24),
                Text(
                  'The secret key is kept only in this app\'s private storage and is not backed up: '
                  'if you uninstall the app or lose the phone, the coins are gone. '
                  'Never share the wallet file.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
    );
  }
}
