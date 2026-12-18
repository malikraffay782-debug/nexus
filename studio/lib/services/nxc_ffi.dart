// Dart bindings for libnexus_coin (include/nexus_coin.h) using dart:ffi only, no packages needed.
//
// Single source of truth: nexus-coin/dart/lib/nxc_ffi.dart. The Nexus Studio app carries a verbatim copy;
// it is tested here, against the real library and a real node, in CI (scripts/dart_test.sh).
//
// Calls block while they talk to the node (up to ~10 s): in a Flutter app run them in a short-lived
// isolate (Isolate.run), never on the UI isolate.
import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

const int nxcOk = 0;
const int nxcErrInvalid = -1; // bad argument; nothing was sent
const int nxcErrUnreachable = -2; // cannot reach the node
const int nxcErrKeyMismatch =
    -3; // the node answered with a different key than the pinned node id
const int nxcErrRejected =
    -4; // the node refused (message holds the reason, e.g. insufficient balance)
const int nxcErrProtocol = -5;
const int nxcErrInternal = -6;
const int nxcErrBuffer = -7;

const int _errLen = 192;
const int _addrLen = 65; // 64 hex characters + NUL

/// Every failure is reported as this one type. [code] is one of the nxcErr* values and
/// [message] a short ASCII text from the library.
class NxcException implements Exception {
  const NxcException(this.code, this.message);

  final int code;
  final String message;

  @override
  String toString() => 'NxcException($code): $message';
}

typedef _MallocC = ffi.Pointer<ffi.Void> Function(ffi.UintPtr);
typedef _MallocDart = ffi.Pointer<ffi.Void> Function(int);
typedef _FreeHandleC = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _FreeHandleDart = void Function(ffi.Pointer<ffi.Void>);
typedef _VersionC = ffi.Pointer<ffi.Uint8> Function();
typedef _VersionDart = ffi.Pointer<ffi.Uint8> Function();
typedef _OpenC = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Uint8>, ffi.Pointer<ffi.Uint8>, ffi.UintPtr);
typedef _OpenDart = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Uint8>, ffi.Pointer<ffi.Uint8>, int);
typedef _AddressC = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>, ffi.UintPtr);
typedef _AddressDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>, int);
typedef _ClientNewC = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Uint8>,
    ffi.Pointer<ffi.Uint8>, ffi.Pointer<ffi.Uint8>, ffi.UintPtr);
typedef _ClientNewDart = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Uint8>,
    ffi.Pointer<ffi.Uint8>, ffi.Pointer<ffi.Uint8>, int);
typedef _BalanceC = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Pointer<ffi.Uint64>,
    ffi.Pointer<ffi.Uint8>,
    ffi.UintPtr);
typedef _BalanceDart = int Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Pointer<ffi.Uint64>,
    ffi.Pointer<ffi.Uint8>,
    int);
typedef _SendC = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Uint64,
    ffi.Pointer<ffi.Uint8>,
    ffi.UintPtr);
typedef _SendDart = int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Uint8>, int, ffi.Pointer<ffi.Uint8>, int);

// Small helpers over the C allocator (libc malloc/free are always present in the process on Linux and Android).
class _Mem {
  _Mem._();

  static final ffi.DynamicLibrary _libc = ffi.DynamicLibrary.process();
  static final _MallocDart _malloc =
      _libc.lookupFunction<_MallocC, _MallocDart>('malloc');
  static final _FreeHandleDart _free =
      _libc.lookupFunction<_FreeHandleC, _FreeHandleDart>('free');

  static ffi.Pointer<ffi.Uint8> alloc(int n) {
    final p = _malloc(n).cast<ffi.Uint8>();
    if (p.address == 0) {
      throw const NxcException(nxcErrInternal, 'out of memory');
    }
    p.asTypedList(n).fillRange(0, n, 0);
    return p;
  }

  static ffi.Pointer<ffi.Uint8> cstr(String s) {
    final bytes = utf8.encode(s);
    if (bytes.contains(0)) {
      throw const NxcException(nxcErrInvalid, 'text contains a NUL character');
    }
    final p = alloc(bytes.length + 1);
    p.asTypedList(bytes.length + 1).setAll(0, bytes);
    return p;
  }

  static String read(ffi.Pointer<ffi.Uint8> p, int max) {
    final bytes = p.asTypedList(max);
    var end = bytes.indexOf(0);
    if (end < 0) end = max;
    return String.fromCharCodes(bytes.sublist(0, end));
  }

  static void release(ffi.Pointer<ffi.Uint8> p) => _free(p.cast<ffi.Void>());
}

/// The loaded library. Use [tryLoad]; it returns null when the library is not installed.
class NxcLibrary {
  NxcLibrary._(ffi.DynamicLibrary lib)
      : _version = lib.lookupFunction<_VersionC, _VersionDart>('nxc_version'),
        _walletOpen = lib.lookupFunction<_OpenC, _OpenDart>('nxc_wallet_open'),
        _walletFree = lib
            .lookupFunction<_FreeHandleC, _FreeHandleDart>('nxc_wallet_free'),
        _walletAddress =
            lib.lookupFunction<_AddressC, _AddressDart>('nxc_wallet_address'),
        _clientNew =
            lib.lookupFunction<_ClientNewC, _ClientNewDart>('nxc_client_new'),
        _clientFree = lib
            .lookupFunction<_FreeHandleC, _FreeHandleDart>('nxc_client_free'),
        _balance = lib.lookupFunction<_BalanceC, _BalanceDart>('nxc_balance'),
        _send = lib.lookupFunction<_SendC, _SendDart>('nxc_send');

  final _VersionDart _version;
  final _OpenDart _walletOpen;
  final _FreeHandleDart _walletFree;
  final _AddressDart _walletAddress;
  final _ClientNewDart _clientNew;
  final _FreeHandleDart _clientFree;
  final _BalanceDart _balance;
  final _SendDart _send;

  /// Why the last [tryLoad] failed (for a status message), or null.
  static String? lastLoadError;

  /// Loads libnexus_coin: [path], else $NEXUS_COIN_LIB, else the plain name
  /// (Android resolves it from the app's native libraries). Null if it is not there.
  static NxcLibrary? tryLoad({String? path}) {
    try {
      final name =
          path ?? Platform.environment['NEXUS_COIN_LIB'] ?? 'libnexus_coin.so';
      final lib = NxcLibrary._(ffi.DynamicLibrary.open(name));
      lastLoadError = null;
      return lib;
    } catch (e) {
      lastLoadError = e.toString();
      return null;
    }
  }

  String get version => _Mem.read(_version(), 64);

  /// Opens the wallet file (created private if missing). A damaged file throws and is never overwritten.
  NxcWallet openWallet(String path) {
    final p = _Mem.cstr(path);
    final err = _Mem.alloc(_errLen);
    try {
      final h = _walletOpen(p, err, _errLen);
      if (h.address == 0) {
        throw NxcException(nxcErrInvalid, _Mem.read(err, _errLen));
      }
      final out = _Mem.alloc(_addrLen);
      try {
        final rc = _walletAddress(h, out, _addrLen);
        if (rc != nxcOk) {
          _walletFree(h);
          throw NxcException(rc, 'cannot read the wallet address');
        }
        return NxcWallet._(this, h, _Mem.read(out, _addrLen));
      } finally {
        _Mem.release(out);
      }
    } finally {
      _Mem.release(p);
      _Mem.release(err);
    }
  }

  /// A client for ONE node you trust. [nodeId] is the node's public key (64 hex characters);
  /// it is checked right after the encrypted handshake, before any request is sent.
  NxcClient newClient(String nodeAddr, String nodeId) {
    final a = _Mem.cstr(nodeAddr);
    final i = _Mem.cstr(nodeId);
    final err = _Mem.alloc(_errLen);
    try {
      final h = _clientNew(a, i, err, _errLen);
      if (h.address == 0) {
        throw NxcException(nxcErrInvalid, _Mem.read(err, _errLen));
      }
      return NxcClient._(this, h);
    } finally {
      _Mem.release(a);
      _Mem.release(i);
      _Mem.release(err);
    }
  }
}

class NxcWallet {
  NxcWallet._(this._lib, this._h, this.address);

  final NxcLibrary _lib;
  final ffi.Pointer<ffi.Void> _h;
  bool _closed = false;

  /// 64 lowercase hex characters.
  final String address;

  void close() {
    if (_closed) return;
    _closed = true;
    _lib._walletFree(_h);
  }
}

class NxcClient {
  NxcClient._(this._lib, this._h);

  final NxcLibrary _lib;
  final ffi.Pointer<ffi.Void> _h;
  bool _closed = false;

  void _ensureOpen() {
    if (_closed) throw const NxcException(nxcErrInvalid, 'client is closed');
  }

  /// Confirmed balance of [address].
  int balance(String address) {
    _ensureOpen();
    final a = _Mem.cstr(address);
    final out = _Mem.alloc(8);
    final err = _Mem.alloc(_errLen);
    try {
      final value = out.cast<ffi.Uint64>();
      final rc = _lib._balance(_h, a, value, err, _errLen);
      if (rc != nxcOk) throw NxcException(rc, _Mem.read(err, _errLen));
      return value.value;
    } finally {
      _Mem.release(a);
      _Mem.release(out);
      _Mem.release(err);
    }
  }

  /// Signs with [wallet] (the secret key never leaves it) and hands the transfer to the node.
  /// Returning normally means the node accepted it; it counts once a miner puts it into a block.
  void send(NxcWallet wallet, String to, int amount) {
    _ensureOpen();
    if (wallet._closed) {
      throw const NxcException(nxcErrInvalid, 'wallet is closed');
    }
    if (amount <= 0) {
      throw const NxcException(nxcErrInvalid, 'amount must be positive');
    }
    final t = _Mem.cstr(to);
    final err = _Mem.alloc(_errLen);
    try {
      final rc = _lib._send(_h, wallet._h, t, amount, err, _errLen);
      if (rc != nxcOk) throw NxcException(rc, _Mem.read(err, _errLen));
    } finally {
      _Mem.release(t);
      _Mem.release(err);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _lib._clientFree(_h);
  }
}
