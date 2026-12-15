import 'dart:convert';

import 'chat_message.dart';

/// The native core may save a failed message locally for manual retry even
/// when no delivery has been queued. Such a message already has an ID.
enum SendStatus { queued, savedForRetry, rejected }

class SendResult {
  const SendResult.queued([this.message])
    : status = SendStatus.queued,
      error = '';
  const SendResult.rejected(this.error)
    : status = SendStatus.rejected,
      message = null;
  SendResult.savedForRetry(ChatMessage saved)
    : status = SendStatus.savedForRetry,
      message = saved,
      error = saved.sendError;

  final SendStatus status;
  final ChatMessage? message;
  final String error;

  String get messageId => message?.msgId ?? '';
  bool get queued => status == SendStatus.queued;
  bool get saved => status != SendStatus.rejected;

  factory SendResult.fromResponse(String response) {
    try {
      final data = jsonDecode(response) as Map<String, dynamic>;
      final status = data['status'];
      if (status != 'ok' && status != 'failed') {
        return SendResult.rejected(
          data['error'] as String? ?? 'Failed to queue message',
        );
      }
      final raw = data['message'] as Map<String, dynamic>?;
      // Older cores returned a bare success or status=ok with the failure
      // stored only in message.send_error.
      if (raw == null &&
          status == 'ok' &&
          data['message_id'] == null &&
          data['send_error'] == null) {
        return const SendResult.queued();
      }
      final message = ChatMessage.fromJson({
        ...?raw,
        if ((raw?['msg_id'] as String? ?? '').isEmpty)
          'msg_id': data['message_id'],
        if ((raw?['send_error'] as String? ?? '').isEmpty)
          'send_error':
              data['send_error'] ??
              (status == 'failed' ? 'Failed to queue message' : ''),
      });
      if (message.sendFailed && message.msgId.isEmpty) {
        return SendResult.rejected(message.sendError);
      }
      return message.sendFailed
          ? SendResult.savedForRetry(message)
          : SendResult.queued(message);
    } on Object {
      return const SendResult.rejected(
        'Invalid response while queuing message',
      );
    }
  }
}
