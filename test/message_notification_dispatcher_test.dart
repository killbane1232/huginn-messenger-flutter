import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/chat_message.dart';
import 'package:huginn_messenger/src/models/group_chat.dart';
import 'package:huginn_messenger/src/models/peer.dart';
import 'package:huginn_messenger/src/services/message_notification_dispatcher.dart';
import 'package:huginn_messenger/src/services/messenger_service.dart';

class InboxService extends MessengerService {
  final pending = <ChatMessage>[];
  final acknowledged = <String>[];
  final notified = <String>{};
  int generation = 1;
  @override
  bool get isReady => true;
  @override
  int get runtimeGeneration => generation;
  @override
  String get currentUserId => 'my-id';
  @override
  String get currentUsername => 'me';
  @override
  List<Peer> get peers => [];
  @override
  List<GroupChat> getGroups() => [];
  @override
  List<ChatMessage> pendingNotifications() => pending.take(64).toList();
  @override
  void acknowledgeNotification(String id) {
    acknowledged.add(id);
    pending.removeWhere((m) => m.msgId == id);
  }

  @override
  bool wasMessageNotified(String key) => notified.contains(key);
  @override
  bool markMessageForNotification(String key) => notified.add(key);
  @override
  void markMessageUnread(ChatMessage message) {}
  @override
  void rememberMessagePreview(String chatId, ChatMessage message) {}
}

ChatMessage message(String id) => ChatMessage.fromJson({
  'msg_id': id,
  'from': 'alice',
  'chat_id': 'alice:key',
  'text': 'hello',
  'timestamp': DateTime.now().toUtc().toIso8601String(),
});

void main() {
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
