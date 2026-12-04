import 'dart:async';

import 'messenger_service.dart';
import 'notification_service.dart';

/// Lives with the messenger runtime, independently of a mounted chat/window.
/// SQLite is authoritative; native events only wake this drain.
typedef MessageNotificationPresenter =
    Future<void> Function({
      required String chatId,
      required String peerName,
      required String text,
    });

class MessageNotificationDispatcher {
  MessageNotificationDispatcher(
    this.service, {
    MessageNotificationPresenter? present,
    bool Function()? notificationsEnabled,
  }) : _present = present ?? NotificationService.showMessageNotification,
       _notificationsEnabled =
           notificationsEnabled ??
           (() => NotificationService.notificationsEnabled);

  final MessageNotificationPresenter _present;
  final bool Function() _notificationsEnabled;

  final MessengerService service;
  bool _running = false;
  bool _pending = false;
  bool _ready = false;
  bool _disposed = false;

  void start() {
    service.onNotificationWake = wake;
  }

  void ready() {
    _ready = true;
    wake();
  }

  void wake() {
    if (_disposed) return;
    _pending = true;
    if (_ready && !_running) unawaited(_drain());
  }

  Future<void> _drain() async {
    _running = true;
    final generation = service.runtimeGeneration;
    try {
      while (_pending && service.isReady && !_disposed) {
        _pending = false;
        final messages = service.pendingNotifications();
        for (final message in messages) {
          if (service.runtimeGeneration != generation || _disposed) return;
          final username = service.currentUsername;
          final own =
              message.from == service.currentUserId ||
              message.from == username ||
              (username != null && message.from.startsWith('$username:'));
          if (!own && !service.wasMessageNotified(message.msgId)) {
            if (!_notificationsEnabled()) return;
            final chatId = message.chatId.isEmpty
                ? message.from
                : message.chatId;
            var name = message.from.split(':').first;
            for (final group in service.getGroups()) {
              if (group.uid == chatId) name = group.name;
            }
            for (final peer in service.peers) {
              if (peer.login == message.from || peer.key == message.from) {
                name = peer.displayLogin;
              }
            }
            final text = message.text.isNotEmpty
                ? message.text
                : message.files.isNotEmpty
                ? '[File]'
                : '';
            service.markMessageUnread(message);
            service.rememberMessagePreview(chatId, message);
            if (text.isNotEmpty) {
              await _present(chatId: chatId, peerName: name, text: text);
            }
            if (service.runtimeGeneration != generation || _disposed) return;
            service.markMessageForNotification(message.msgId);
          }
          service.acknowledgeNotification(message.msgId);
        }
        if (messages.length == 64) _pending = true;
        if (_pending) await Future<void>.delayed(Duration.zero);
      }
    } catch (error, stack) {
      // Keep the durable entry; a later event or resume retries it.
      Zone.current.print('Message notification deferred: $error\n$stack');
    } finally {
      _running = false;
      // A replacement core may have become ready while a platform call awaited.
      if (service.runtimeGeneration != generation && !_disposed) wake();
    }
  }

  void dispose() {
    _disposed = true;
    service.onNotificationWake = null;
  }
}
