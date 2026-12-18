import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/wallet/nxc_wallet_backend.dart';
import 'package:nexus_studio/features/wallet/wallet_screen.dart';
import 'package:nexus_studio/services/nxc_ffi.dart';

class FakeBackend implements NxcBackend {
  FakeBackend({this.available = true, this.balanceValue = 150, this.sendError});

  @override
  final bool available;
  @override
  String? get unavailableReason => available ? null : 'fake: library missing';

  int balanceValue;
  NxcException? sendError;
  final sendCalls = <({String to, int amount, String node})>[];
  final myAddress = 'a' * 64;

  @override
  Future<String> address(String walletPath) async => myAddress;

  @override
  Future<int> balance(String walletPath, NxcNodeConfig node) async =>
      balanceValue;

  @override
  Future<void> send(
      String walletPath, NxcNodeConfig node, String to, int amount) async {
    if (sendError != null) throw sendError!;
    sendCalls.add((to: to, amount: amount, node: node.addr));
  }
}

class MemoryStore implements NxcWalletStore {
  MemoryStore([this.node]);
  NxcNodeConfig? node;

  @override
  String get walletPath => '/fake/wallet.key';

  @override
  Future<NxcNodeConfig?> loadNode() async => node;

  @override
  Future<void> saveNode(NxcNodeConfig n) async => node = n;
}

final _node = NxcNodeConfig(addr: '127.0.0.1:7001', nodeId: 'c' * 64);
final _bob = 'b' * 64;

Future<void> _pump(WidgetTester t, FakeBackend b, MemoryStore s) async {
  t.view.physicalSize = const Size(900, 3000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(home: WalletScreen(backend: b, store: s)));
  await t.pumpAndSettle();
}

Future<void> _fillSend(WidgetTester t, String to, String amount) async {
  await t.enterText(find.byKey(const Key('send_to')), to);
  await t.enterText(find.byKey(const Key('send_amount')), amount);
}

void main() {
  group('checks', () {
    test('addresses are 64 lowercase hex characters', () {
      expect(isValidNxcAddress('a' * 64), isTrue);
      expect(isValidNxcAddress('0123456789abcdef' * 4), isTrue);
      for (final bad in [
        '',
        'a' * 63,
        'a' * 65,
        'A' * 64,
        'g' * 64,
        ' ${'a' * 63}',
        'someone'
      ]) {
        expect(isValidNxcAddress(bad), isFalse, reason: bad);
      }
    });

    test('amounts are whole coins from 1 to the limit', () {
      expect(parseNxcAmount('1'), 1);
      expect(parseNxcAmount(' 25 '), 25);
      expect(parseNxcAmount('1000000000000'), nxcMaxAmount);
      for (final bad in [
        '',
        '0',
        '-5',
        '1.5',
        '1,5',
        'abc',
        '1e3',
        '1000000000001',
        '99999999999999',
        '١٢'
      ]) {
        expect(parseNxcAmount(bad), isNull, reason: bad);
      }
    });

    test('node settings are validated', () {
      expect(NxcNodeConfig.validate('203.0.113.5:7001', 'c' * 64), isNull);
      expect(NxcNodeConfig.validate('my-server.example.com:7001', 'C' * 64),
          isNull);
      expect(NxcNodeConfig.validate('[2001:db8::1]:7001', 'c' * 64), isNull);
      expect(NxcNodeConfig.validate('203.0.113.5', 'c' * 64), isNotNull);
      expect(NxcNodeConfig.validate('203.0.113.5:0', 'c' * 64), isNotNull);
      expect(NxcNodeConfig.validate('203.0.113.5:70000', 'c' * 64), isNotNull);
      expect(NxcNodeConfig.validate('host name:7001', 'c' * 64), isNotNull);
      expect(NxcNodeConfig.validate('203.0.113.5:7001', 'short'), isNotNull);
    });

    test('a saved node survives a round trip and bad data is ignored', () {
      final back = NxcNodeConfig.fromJson(_node.toJson())!;
      expect(back.addr, _node.addr);
      expect(back.nodeId, _node.nodeId);
      expect(NxcNodeConfig.fromJson({'addr': 'x', 'nodeId': 'y'}), isNull);
      expect(NxcNodeConfig.fromJson('nonsense'), isNull);
      expect(NxcNodeConfig.fromJson(null), isNull);
    });
  });

  group('wallet screen', () {
    testWidgets('without the library the wallet is switched off and says why',
        (t) async {
      await _pump(t, FakeBackend(available: false), MemoryStore(_node));
      expect(find.byKey(const Key('wallet_unavailable')), findsOneWidget);
      expect(find.textContaining('not installed'), findsOneWidget);
      expect(find.byKey(const Key('send_button')), findsNothing);
      expect(find.byKey(const Key('wallet_address')), findsNothing);
    });

    testWidgets('shows the address and the balance of the saved node',
        (t) async {
      await _pump(t, FakeBackend(), MemoryStore(_node));
      expect(find.text('a' * 64), findsOneWidget);
      expect(find.text('150 NXC'), findsOneWidget);
    });

    testWidgets(
        'sending is impossible until a node is saved, and saving it loads the balance',
        (t) async {
      final b = FakeBackend();
      final s = MemoryStore();
      await _pump(t, b, s);
      expect(
          t
              .widget<FilledButton>(find.byKey(const Key('send_button')))
              .onPressed,
          isNull);
      expect(find.text('—'), findsWidgets);

      await t.enterText(find.byKey(const Key('node_addr')), 'nonsense');
      await t.enterText(find.byKey(const Key('node_id')), 'c' * 64);
      await t.tap(find.byKey(const Key('save_node')));
      await t.pumpAndSettle();
      expect(t.widget<Text>(find.byKey(const Key('wallet_error'))).data,
          contains('host:port'));
      expect(s.node, isNull);

      await t.enterText(find.byKey(const Key('node_addr')), '127.0.0.1:7001');
      await t.tap(find.byKey(const Key('save_node')));
      await t.pumpAndSettle();
      expect(s.node?.addr, '127.0.0.1:7001');
      expect(find.text('150 NXC'), findsOneWidget);
      expect(
          t
              .widget<FilledButton>(find.byKey(const Key('send_button')))
              .onPressed,
          isNotNull);
    });

    testWidgets(
        'a transfer needs explicit confirmation and shows exactly what will happen',
        (t) async {
      final b = FakeBackend();
      await _pump(t, b, MemoryStore(_node));
      await _fillSend(t, _bob, '25');
      await t.tap(find.byKey(const Key('send_button')));
      await t.pumpAndSettle();
      expect(find.text(_bob), findsWidgets);
      expect(find.byKey(const Key('confirm_amount')), findsOneWidget);
      expect(find.text('Amount: 25 NXC'), findsOneWidget);
      expect(b.sendCalls, isEmpty,
          reason: 'nothing may be sent before the user confirms');

      await t.tap(find.byKey(const Key('confirm_send')));
      await t.pumpAndSettle();
      expect(b.sendCalls, hasLength(1));
      expect(b.sendCalls.single.to, _bob);
      expect(b.sendCalls.single.amount, 25);
      expect(b.sendCalls.single.node, '127.0.0.1:7001');
      expect(find.byKey(const Key('wallet_notice')), findsOneWidget);
      expect(find.textContaining('Accepted by the node'), findsOneWidget);
    });

    testWidgets('cancelling the confirmation sends nothing', (t) async {
      final b = FakeBackend();
      await _pump(t, b, MemoryStore(_node));
      await _fillSend(t, _bob, '25');
      await t.tap(find.byKey(const Key('send_button')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('cancel_send')));
      await t.pumpAndSettle();
      expect(b.sendCalls, isEmpty);
      expect(find.byKey(const Key('confirm_send')), findsNothing);
    });

    testWidgets('bad input is stopped before any dialog or network call',
        (t) async {
      final b = FakeBackend();
      await _pump(t, b, MemoryStore(_node));
      final cases = <List<String>>[
        ['someone', '5', 'Recipient address must be'],
        [_bob, '0', 'Amount must be'],
        [_bob, '1.5', 'Amount must be'],
        [_bob, '', 'Amount must be'],
        ['a' * 64, '5', 'own address'],
      ];
      for (final c in cases) {
        await _fillSend(t, c[0], c[1]);
        await t.tap(find.byKey(const Key('send_button')));
        await t.pumpAndSettle();
        expect(find.textContaining(c[2]), findsOneWidget, reason: c.toString());
        expect(find.byKey(const Key('confirm_send')), findsNothing);
      }
      expect(b.sendCalls, isEmpty);
    });

    testWidgets('the node\'s refusal is shown to the user', (t) async {
      final b = FakeBackend(
          sendError:
              const NxcException(nxcErrRejected, 'insufficient balance'));
      await _pump(t, b, MemoryStore(_node));
      await _fillSend(t, _bob, '999');
      await t.tap(find.byKey(const Key('send_button')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('confirm_send')));
      await t.pumpAndSettle();
      expect(find.textContaining('insufficient balance'), findsOneWidget);
      expect(find.byKey(const Key('wallet_notice')), findsNothing);
    });

    testWidgets('a node with the wrong key is reported as REFUSED', (t) async {
      final b =
          FakeBackend(sendError: const NxcException(nxcErrKeyMismatch, 'x'));
      await _pump(t, b, MemoryStore(_node));
      await _fillSend(t, _bob, '5');
      await t.tap(find.byKey(const Key('send_button')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('confirm_send')));
      await t.pumpAndSettle();
      expect(find.textContaining('REFUSED'), findsOneWidget);
      expect(find.textContaining('Nothing was sent'), findsOneWidget);
    });
  });
}
