import 'dart:convert';

import 'chat_message.dart';

/// An unsuccessful read has no authoritative information about messages or
/// read state. Never include SQL, file paths or conversation data in errors.
class HistoryReadException implements Exception {
  const HistoryReadException();
}

/// Messages are presented oldest first. [nextCursor] is opaque to the UI.
class HistoryPage {
  const HistoryPage(this.messages, {this.nextCursor});

  final List<ChatMessage> messages;
  final String? nextCursor;

  factory HistoryPage.decode(String response, {String? before}) {
    try {
      final data = jsonDecode(response) as Map<String, dynamic>;
      if (data.containsKey('error')) throw const HistoryReadException();
      final messages = _messages(data['messages']);
      final next = data['next_cursor'] as String?;
      final cursor = next == null || next.isEmpty ? null : next;
      if (cursor != null && (messages.isEmpty || cursor == before)) {
        throw const HistoryReadException();
      }
      return HistoryPage(messages.reversed.toList(), nextCursor: cursor);
    } catch (_) {
      throw const HistoryReadException();
    }
  }

  static Map<String, ChatMessage> decodePreviews(
    String response,
    Set<String> requested,
  ) {
    try {
      final data = jsonDecode(response) as Map<String, dynamic>;
      if (data.containsKey('error')) throw const HistoryReadException();
      final rows = data['previews'] as Map<String, dynamic>;
      final messages = <String, ChatMessage>{};
      for (final entry in rows.entries) {
        final message = _message(entry.value);
        if (!requested.contains(entry.key) || message.isHidden) {
          throw const HistoryReadException();
        }
        messages[entry.key] = message;
      }
      return messages;
    } catch (_) {
      throw const HistoryReadException();
    }
  }

  /// Legacy non-cursor methods also distinguish a valid [] from a failed read.
  static List<ChatMessage> decodeList(String response) {
    try {
      return _messages(jsonDecode(response));
    } catch (_) {
      throw const HistoryReadException();
    }
  }

  static List<ChatMessage> _messages(dynamic rows) =>
      (rows as List).map(_message).where((m) => !m.isHidden).toList();

  static ChatMessage _message(dynamic row) {
    if (row is! Map<String, dynamic> ||
        (row['msg_id'] as String).isEmpty ||
        DateTime.tryParse(row['timestamp'] as String) == null) {
      throw const HistoryReadException();
    }
    return ChatMessage.fromJson(row);
  }
}
