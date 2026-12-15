import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/models/file_storage.dart';

class _FakeMessengerService extends MessengerService {
  StreamSubscription<AppEvent>? _serviceEvents;
  final peerEvents = StreamController<List<Peer>>.broadcast();
  final messageEvents = StreamController<AppEvent>.broadcast();
  List<Peer> peerList = [];
  List<Peer> searchResults = [];
  List<GroupChat> groupList = [];
  final hiddenChats = <String>{};
  final deletedChats = <String>[];
  bool deleteSucceeds = true;
  final cleaned = <String>[];
  @override
  Future<List<StoredFile>> getPersonalFileStorage() async => [
    for (final id in ['detached', 'shared'])
      if (!cleaned.contains(id))
        StoredFile.fromJson({
          'file_id': id,
          'filename': '$id.txt',
          'chunk_count': 0,
          'chunk_bytes': 0,
          'local_path': '/tmp/$id.txt',
          'can_delete': true,
          'referenced': id == 'shared',
        }),
  ];
  @override
  Future<void> deletePersonalDownloads(List<String> ids) async =>
      cleaned.addAll(ids);
  final history = <String, ChatMessage>{};
  final previewRequests = <Set<String>>[];
  bool failPreviews = false;
  final pendingHistory = <String, Completer<List<ChatMessage>>>{};

  @override
  String get currentUsername => 'me';

  @override
  String get currentUserId => 'my-key';

  String identity = 'me:my-key';
  @override
  String get currentPeerKey => identity;

  void receive(ChatMessage message) {
    markMessageUnread(message);
    messageEvents.add(MessageEvent(message));
  }

  @override
  List<Peer> get peers => peerList;

  @override
  List<Peer> getPeers() => peerList;

  @override
  List<GroupChat> getGroups() => groupList;

  @override
  Set<String> getHiddenChatIds() => Set.of(hiddenChats);

  @override
  bool deleteChat(String chatId) {
    if (!deleteSucceeds) return false;
    deletedChats.add(chatId);
    hiddenChats.add(chatId);
    history.remove(chatId);
    return true;
  }

  @override
  Stream<List<Peer>> get peersStream => peerEvents.stream;

  @override
  Stream<AppEvent> get events {
    _serviceEvents ??= super.events.listen(messageEvents.add);
    return messageEvents.stream;
  }

  @override
  List<Peer> searchPeers(String query) => searchResults;

  @override
  void refreshPeers() => peerEvents.add(peerList);

  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage([?history[peerId]]);

  @override
  Future<Map<String, ChatMessage>> getChatPreviews(
    Iterable<String> chatIds,
  ) async {
    final ids = chatIds.toSet();
    previewRequests.add(ids);
    if (failPreviews) throw const HistoryReadException();
    final result = <String, ChatMessage>{
      for (final id in ids) id: ?history[id],
    };
    for (final id in ids) {
      final pending = pendingHistory.remove(id);
      if (pending == null) continue;
      final rows = await pending.future;
      if (rows.isEmpty) {
        result.remove(id);
      } else {
        result[id] = rows.last;
      }
    }
    return result;
  }

  @override
  void dispose() {
    _serviceEvents?.cancel();
    peerEvents.close();
    messageEvents.close();
    super.dispose();
  }
}

ChatMessage _message(
  Peer peer,
  String text,
  String timestamp, {
  String? from,
  String? chatId,
}) => ChatMessage(
  from: from ?? peer.displayLogin,
  chatId: chatId ?? peer.key,
  text: text,
  timestamp: DateTime.parse(timestamp),
);

List<String> _peerOrder(WidgetTester tester) => tester
    .widgetList<ListTile>(find.byType(ListTile))
    .map((tile) => (tile.key! as ValueKey<String>).value)
    .where((id) => id != savedMessagesChatId)
    .toList();

void main() {
  late _FakeMessengerService service;
  final alice = Peer(login: 'Alice', signatureKey: 'alice-key');
  final bob = Peer(login: 'Bob:bob-key', signatureKey: 'bob-key');
  final charlie = Peer(login: 'Charlie', online: true);

  setUp(() => service = _FakeMessengerService());
  tearDown(() => service.dispose());

  Future<void> showHome(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
    await tester.pumpAndSettle();
  }

  Future<void> selectDelete(
    WidgetTester tester,
    String chatId, {
    bool secondary = false,
  }) async {
    final tile = find.byKey(ValueKey(chatId));
    if (secondary) {
      await tester.tap(tile, buttons: kSecondaryMouseButton);
    } else {
      await tester.longPress(tile);
    }
    await tester.pumpAndSettle();
    expect(find.byType(ChatScreen), findsNothing);
    expect(find.text('Delete chat'), findsOneWidget);
    await tester.tap(find.text('Delete chat'));
    await tester.pumpAndSettle();
    expect(find.text('Delete chat?'), findsOneWidget);
    expect(service.deletedChats, isEmpty);
  }

  Finder unread(String chatId) => find.byKey(ValueKey('unread:$chatId'));

  testWidgets('failed preview batch keeps cached messages and offers retry', (
    tester,
  ) async {
    service.peerList = [alice];
    final old = _message(alice, 'Cached', '2026-01-01');
    service.rememberMessagePreview(alice.key, old);
    service.markMessageUnread(old);
    service.failPreviews = true;
    await showHome(tester);
    expect(find.text('Cached'), findsOneWidget);
    expect(service.messagePreviews[alice.key], same(old));
    expect(service.hasUnreadMessages(alice.key), isTrue);
    service.failPreviews = false;
    service.history[alice.key] = _message(alice, 'Restored', '2026-01-02');
    await tester.tap(find.byTooltip('Retry loading previews'));
    await tester.pumpAndSettle();
    expect(find.text('Restored'), findsOneWidget);
    expect(find.byTooltip('Retry loading previews'), findsNothing);
    expect(service.previewRequests, hasLength(2));
  });

  for (final total in [100, 1000]) {
    testWidgets(
      '$total conversations use one request and build only visible rows',
      (tester) async {
        service.peerList = List.generate(total, (i) => Peer(login: 'peer-$i'));
        for (final peer in service.peerList) {
          service.history[peer.key] = _message(peer, 'Preview', '2026-01-01');
        }
        await showHome(tester);
        expect(service.previewRequests.single, hasLength(total + 1));
        expect(service.messagePreviews, hasLength(total));
        expect(find.byType(ListTile).evaluate().length, lessThan(32));
        service.searchResults = [service.peerList.last];
        await tester.enterText(find.byType(TextField), 'peer-${total - 1}');
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey('peer-${total - 1}')), findsOneWidget);
        expect(service.previewRequests, hasLength(1));
      },
    );
  }

  testWidgets(
    'group previews show the exact author and time and sort across restart',
    (tester) async {
      final alias = Peer(
        login: 'alice',
        signatureKey: 'two',
        customName: 'Second',
      );
      service.peerList = [
        Peer(login: 'alice', signatureKey: 'one', customName: 'First'),
        alias,
      ];
      service.groupList = [
        GroupChat(uid: 'g1', name: 'Alpha'),
        GroupChat(uid: 'g2', name: 'Zeta'),
      ];
      final time = DateTime(2026, 1, 1, 14, 55);
      final old = ChatMessage(
        from: 'me',
        authorKey: service.currentPeerKey,
        chatId: 'g1',
        text: 'Hi',
        timestamp: time.subtract(const Duration(hours: 1)),
        msgId: 'old',
      );
      final latest = ChatMessage(
        from: 'alice',
        authorKey: alias.key,
        chatId: 'g2',
        text: 'Hello',
        timestamp: time,
        msgId: 'new',
      );
      service.history.addAll({'g1': old, 'g2': latest});
      for (var restart = 0; restart < 2; restart++) {
        await showHome(tester);
        expect(service.previewRequests.last, {
          savedMessagesChatId,
          'g1',
          'g2',
          ...service.peerList.map((p) => p.key),
        });
        expect(find.text('Second: Hello'), findsOneWidget);
        expect(find.text('You: Hi'), findsOneWidget);
        expect(find.text('14:55'), findsOneWidget);
        expect(_peerOrder(tester).take(2), ['g2', 'g1']);
        await tester.pumpWidget(const SizedBox());
      }
      await showHome(tester);
      service.receive(_message(alias, 'Later', '2026-01-03', chatId: 'g1'));
      await tester.pumpAndSettle();
      expect(_peerOrder(tester).take(2), ['g1', 'g2']);
    },
  );

  testWidgets(
    'new signing key clears the home screen and rejects late history',
    (tester) async {
      service.peerList = [alice, bob];
      service.groupList = [GroupChat(uid: 'old', name: 'Private group')];
      final pending = Completer<List<ChatMessage>>();
      final old = _message(alice, 'Private chat', '2026-01-02');
      service.history[alice.key] = old;
      service.history[savedMessagesChatId] = _message(
        alice,
        'Private saved',
        '2026-01-02',
        chatId: savedMessagesChatId,
      );
      await showHome(tester);
      expect(find.text('Private saved'), findsOneWidget);
      expect(find.text('Private chat'), findsOneWidget);
      expect(find.text('Private group'), findsOneWidget);
      service.pendingHistory[bob.key] = pending;
      service.messageEvents.add(
        MessageEvent(_message(alice, 'legacy', '2026-01-03', chatId: '')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'private search');
      await tester.pumpAndSettle();
      service.history.clear();
      service.groupList.clear();
      service.forgetMessagePreview(alice.key);
      service.forgetMessagePreview(savedMessagesChatId);
      service.identity = 'me:different-key';
      service.refreshAccount();
      pending.complete([_message(bob, 'Late private chat', '2026-01-03')]);
      await tester.pumpAndSettle();
      expect(find.text('private search'), findsNothing);
      expect(find.textContaining('Private'), findsNothing);
      expect(find.text('Late private chat'), findsNothing);
      expect(service.messagePreviews, isEmpty);
      expect(
        service.previewRequests.where((ids) => ids.contains(bob.key)),
        hasLength(3),
      );
    },
  );

  testWidgets(
    'incoming peer and group messages show dots without changing presence',
    (tester) async {
      service.peerList = [alice, charlie];
      service.groupList = [GroupChat(uid: 'group-id', name: 'Friends')];
      await showHome(tester);
      expect(unread(alice.key), findsNothing);
      service.receive(_message(alice, 'Hello', '2026-11-29T10:00:00Z'));
      service.receive(
        _message(charlie, 'Online hello', '2026-11-29T10:01:00Z'),
      );
      service.receive(
        _message(
          alice,
          'Group hello',
          '2026-11-29T10:02:00Z',
          chatId: 'group-id',
        ),
      );
      await tester.pumpAndSettle();
      for (final id in [alice.key, charlie.key, 'group-id']) {
        expect(unread(id), findsOneWidget);
        expect(tester.getSize(unread(id)), const Size(10, 10));
        expect(
          find.descendant(of: unread(id), matching: find.byType(Text)),
          findsNothing,
        );
      }
      expect(find.text('online'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('group-id')));
      await tester.pumpAndSettle();
      expect(service.hasUnreadMessages('group-id'), isFalse);
      expect(service.hasUnreadMessages(alice.key), isTrue);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(unread('group-id'), findsNothing);
      expect(unread(alice.key), findsOneWidget);
    },
  );

  testWidgets('history and own message identities do not mark chats unread', (
    tester,
  ) async {
    service.peerList = [alice];
    service.history[alice.key] = _message(
      alice,
      'Old history',
      '2026-11-29T09:00:00Z',
    );
    await showHome(tester);
    expect(unread(alice.key), findsNothing);
    for (final sender in ['me', 'my-key', 'me:my-key']) {
      service.receive(
        _message(alice, 'Sent', '2026-11-29T10:00:00Z', from: sender),
      );
    }
    await tester.pumpAndSettle();
    expect(unread(alice.key), findsNothing);
    service.receive(_message(alice, 'Incoming', '2026-11-29T10:01:00Z'));
    service.receive(
      _message(
        alice,
        'Reply from another device',
        '2026-11-29T10:02:00Z',
        from: 'me',
      ),
    );
    await tester.pumpAndSettle();
    expect(unread(alice.key), findsOneWidget);
  });

  testWidgets(
    'unread survives rebuilding home and clears only in the visible active chat',
    (tester) async {
      service.peerList = [alice, bob];
      service.receive(_message(alice, 'Unread', '2026-11-29T10:00:00Z'));
      await showHome(tester);
      expect(unread(alice.key), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await showHome(tester);
      expect(unread(alice.key), findsOneWidget);
      await tester.tap(find.byKey(ValueKey(alice.key)));
      await tester.pumpAndSettle();
      expect(service.hasUnreadMessages(alice.key), isFalse);

      expect(service.activeChat.chatId, alice.key);

      service.receive(_message(alice, 'Visible', '2026-11-29T10:01:00Z'));
      service.receive(_message(bob, 'Other chat', '2026-11-29T10:02:00Z'));
      await tester.pumpAndSettle();
      expect(service.hasUnreadMessages(alice.key), isFalse);
      expect(service.hasUnreadMessages(bob.key), isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(service.activeChat.chatId, isNull);
      service.receive(_message(alice, 'In background', '2026-11-29T10:03:00Z'));
      await tester.pumpAndSettle();
      expect(service.hasUnreadMessages(alice.key), isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(service.hasUnreadMessages(alice.key), isFalse);
      expect(service.activeChat.chatId, alice.key);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(service.activeChat.chatId, isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(service.activeChat.chatId, isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(service.activeChat.chatId, alice.key);

      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) =>
                ChatScreen(service: service, peerId: bob.key, peerName: 'Bob'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(service.hasUnreadMessages(bob.key), isFalse);
      expect(service.activeChat.chatId, bob.key);
      service.receive(_message(alice, 'Covered chat', '2026-11-29T10:04:00Z'));
      await tester.pumpAndSettle();
      expect(service.hasUnreadMessages(alice.key), isTrue);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(service.hasUnreadMessages(alice.key), isFalse);
      expect(service.activeChat.chatId, alice.key);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(service.activeChat.chatId, isNull);
      expect(unread(alice.key), findsNothing);
      expect(unread(bob.key), findsNothing);
    },
  );

  testWidgets(
    'cached preview appears before history and an empty response clears it',
    (tester) async {
      service.peerList = [alice];
      service.rememberMessagePreview(
        alice.key,
        _message(alice, 'Cached preview', '2026-11-29T10:00:00Z'),
      );
      final pending = Completer<List<ChatMessage>>();
      service.pendingHistory[alice.key] = pending;
      await showHome(tester);
      expect(find.text('Cached preview'), findsOneWidget);
      pending.complete([]);
      await tester.pumpAndSettle();
      expect(find.text('Cached preview'), findsNothing);
      expect(service.messagePreviews, isEmpty);
    },
  );

  testWidgets('delayed empty history cannot clear a newer live preview', (
    tester,
  ) async {
    service.peerList = [alice];
    final pending = Completer<List<ChatMessage>>();
    service.pendingHistory[alice.key] = pending;
    await showHome(tester);
    service.messageEvents.add(
      MessageEvent(_message(alice, 'New arrival', '2026-11-29T10:00:00Z')),
    );
    await tester.pumpAndSettle();
    pending.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('New arrival'), findsOneWidget);
    expect(service.messagePreviews[alice.key]!.text, 'New arrival');
  });

  testWidgets('long press offers deletion and cancellation keeps history', (
    tester,
  ) async {
    service.peerList = [alice];
    service.history[alice.key] = _message(
      alice,
      'Keep me',
      '2026-11-25T10:00:00Z',
    );
    await showHome(tester);
    await selectDelete(tester, alice.key);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(service.deletedChats, isEmpty);
    expect(find.text('Keep me'), findsOneWidget);
    expect(find.byKey(ValueKey(alice.key)), findsOneWidget);
  });

  testWidgets('deleted peer stays hidden after refresh and reopening home', (
    tester,
  ) async {
    service.peerList = [alice, bob];
    service.history[alice.key] = _message(
      alice,
      'Old history',
      '2026-11-25T10:00:00Z',
    );
    await showHome(tester);
    await selectDelete(tester, alice.key);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(service.deletedChats, [alice.key]);
    expect(service.history[alice.key], isNull);
    expect(_peerOrder(tester), [bob.key]);
    service.refreshPeers();
    service.messageEvents.add(
      MessageEvent(_message(alice, 'Queued old event', '2026-11-25T10:00:00Z')),
    );
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [bob.key]);
    await tester.pumpWidget(const SizedBox());
    await showHome(tester);
    expect(_peerOrder(tester), [bob.key]);
    service.hiddenChats.remove(alice.key);
    service.messageEvents.add(
      MessageEvent(_message(alice, 'New message', '2026-11-25T11:00:00Z')),
    );
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [alice.key, bob.key]);
    expect(find.text('New message'), findsOneWidget);
    expect(find.text('Old history'), findsNothing);
  });

  testWidgets('secondary click deletes a group without deleting other chats', (
    tester,
  ) async {
    service.peerList = [alice];
    service.groupList = [GroupChat(uid: 'group-id', name: 'Friends')];
    await showHome(tester);
    await selectDelete(tester, 'group-id', secondary: true);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(service.deletedChats, ['group-id']);
    expect(find.text('Friends'), findsNothing);
    expect(find.byKey(ValueKey(alice.key)), findsOneWidget);
    service.refreshPeers();
    service.messageEvents.add(
      MessageEvent(_message(alice, 'Hello', '2026-11-25T11:00:00Z')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Friends'), findsNothing);
    service.hiddenChats.remove('group-id');
    service.messageEvents.add(
      MessageEvent(
        _message(
          alice,
          'Group message',
          '2026-11-25T12:00:00Z',
          chatId: 'group-id',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Friends'), findsOneWidget);
  });

  testWidgets(
    'chat cleanup offers detached files and requires a separate confirmation',
    (tester) async {
      service.peerList = [alice];
      await showHome(tester);
      await selectDelete(tester, alice.key);
      expect(
        find.textContaining('Downloaded files stay in Data and Storage'),
        findsOneWidget,
      );
      expect(
        find.textContaining('unless another chat uses them'),
        findsOneWidget,
      );
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(service.cleaned, isEmpty);
      await tester.tap(find.text('Manage files'));
      await tester.pumpAndSettle();
      expect(find.text('Files from deleted chats'), findsOneWidget);
      expect(find.text('detached.txt'), findsOneWidget);
      expect(find.text('shared.txt'), findsNothing);
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(service.cleaned, isEmpty);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(service.cleaned, ['detached']);
    },
  );

  testWidgets('failed deletion keeps the conversation and reports the error', (
    tester,
  ) async {
    service.peerList = [alice];
    service.deleteSucceeds = false;
    await showHome(tester);
    await selectDelete(tester, alice.key, secondary: true);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey(alice.key)), findsOneWidget);
    expect(find.text('Failed to delete chat. Try again.'), findsOneWidget);
    expect(service.hiddenChats, isEmpty);
  });

  testWidgets('deleted chats can be found again through an explicit search', (
    tester,
  ) async {
    service.peerList = [alice];
    service.searchResults = [alice];
    service.hiddenChats.add(alice.key);
    await showHome(tester);
    expect(find.byKey(const ValueKey(savedMessagesChatId)), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Alice');
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey(alice.key)), findsOneWidget);
    await selectDelete(tester, alice.key);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey(alice.key)), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey(savedMessagesChatId)), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Alice');
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey(alice.key)), findsOneWidget);
  });

  testWidgets('pending preview cannot restore history after deletion', (
    tester,
  ) async {
    service.peerList = [alice];
    service.searchResults = [alice];
    final pending = Completer<List<ChatMessage>>();
    service.pendingHistory[alice.key] = pending;
    await showHome(tester);
    await selectDelete(tester, alice.key);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    pending.complete([
      _message(alice, 'Deleted preview', '2026-11-25T12:00:00Z'),
    ]);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Alice');
    await tester.pumpAndSettle();
    expect(find.text('Deleted preview'), findsNothing);
    expect(find.text('No messages yet'), findsOneWidget);
  });

  testWidgets('loads last messages and sorts by full timestamp, then name', (
    tester,
  ) async {
    final delta = Peer(login: 'Delta');
    final echo = Peer(login: 'Echo');
    service.peerList = [charlie, echo, alice, delta, bob];
    service.history[alice.key] = _message(
      alice,
      'Previous day',
      '2026-09-19T23:59:00Z',
    );
    service.history[bob.key] = _message(
      bob,
      'Latest message',
      '2026-09-20T10:30:00+03:00',
    );
    service.history[delta.key] = _message(
      delta,
      'Same instant',
      '2026-09-20T07:30:00Z',
    );

    await showHome(tester);

    expect(_peerOrder(tester), [
      bob.key,
      delta.key,
      alice.key,
      charlie.key,
      echo.key,
    ]);
    expect(find.text('Latest message'), findsOneWidget);
    expect(find.text('Previous day'), findsOneWidget);
    expect(find.text('No messages yet'), findsNWidgets(2));
    expect(service.peerList.first, charlie);
    expect(service.previewRequests.single, {
      savedMessagesChatId,
      alice.key,
      bob.key,
      charlie.key,
      delta.key,
      echo.key,
    });
  });

  testWidgets('deleting a failed message refreshes the chat preview', (
    tester,
  ) async {
    service.peerList = [alice];
    service.history[alice.key] = _message(
      alice,
      'Failed latest message',
      '2026-11-27T12:00:00Z',
    );
    await showHome(tester);
    expect(find.text('Failed latest message'), findsOneWidget);

    service.history[alice.key] = _message(
      alice,
      'Earlier message',
      '2026-11-27T11:00:00Z',
    );
    service.messageEvents.add(MessageDeletedEvent(alice.key, 'failed'));
    await tester.pumpAndSettle();
    expect(find.text('Failed latest message'), findsNothing);
    expect(find.text('Earlier message'), findsOneWidget);

    service.history.remove(alice.key);
    service.messageEvents.add(MessageDeletedEvent(alice.key, 'earlier'));
    await tester.pumpAndSettle();
    expect(find.text('Earlier message'), findsNothing);
    expect(find.text('No messages yet'), findsOneWidget);
  });

  testWidgets('incoming and outgoing events reorder chats; old events do not', (
    tester,
  ) async {
    service.peerList = [alice, bob];
    service.history[alice.key] = _message(
      alice,
      'Initial',
      '2026-09-20T10:00:00Z',
    );
    await showHome(tester);

    service.messageEvents.add(
      MessageEvent(_message(bob, 'Incoming', '2026-09-20T10:01:00Z')),
    );
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [bob.key, alice.key]);
    expect(find.text('Incoming'), findsOneWidget);

    service.messageEvents.add(
      MessageEvent(
        _message(alice, 'Outgoing', '2026-09-20T10:02:00Z', from: 'me'),
      ),
    );
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [alice.key, bob.key]);
    expect(find.text('Outgoing'), findsOneWidget);

    service.messageEvents.add(
      MessageEvent(_message(alice, 'Delayed', '2026-09-20T09:00:00Z')),
    );
    service.messageEvents.add(
      MessageEvent(
        _message(
          bob,
          'Group message',
          '2026-09-20T10:03:00Z',
          chatId: 'group-id',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [alice.key, bob.key]);
    expect(find.text('Outgoing'), findsOneWidget);
    expect(find.text('Incoming'), findsOneWidget);
    expect(find.text('Delayed'), findsNothing);
    expect(find.text('Group message'), findsNothing);
    expect(service.previewRequests.single, {
      savedMessagesChatId,
      alice.key,
      bob.key,
    });
  });

  testWidgets('a pending history read cannot overwrite a newer event', (
    tester,
  ) async {
    service.peerList = [alice, bob];
    final pending = Completer<List<ChatMessage>>();
    service.pendingHistory[alice.key] = pending;
    await showHome(tester);

    service.messageEvents.add(
      MessageEvent(_message(alice, 'Live', '2026-09-20T10:02:00Z')),
    );
    await tester.pumpAndSettle();
    pending.complete([
      _message(alice, 'Stale history', '2026-09-20T10:00:00Z'),
    ]);
    await tester.pumpAndSettle();

    expect(_peerOrder(tester), [alice.key, bob.key]);
    expect(find.text('Live'), findsOneWidget);
    expect(find.text('Stale history'), findsNothing);
  });

  testWidgets('loads new peers without reloading history on presence updates', (
    tester,
  ) async {
    service.peerList = [alice];
    await showHome(tester);
    service.history[bob.key] = _message(
      bob,
      'Discovered chat',
      '2026-09-20T10:00:00Z',
    );
    service.peerList = [alice, bob];
    service.refreshPeers();
    await tester.pumpAndSettle();

    expect(_peerOrder(tester), [bob.key, alice.key]);
    expect(find.text('Discovered chat'), findsOneWidget);
    service.peerList = [bob, alice];
    service.refreshPeers();
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [bob.key, alice.key]);
    expect(service.previewRequests, [
      {savedMessagesChatId, alice.key},
      {bob.key},
    ]);
  });

  testWidgets('search results load previews and continue receiving updates', (
    tester,
  ) async {
    service.peerList = [alice];
    service.searchResults = [alice, bob];
    service.history[bob.key] = _message(
      bob,
      'Found chat',
      '2026-09-20T10:00:00Z',
    );
    await showHome(tester);
    await tester.enterText(find.byType(TextField), 'some search');
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [bob.key, alice.key]);
    expect(find.text('Found chat'), findsOneWidget);

    service.refreshPeers();
    service.messageEvents.add(
      MessageEvent(_message(alice, 'Search update', '2026-09-20T11:00:00Z')),
    );
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [alice.key, bob.key]);

    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [alice.key]);
    expect(find.text('Search update'), findsOneWidget);
  });

  testWidgets('refresh reloads the latest saved messages', (tester) async {
    service.peerList = [alice, bob];
    service.history[alice.key] = _message(
      alice,
      'Initial',
      '2026-09-20T10:00:00Z',
    );
    await showHome(tester);
    service.history[bob.key] = _message(
      bob,
      'Saved later',
      '2026-09-20T11:00:00Z',
    );

    final refresh = tester
        .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
        .show();
    await tester.pumpAndSettle();
    await refresh;

    expect(_peerOrder(tester), [bob.key, alice.key]);
    expect(find.text('Saved later'), findsOneWidget);
  });

  testWidgets('legacy events use stored chat identity rather than sender', (
    tester,
  ) async {
    service.peerList = [alice, bob];
    await showHome(tester);
    service.history[bob.key] = _message(
      bob,
      'Legacy outgoing',
      '2026-09-20T11:00:00Z',
      from: 'me',
      chatId: '',
    );
    service.messageEvents.add(MessageEvent(service.history[bob.key]!));
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [bob.key, alice.key]);
    expect(find.text('Legacy outgoing'), findsOneWidget);

    service.messageEvents.add(
      MessageEvent(
        _message(alice, 'Unrelated group', '2026-09-20T12:00:00Z', chatId: ''),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Unrelated group'), findsNothing);
    expect(_peerOrder(tester), [bob.key, alice.key]);
  });

  testWidgets('legacy events refresh chats hidden by the search filter', (
    tester,
  ) async {
    service.peerList = [alice, bob];
    service.searchResults = [alice];
    await showHome(tester);
    await tester.enterText(find.byType(TextField), 'Alice');
    await tester.pumpAndSettle();
    service.history[bob.key] = _message(
      bob,
      'Hidden update',
      '2026-09-20T11:00:00Z',
      from: 'me',
      chatId: '',
    );
    service.messageEvents.add(MessageEvent(service.history[bob.key]!));
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [alice.key]);

    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(_peerOrder(tester), [bob.key, alice.key]);
    expect(find.text('Hidden update'), findsOneWidget);
  });

  testWidgets('shows one-line attachment previews and strips reply metadata', (
    tester,
  ) async {
    service.peerList = [alice, bob];
    service.history[alice.key] = ChatMessage(
      from: alice.displayLogin,
      chatId: alice.key,
      text: '',
      timestamp: DateTime.utc(2026, 9, 20),
      files: [FileMeta(fileId: 'file', filename: 'report.pdf')],
    );
    service.history[bob.key] = _message(
      bob,
      FormattedMessageText.encodeReply(
        author: 'me',
        preview: 'Quoted',
        body: 'Answer\nSecond line',
      ),
      '2026-09-20T11:00:00Z',
    );
    await showHome(tester);

    expect(find.text('[File: report.pdf]'), findsOneWidget);
    expect(find.text('Answer'), findsOneWidget);
    final preview = tester.widget<Text>(find.text('Answer'));
    expect(preview.maxLines, 1);
    expect(preview.overflow, TextOverflow.ellipsis);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ignores pending history after the home screen is disposed', (
    tester,
  ) async {
    service.peerList = [alice];
    final pending = Completer<List<ChatMessage>>();
    service.pendingHistory[alice.key] = pending;
    await showHome(tester);
    await tester.pumpWidget(const SizedBox());
    pending.complete([_message(alice, 'Too late', '2026-09-20T10:00:00Z')]);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
