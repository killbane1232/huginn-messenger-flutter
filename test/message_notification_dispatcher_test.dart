import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/chat_message.dart';
import 'package:huginn_messenger/src/models/group_chat.dart';
import 'package:huginn_messenger/src/models/peer.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/message_notification_dispatcher.dart';
import 'package:huginn_messenger/src/services/messenger_service.dart';

class _Preferences extends FrontendDatabase {
  final values = <String, String>{};

  @override
  Future<Map<String, String>> readCache(String scope) async => Map.of(values);
  @override
  Future<void> writeCache(String scope, Map<String, String> data) async =>
      values.addAll(data);
}

class InboxService extends MessengerService {
  InboxService() : super(frontendDatabase: _Preferences());
  final pending = <ChatMessage>[];
  final acknowledged = <String>[];
  final notified = <String>{};
  final unread = <String>[];
  final read = <String>[];
  int generation = 1;
  int pages = 0;
  bool failAck = false;
  List<Peer> localPeers = [];
  List<GroupChat> groups = [];
  @override
  bool get isReady => true;
  @override
  int get runtimeGeneration => generation;
  @override
  String get currentPeerKey => 'me:mine';
  @override
  String get currentUserId => 'my-id';
  @override
  String get currentUsername => 'me';
  @override
  List<Peer> get peers => localPeers;
  @override
  List<GroupChat> getGroups() => groups;
  @override
  List<ChatMessage> pendingNotifications() {
    pages++;
    return pending.take(64).toList();
  }

  @override
  Future<void> acknowledgeNotifications(List<String> ids) async {
    if (failAck) throw StateError('test');
    for (final id in ids) {
      acknowledgeNotification(id);
    }
  }

  @override
  void acknowledgeNotification(String id) {
    acknowledged.add(id);
    pending.removeWhere((m) => m.msgId == id);
  }

  @override
  bool wasMessageNotified(String key) =>
      notified.contains(key) || super.wasMessageNotified(key);
  @override
  bool markMessageForNotification(String key) => notified.add(key);
  @override
  void markMessageUnread(ChatMessage message) => unread.add(message.chatId);
  @override
  void markChatRead(String chatId) => read.add(chatId);
  @override
  void rememberMessagePreview(String chatId, ChatMessage message) {}
}

ChatMessage message(
  String id, {
  String chatId = 'alice:key',
  String text = 'hello',
}) => ChatMessage.fromJson({
  'msg_id': id,
  'from': 'alice',
  'chat_id': chatId,
  'text': text,
  'timestamp': DateTime.now().toUtc().toIso8601String(),
});

void main() {
  test(
    'spoilers, quoted text and attachment names stay out of system previews',
    () async {
      final service = InboxService();
      addTearDown(service.dispose);
      await service.notificationPreferences.load();
      final body = message('body', text: 'Read **this** ||hidden||');
      final reply = message(
        'reply',
        text: '> ↩ Alice\n> ||quoted||\n\nAnswer ||secret||',
      );
      service.pending.addAll([
        body,
        reply,
        ChatMessage(
          from: 'alice',
          chatId: 'alice:key',
          msgId: 'file',
          text: '',
          files: [FileMeta(fileId: 'file', filename: 'private.txt')],
          timestamp: DateTime.now(),
        ),
        message('invite', text: 'You were invited to group chat: Team'),
      ]);
      final shown = <String>[];
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async =>
                      shown.add(text),
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(shown, [
        'Read this [Spoiler]',
        'Answer [Spoiler]',
        '[File]',
        'Group invitation · Team',
      ]);
      expect(
        shown.join(),
        isNot(matches(RegExp(r'hidden|quoted|secret|private|\|\||↩'))),
      );
      await service.notificationPreferences.setShowPreviews(false);
      service.appearanceSettings.language = 'ru';
      service.pending.addAll([
        message('private', text: 'entire body'),
        message(
          'another-invite',
          text: 'You were invited to group chat: Another team',
        ),
      ]);
      dispatcher.wake();
      await Future<void>.delayed(Duration.zero);
      expect(shown.skip(4), ['Новое сообщение', 'Новое сообщение']);
      expect(service.pending, isEmpty);
    },
  );

  test(
    'the same contact in two groups and a DM has three distinct titles',
    () async {
      final service = InboxService()
        ..groups = [
          GroupChat(uid: 'one', name: 'Family'),
          GroupChat(uid: 'two', name: 'Work'),
        ]
        ..localPeers = [
          Peer(login: 'alice', signatureKey: 'key', customName: 'Ali'),
        ]
        ..pending.addAll([
          message('1', chatId: 'one'),
          message('2', chatId: 'two'),
          message('3'),
        ]);
      addTearDown(service.dispose);
      final shown = <String, String>{};
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async {
                    shown[chatId] = peerName;
                  },
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(shown, {
        'one': 'Family · Ali',
        'two': 'Work · Ali',
        'alice:key': 'Ali',
      });
    },
  );

  test(
    'a permission refresh gates wakeups and replays only unacknowledged IDs',
    () async {
      final service = InboxService()..pending.add(message('1'));
      addTearDown(service.dispose);
      var enabled = false;
      var count = 0;
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => enabled,
              present:
                  ({required chatId, required peerName, required text}) async {
                    count++;
                  },
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(service.acknowledged, isEmpty);
      enabled = true;
      dispatcher.ready();
      await Future<void>.delayed(Duration.zero);
      expect(service.acknowledged, ['1']);
      dispatcher.pauseForPermissionCheck();
      service.pending.add(message('2'));
      dispatcher.wake();
      await Future<void>.delayed(Duration.zero);
      enabled = false;
      dispatcher.ready();
      await Future<void>.delayed(Duration.zero);
      expect(count, 1);
      expect(service.pending.single.msgId, '2');
      enabled = true;
      dispatcher.ready();
      await Future<void>.delayed(Duration.zero);
      expect(count, 2);
      expect(service.acknowledged, ['1', '2']);
    },
  );

  test(
    'private and group alerts use the signed author even when my login matches',
    () async {
      final service = InboxService()
        ..localPeers = [
          Peer(login: 'me', signatureKey: 'other', customName: 'Another me'),
        ];
      addTearDown(service.dispose);
      for (final chat in ['me:other', 'group']) {
        for (final key in ['me:mine', 'me:other']) {
          service.pending.add(
            ChatMessage(
              chatId: chat,
              from: 'me',
              authorKey: key,
              text: key,
              msgId: '$chat-$key',
              timestamp: DateTime.now(),
            ),
          );
        }
      }
      final shown = <String>[];
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async {
                    shown.add('$chatId $peerName');
                  },
              dismiss: (_) async {},
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(shown, ['me:other Another me', 'group Another me']);
      expect(service.unread, ['me:other', 'group']);
      expect(service.pending, isEmpty);
    },
  );

  test(
    'notification uses the private name of the exact peer, not its namesake',
    () async {
      final service = InboxService()
        ..localPeers = [
          Peer(login: 'alice', signatureKey: 'key', customName: 'Алиса'),
          Peer(
            login: 'alice',
            signatureKey: 'other',
            customName: 'Другой контакт',
          ),
        ]
        ..pending.add(message('named'));
      final shown = <String>[];
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async {
                    shown.add(peerName);
                  },
              dismiss: (_) async {},
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(shown, ['Алиса']);
    },
  );
  test(
    'visible chat is consumed without an alert; background messages alert',
    () async {
      final service = InboxService();
      final owner = Object();
      service.activeChat.show(owner, 'alice:key');
      service.pending.add(message('visible'));
      final shown = <String>[];
      final dismissed = <String>[];
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async {
                    shown.add(chatId);
                  },
              dismiss: (chatId) async => dismissed.add(chatId),
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(dismissed, ['alice:key']);
      expect(shown, isEmpty);
      expect(service.acknowledged, ['visible']);
      expect(service.notified, {'visible'});
      expect(service.unread, isEmpty);
      expect(service.read, ['alice:key']);

      service.activeChat.hide(owner);
      service.pending.add(message('background'));
      dispatcher.wake();
      await Future<void>.delayed(Duration.zero);
      expect(shown, ['alice:key']);
      expect(service.unread, ['alice:key']);
      expect(service.acknowledged, ['visible', 'background']);

      service.activeChat.show(owner, 'alice:key');
      await Future<void>.delayed(Duration.zero);
      expect(dismissed, ['alice:key', 'alice:key']);
      expect(shown, ['alice:key']);
    },
  );

  test(
    'group suppression uses chat identity and preserves other chats',
    () async {
      final service = InboxService();
      service.activeChat.show(Object(), 'group-id');
      service.pending.addAll([
        message('group', chatId: 'group-id'),
        message('direct'),
        message('other-group', chatId: 'other-group-id'),
      ]);
      final shown = <String>[];
      final dismissed = <String>[];
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async {
                    shown.add(chatId);
                  },
              dismiss: (chatId) async => dismissed.add(chatId),
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(dismissed, ['group-id']);
      expect(shown, ['alice:key', 'other-group-id']);
      expect(service.pending, isEmpty);
    },
  );

  test(
    'a deferred alert cannot block consumption of a later opened chat',
    () async {
      final service = InboxService()
        ..pending.addAll([message('first'), message('read', chatId: 'bob')]);
      addTearDown(service.dispose);
      final owner = Object();
      var enabled = false;
      final shown = <String>[];
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => enabled,
              present:
                  ({required chatId, required peerName, required text}) async {
                    shown.add(chatId);
                  },
              dismiss: (_) async {},
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      service.activeChat.show(owner, 'bob');
      await Future<void>.delayed(Duration.zero);
      service.activeChat.hide(owner);
      expect(service.acknowledged, ['read']);
      expect(service.pending.single.msgId, 'first');
      enabled = true;
      dispatcher.wake();
      await Future<void>.delayed(Duration.zero);
      expect(shown, ['alice:key']);
      expect(service.unread, ['alice:key']);
      expect(service.pending, isEmpty);
    },
  );

  test(
    'visible IDs beyond a full disabled inbox page are acknowledged without spinning',
    () async {
      final seen = message('seen', chatId: 'group');
      final unseen = message('newer', chatId: 'group');
      final service = InboxService()
        ..pending.addAll([
          ...List.generate(64, (i) => message('other-$i')),
          seen,
          unseen,
        ]);
      addTearDown(service.dispose);
      var enabled = false;
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => enabled,
              present:
                  ({
                    required chatId,
                    required peerName,
                    required text,
                  }) async {},
              dismiss: (_) async {},
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(service.pages, 1);
      await service.acknowledgeReadMessages('group', [
        seen,
        seen,
        service.pending.first,
      ]);
      expect(service.acknowledged, ['seen']);
      expect(service.pending, contains(unseen));
      enabled = true;
      dispatcher.wake();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(service.unread.where((id) => id == 'group'), hasLength(1));
      expect(service.pending, isEmpty);
    },
  );

  test(
    'failed batch acknowledgement retries by ID without replaying the notification',
    () async {
      final seen = message('seen');
      final service = InboxService()
        ..pending.add(seen)
        ..failAck = true;
      addTearDown(service.dispose);
      await service.acknowledgeReadMessages(seen.chatId, [seen]);
      expect(service.pending, contains(seen));
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async {
                    fail('read alert');
                  },
              dismiss: (_) async {},
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(service.acknowledged, ['seen']);
      expect(service.unread, isEmpty);
    },
  );

  test(
    'read messages are consumed even when notifications are disabled',
    () async {
      final service = InboxService()..pending.add(message('visible'));
      service.activeChat.show(Object(), 'alice:key');
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => false,
              present: ({required chatId, required peerName, required text}) async {
                fail(
                  'An already visible message must not generate a notification',
                );
              },
              dismiss: (_) async {},
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(service.acknowledged, ['visible']);
      expect(service.pending, isEmpty);
    },
  );

  test(
    'opening a chat clears an in-flight alert before newer background alerts',
    () async {
      final service = InboxService()..pending.add(message('first'));
      final owner = Object();
      final presenting = Completer<void>();
      final operations = <String>[];
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async {
                    operations.add('show:$chatId');
                    await presenting.future;
                  },
              dismiss: (chatId) async => operations.add('dismiss:$chatId'),
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(operations, ['show:alice:key']);
      service.activeChat.show(owner, 'alice:key');
      service.activeChat.hide(owner);
      service.pending.add(message('second'));
      dispatcher.wake();
      presenting.complete();
      for (var i = 0; i < 10 && service.pending.isNotEmpty; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(operations, [
        'show:alice:key',
        'dismiss:alice:key',
        'show:alice:key',
      ]);
      expect(service.acknowledged, ['first', 'second']);
    },
  );

  test('cleanup failures retry without blocking another chat', () async {
    final service = InboxService()..pending.add(message('other'));
    service.activeChat.show(Object(), 'group-id');
    var attempts = 0;
    var shown = 0;
    final dispatcher =
        MessageNotificationDispatcher(
            service,
            notificationsEnabled: () => true,
            present:
                ({required chatId, required peerName, required text}) async {
                  shown++;
                },
            dismiss: (_) async {
              attempts++;
              if (attempts == 1) throw StateError('cleanup unavailable');
            },
          )
          ..start()
          ..ready();
    addTearDown(dispatcher.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(shown, 1);
    expect(service.pending, isEmpty);
    expect(attempts, 2);
  });

  test(
    'a failed old cleanup cannot remove a new background notification',
    () async {
      final service = InboxService();
      final owner = Object();
      service.activeChat.show(owner, 'alice:key');
      var cleanupAvailable = false;
      final operations = <String>[];
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async {
                    operations.add('show:$chatId');
                    cleanupAvailable = true;
                  },
              dismiss: (chatId) async {
                if (!cleanupAvailable) throw StateError('cleanup unavailable');
                operations.add('dismiss:$chatId');
              },
            )
            ..start()
            ..ready();
      addTearDown(dispatcher.dispose);
      await Future<void>.delayed(Duration.zero);
      service.activeChat.hide(owner);
      service.pending.add(message('background'));
      dispatcher.wake();
      for (var i = 0; i < 10 && service.pending.isNotEmpty; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(operations, ['show:alice:key']);
      dispatcher.wake();
      await Future<void>.delayed(Duration.zero);
      expect(operations, ['show:alice:key']);
      service.activeChat.show(owner, 'alice:key');
      await Future<void>.delayed(Duration.zero);
      expect(operations, ['show:alice:key', 'dismiss:alice:key']);
    },
  );

  test(
    'failed platform notification stays pending and retries without a widget',
    () async {
      final service = InboxService()..pending.add(message('one'));
      var fail = true;
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => true,
              present:
                  ({required chatId, required peerName, required text}) async {
                    if (fail) {
                      throw StateError('platform temporarily unavailable');
                    }
                  },
            )
            ..start()
            ..ready();
      await Future<void>.delayed(Duration.zero);
      expect(service.acknowledged, isEmpty);
      expect(service.notified, isEmpty);
      fail = false;
      dispatcher.wake();
      await Future<void>.delayed(Duration.zero);
      expect(service.acknowledged, ['one']);
      dispatcher.dispose();
    },
  );

  test('one wake drains an inbox larger than the native event queue', () async {
    final service = InboxService();
    service.pending.addAll(List.generate(250, (i) => message('$i')));
    var shown = 0;
    final dispatcher =
        MessageNotificationDispatcher(
            service,
            notificationsEnabled: () => true,
            present:
                ({required chatId, required peerName, required text}) async {
                  shown++;
                },
          )
          ..start()
          ..ready();
    for (var i = 0; i < 10 && service.pending.isNotEmpty; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(shown, 250);
    expect(service.acknowledged.length, 250);
    expect(service.pending, isEmpty);
    dispatcher.dispose();
  });

  test(
    'disabled notifications retain messages for a later permission grant',
    () async {
      final service = InboxService()..pending.add(message('one'));
      var enabled = false;
      var shown = 0;
      final dispatcher =
          MessageNotificationDispatcher(
              service,
              notificationsEnabled: () => enabled,
              present:
                  ({required chatId, required peerName, required text}) async {
                    shown++;
                  },
            )
            ..start()
            ..ready();
      await Future<void>.delayed(Duration.zero);
      expect(service.acknowledged, isEmpty);
      enabled = true;
      dispatcher.ready();
      await Future<void>.delayed(Duration.zero);
      expect(shown, 1);
      expect(service.pending, isEmpty);
      dispatcher.dispose();
    },
  );
}
