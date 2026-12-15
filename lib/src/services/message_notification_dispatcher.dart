import 'dart:async';

import '../models/peer.dart';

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
    Future<void> Function(String chatId)? dismiss,
    bool Function()? notificationsEnabled,
  }) : _present = present ?? NotificationService.showMessageNotification,
       _dismiss = dismiss ?? NotificationService.dismissChatNotifications,
       _notificationsEnabled =
           notificationsEnabled ??
           (() => NotificationService.notificationsEnabled);

  final MessageNotificationPresenter _present;
  final Future<void> Function(String chatId) _dismiss;
  final bool Function() _notificationsEnabled;
  final _chatsToDismiss = <String>{};

  final MessengerService service;
  bool _running = false;
  bool _pending = false;
  bool _ready = false;
  bool _disposed = false;

  void start() {
    service.onNotificationWake = wake;
    service.activeChat.addListener(_activeChatChanged);
    _activeChatChanged();
  }

  void ready() {
    _ready = true;
    _activeChatChanged();
  }

  void _activeChatChanged() {
    final chatId = service.activeChat.chatId;
    if (chatId != null) _chatsToDismiss.add(chatId);
    wake();
  }

  Future<void> _dismissOpenedChats() async {
    for (final chatId in _chatsToDismiss.toList()) {
      if (_disposed) return;
      _chatsToDismiss.remove(chatId);
      try {
        await _dismiss(chatId);
      } catch (error) {
        // Retry on the next event/resume without blocking other notifications.
        _chatsToDismiss.add(chatId);
        Zone.current.print('Message notification cleanup deferred: $error');
      }
    }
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
      while (_pending && !_disposed) {
        _pending = false;
        await _dismissOpenedChats();
        if (!service.isReady ||
            service.runtimeGeneration != generation ||
            _disposed) {
          return;
        }
        final messages = service.pendingNotifications();
        var retained = 0;
        for (final message in messages) {
          if (service.runtimeGeneration != generation || _disposed) return;
          if (message.isHidden) {
            service.acknowledgeNotification(message.msgId);
            continue;
          }
          final own = service.isOwnMessage(message);
          if (!own && !service.wasMessageNotified(message.msgId)) {
            final chatId = message.chatId.isEmpty
                ? message.from
                : message.chatId;
            if (service.activeChat.chatId == chatId) {
              service.rememberMessagePreview(chatId, message);
              service.markChatRead(chatId);
              service.markMessageForNotification(message.msgId);
              service.acknowledgeNotification(message.msgId);
              continue;
            }
            if (!_notificationsEnabled()) {
              // Keep this alert for a later permission grant, but continue to
              // consume read entries further down the same SQLite page.
              retained++;
              continue;
            }
            var name = message.from.split(':').first;
            for (final group in service.getGroups()) {
              if (group.uid == chatId) name = group.name;
            }
            final peer = Peer.findByIdentity(
              service.peers,
              message.authorKey.isEmpty ? message.from : message.authorKey,
              preferredKey: chatId,
            );
            if (peer != null) name = peer.displayName;
            final text = message.text.isNotEmpty
                ? message.text
                : message.files.isNotEmpty
                ? '[File]'
                : '';
            service.markMessageUnread(message);
            service.rememberMessagePreview(chatId, message);
            if (text.isNotEmpty) {
              // A new background alert replaces the old one. A failed cleanup
              // from an earlier visit must not later remove this new alert.
              _chatsToDismiss.remove(chatId);
              await _present(chatId: chatId, peerName: name, text: text);
              // Opening a chat can race a platform notification already in flight.
              // Clear it before presenting the next (possibly background) message.
              await _dismissOpenedChats();
            }
            if (service.runtimeGeneration != generation || _disposed) return;
            service.markMessageForNotification(message.msgId);
          }
          service.acknowledgeNotification(message.msgId);
        }
        // Advance only after making progress. A full page of retained
        // notifications must not spin while permissions are disabled.
        if (messages.length == 64 && retained < messages.length) {
          _pending = true;
        }
        if (_pending) await Future<void>.delayed(Duration.zero);
      }
    } catch (error, stack) {
      // Keep the durable entry; a later event or resume retries it.
      Zone.current.print('Message notification deferred: $error\n$stack');
    } finally {
      _running = false;
      // A replacement core may have become ready while a platform call awaited.
      if ((service.runtimeGeneration != generation || _pending) && !_disposed) {
        wake();
      }
    }
  }

  void dispose() {
    _disposed = true;
    service.activeChat.removeListener(_activeChatChanged);
    service.onNotificationWake = null;
  }
}
