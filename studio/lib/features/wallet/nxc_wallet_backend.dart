import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path_provider/path_provider.dart';

import '../../services/nxc_ffi.dart';

/// Largest amount the wallet will send in one transfer (whole coins).
const int nxcMaxAmount = 1000000000000;

/// An address is a 32-byte public key in lowercase hex.
bool isValidNxcAddress(String s) => RegExp(r'^[0-9a-f]{64}$').hasMatch(s);

/// Whole coins only. Returns null when the text is not an acceptable amount.
int? parseNxcAmount(String text) {
  final t = text.trim();
  if (!RegExp(r'^[0-9]{1,13}$').hasMatch(t)) return null;
  final v = int.parse(t);
  if (v < 1 || v > nxcMaxAmount) return null;
  return v;
}

/// The one node the wallet talks to. The node id pins the node's key: a node with any other key is refused.
class NxcNodeConfig {
  const NxcNodeConfig({required this.addr, required this.nodeId});

  final String addr; // host:port
  final String nodeId; // 64 hex characters

  /// Null when both fields are acceptable, otherwise a message for the user.
  static String? validate(String addr, String nodeId) {
    final a = addr.trim();
    final m = RegExp(r'^[A-Za-z0-9.\-\[\]:]+:([0-9]{1,5})$').firstMatch(a);
    if (m == null ||
        int.parse(m.group(1)!) < 1 ||
        int.parse(m.group(1)!) > 65535) {
      return 'Node address must look like host:port (for example 203.0.113.5:7001).';
    }
    if (!isValidNxcAddress(nodeId.trim().toLowerCase())) {
      return 'Node id must be 64 hex characters (the node prints it when it starts).';
    }
    return null;
  }

  Map<String, dynamic> toJson() => {'addr': addr, 'nodeId': nodeId};

  static NxcNodeConfig? fromJson(Object? json) {
    if (json is! Map) return null;
    final a = json['addr'];
    final i = json['nodeId'];
    if (a is! String || i is! String || validate(a, i) != null) return null;
    return NxcNodeConfig(addr: a.trim(), nodeId: i.trim().toLowerCase());
  }
}

/// Where the wallet key and the node setting live (the app's private storage).
abstract class NxcWalletStore {
  String get walletPath;
  Future<NxcNodeConfig?> loadNode();
  Future<void> saveNode(NxcNodeConfig node);
}

class FileNxcWalletStore implements NxcWalletStore {
  FileNxcWalletStore._(this._dir);

  final Directory _dir;

  static Future<FileNxcWalletStore> openDefault() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/nexus_wallet');
    await dir.create(recursive: true);
    return FileNxcWalletStore._(dir);
  }

  @override
  String get walletPath => '${_dir.path}/wallet.key';

  File get _nodeFile => File('${_dir.path}/node.json');

  @override
  Future<NxcNodeConfig?> loadNode() async {
    try {
      return NxcNodeConfig.fromJson(jsonDecode(await _nodeFile.readAsString()));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> saveNode(NxcNodeConfig node) async {
    final tmp = File('${_nodeFile.path}.tmp');
    await tmp.writeAsString(jsonEncode(node.toJson()), flush: true);
    await tmp.rename(_nodeFile.path);
  }
}

/// What the wallet screen needs from the coin library. Tests replace it with a fake.
abstract class NxcBackend {
  bool get available;
  String? get unavailableReason;

  /// The wallet's address; the wallet file is created if it does not exist.
  Future<String> address(String walletPath);
  Future<int> balance(String walletPath, NxcNodeConfig node);
  Future<void> send(
      String walletPath, NxcNodeConfig node, String to, int amount);
}

NxcLibrary _loadOrThrow() =>
    NxcLibrary.tryLoad() ??
    (throw const NxcException(
        nxcErrUnreachable, 'wallet library is not installed'));

/// Uses libnexus_coin through dart:ffi. Every call runs in its own short-lived isolate, so a slow or
/// unreachable node can never freeze the UI, and nothing native is shared between isolates.
class FfiNxcBackend implements NxcBackend {
  FfiNxcBackend() : _probe = NxcLibrary.tryLoad();

  final NxcLibrary? _probe;

  @override
  bool get available => _probe != null;

  @override
  String? get unavailableReason => _probe == null
      ? (NxcLibrary.lastLoadError ?? 'libnexus_coin.so not found')
      : null;

  @override
  Future<String> address(String walletPath) => Isolate.run(() {
        final w = _loadOrThrow().openWallet(walletPath);
        try {
          return w.address;
        } finally {
          w.close();
        }
      });

  @override
  Future<int> balance(String walletPath, NxcNodeConfig node) {
    final addr = node.addr;
    final id = node.nodeId;
    return Isolate.run(() {
      final lib = _loadOrThrow();
      final w = lib.openWallet(walletPath);
      final c = lib.newClient(addr, id);
      try {
        return c.balance(w.address);
      } finally {
        c.close();
        w.close();
      }
    });
  }

  @override
  Future<void> send(
      String walletPath, NxcNodeConfig node, String to, int amount) {
    final addr = node.addr;
    final id = node.nodeId;
    return Isolate.run(() {
      final lib = _loadOrThrow();
      final w = lib.openWallet(walletPath);
      final c = lib.newClient(addr, id);
      try {
        c.send(w, to, amount);
      } finally {
        c.close();
        w.close();
      }
    });
  }
}
