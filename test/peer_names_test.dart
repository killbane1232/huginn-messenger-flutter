import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';

class _Messenger extends MessengerService {
  List<Peer> localPeers = [Peer(login: 'alice', signatureKey: 'key')];
  final updates = StreamController<AppEvent>.broadcast();
  final peerUpdates = StreamController<List<Peer>>.broadcast();
  final sent = <({String to, String text})>[];
  bool saveSucceeds = true;
  bool withMessage = false;

  @override
  List<Peer> get peers => localPeers;
  @override
  List<Peer> getPeers() => peers;
  @override
  List<GroupChat> getGroups() => [];
  @override
  Stream<AppEvent> get events => updates.stream;
  @override
  Stream<List<Peer>> get peersStream => peerUpdates.stream;
  @override
  bool setPeerName(String peerKey, String name) {
    if (!saveSucceeds) return false;
    localPeers = peers
        .map(
          (p) => Peer.fromJson({
            ...p.toJson(),
            if (p.key == peerKey) 'custom_name': name,
          }),
        )
        .toList();
    updates.add(PeersEvent(peers));
    peerUpdates.add(peers);
    return true;
  }

  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage(
    withMessage
        ? [
            ChatMessage(
              from: 'alice:key',
              chatId: 'alice:key',
              text: 'Original message',
              msgId: 'original',
              timestamp: DateTime(2026, 12, 9),
            ),
          ]
        : [],
  );
  @override
  bool sendMessage(
    String to,
    String text, {
    int ttl = 0,
    String? replyToMessageId,
  }) {
    sent.add((to: to, text: text));
    return true;
  }

  @override
  void dispose() {
    updates.close();
    peerUpdates.close();
    super.dispose();
  }
}

void main() {
  late _Messenger service;
  setUp(() => service = _Messenger());
  tearDown(() => service.dispose());

  test('name preserves identity and searches by either name or login', () {
    service.setPeerName('alice:key', 'Алиса 🐦');
    final peer = service.peers.single;
    expect(Peer.fromJson(peer.toJson()).displayName, 'Алиса 🐦');
    expect(peer.key, 'alice:key');
    expect(peer.displayLogin, 'alice');
    expect(service.searchPeers(' АЛИСА '), [peer]);
    expect(service.searchPeers('ALICE'), [peer]);
    expect(
      Peer.fromJson({'login': 'legacy', 'signature_key': 'key'}).displayName,
      'legacy',
    );
  });

  test(
    'namesakes retain separate identities and ambiguous logins stay unaliased',
    () {
      final first = Peer(
        login: 'alice',
        signatureKey: 'one',
        customName: 'First',
      );
      final second = Peer(
        login: 'alice',
        signatureKey: 'two',
        customName: 'Second',
      );
      final peers = [first, second];
      expect(Peer.findByIdentity(peers, 'alice:two'), second);
      expect(
        Peer.findByIdentity(peers, 'alice', preferredKey: 'alice:two'),
        second,
      );
      expect(Peer.findByIdentity(peers, 'alice'), isNull);
    },
  );

  testWidgets(
    'rename from chat menu, update open chat, cancel, fail and reset',
    (tester) async {
      await tester.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
      await tester.pumpAndSettle();
      await tester.longPress(find.byKey(const ValueKey('alice:key')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename peer'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('peer-name-input')),
        '  Алиса 🐦  ',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Алиса 🐦'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('alice:key')));
      await tester.pumpAndSettle();
      expect(find.text('Алиса 🐦'), findsOneWidget);
      // Simulate a name arriving from another device while this chat stays open.
      service.setPeerName('alice:key', 'Alice from tablet');
      await tester.pumpAndSettle();
      expect(find.text('Alice from tablet'), findsOneWidget);
      await tester.tap(find.byTooltip('Rename peer'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('peer-name-input')),
        'Cancelled',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(service.peers.single.customName, 'Alice from tablet');
      await tester.tap(find.byTooltip('Rename peer'));
      await tester.pumpAndSettle();
      service.saveSucceeds = false;
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Could not save name. Try again.'), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget);
      service.saveSucceeds = true;
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsOneWidget);
      expect(service.peers.single.customName, '');
    },
  );

  testWidgets('private name is displayed but never sent in reply or forward', (
    tester,
  ) async {
    service.withMessage = true;
    service.setPeerName('alice:key', 'Private Alice');
    await tester.pumpWidget(
      MaterialApp(
        home: ChatScreen(
          service: service,
          peerId: 'alice:key',
          peerName: 'alice',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Private Alice'), findsOneWidget);
    await tester.longPress(find.text('Original message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reply'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Answer');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    expect(service.sent.single.to, 'alice:key');
    expect(service.sent.single.text, isNot(contains('Private Alice')));
    expect(
      FormattedMessageText.parse(service.sent.single.text).reply!.author,
      'alice',
    );
    await tester.longPress(find.text('Original message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forward'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved Messages'));
    await tester.pumpAndSettle();
    expect(service.sent.last.to, savedMessagesChatId);
    expect(
      FormattedMessageText.parse(service.sent.last.text).forwardedFrom,
      'alice',
    );
    expect(service.sent.last.text, isNot(contains('Private Alice')));
  });
}
