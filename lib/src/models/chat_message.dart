import 'message_markdown.dart';

/// Local progress for an outgoing message. Placement is a storage receipt,
/// never a read or delivery receipt from another person's device.
enum MessageDelivery {
  queued('queued'),
  registered('registered'),
  placed('placed'),
  expiredUnconfirmed('expired_unconfirmed');

  const MessageDelivery(this.code);
  final String code;

  static MessageDelivery? parse(Object? value) =>
      values.where((status) => status.code == value).firstOrNull;
}

class GroupInvitation {
  final String uid, name, status;
  const GroupInvitation({
    required this.uid,
    required this.name,
    required this.status,
  });
  factory GroupInvitation.fromJson(Map<String, dynamic> json) =>
      GroupInvitation(
        uid: json['uid'] as String? ?? '',
        name: json['name'] as String? ?? '',
        status: json['status'] as String? ?? 'invalid',
      );
  Map<String, String> toJson() => {'uid': uid, 'name': name, 'status': status};
}

class ChatMessage {
  final GroupInvitation? groupInvitation;
  final int revision;
  final String revisionId;
  final DateTime? editedAt;
  final String authorKey;

  bool isNewerThan(ChatMessage other) =>
      revision > other.revision ||
      (revision == other.revision &&
          revisionId.compareTo(other.revisionId) > 0);

  static int compareHistory(ChatMessage a, ChatMessage b) {
    final byTime = a.timestamp.compareTo(b.timestamp);
    return byTime != 0 ? byTime : a.msgId.compareTo(b.msgId);
  }

  bool shouldReplace(ChatMessage other) {
    // A delayed history page must not reopen an invitation already answered.
    if (groupInvitation?.status != other.groupInvitation?.status) {
      return groupInvitation != null &&
          (other.groupInvitation == null ||
              other.groupInvitation!.status == 'pending' ||
              other.groupInvitation!.status == 'legacy');
    }
    if (revision != other.revision || revisionId != other.revisionId) {
      return isNewerThan(other);
    }
    // A retry starts a new queue attempt on the same message and revision.
    // Order by the core's monotonic clock, never by the stage or event order.
    if (deliveryUpdatedAt != other.deliveryUpdatedAt) {
      return deliveryUpdatedAt > other.deliveryUpdatedAt;
    }
    if (delivery != other.delivery) {
      return delivery != null && other.delivery == null;
    }
    return delivery == null && other.sendFailed && !sendFailed;
  }

  final String from;
  final String chatId;
  final String text;
  final DateTime timestamp;
  final String msgId;
  final List<FileMeta> files;
  final String sendError;
  final MessageDelivery? delivery;
  final int deliveryUpdatedAt;
  bool get deliveryUnconfirmed =>
      delivery == MessageDelivery.expiredUnconfirmed ||
      sendError == 'delivery_unconfirmed';
  final InlineKeyboardMarkup? replyMarkup;
  final Map<String, dynamic>? callbackQuery;
  final String replyToMessageId;
  final bool hidden;

  bool get isHidden => hidden || callbackQuery != null;

  bool get sendFailed => sendError.isNotEmpty || deliveryUnconfirmed;

  // The core exposes invitations as either the payload or its display text.
  bool get isGroupInvitation =>
      groupInvitation != null ||
      text.startsWith('__group_invite__:') ||
      text.startsWith('You were invited to group chat: ');

  String invitationLabel(String Function(String, String) t) {
    const prefix = 'You were invited to group chat: ';
    if (groupInvitation == null && text.startsWith(prefix)) {
      final group = text.substring(prefix.length);
      return t('Group invitation · $group', 'Приглашение в группу · $group');
    }
    final name = groupInvitation?.name ?? '';
    return switch (groupInvitation?.status) {
      'legacy' => t('Group invitation', 'Приглашение в группу'),
      'pending' => t('Invitation to $name', 'Приглашение в группу «$name»'),
      'accepted' => t('Joined $name', 'Вы вступили в группу «$name»'),
      'declined' => t(
        'Invitation to $name declined',
        'Приглашение в группу «$name» отклонено',
      ),
      'sent' => t('Invitation sent · $name', 'Приглашение отправлено · $name'),
      _ => t(
        'Invalid invitation. Ask for a new one.',
        'Приглашение недействительно. Запросите новое.',
      ),
    };
  }

  ChatMessage({
    this.groupInvitation,
    this.revision = 0,
    this.revisionId = '',
    this.editedAt,
    this.authorKey = '',
    required this.from,
    this.chatId = '',
    required this.text,
    required this.timestamp,
    this.msgId = '',
    this.files = const [],
    this.sendError = '',
    this.delivery,
    this.deliveryUpdatedAt = 0,
    this.replyMarkup,
    this.callbackQuery,
    this.replyToMessageId = '',
    this.hidden = false,
  });

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final filesList = <FileMeta>[];
    if (json['files'] != null) {
      for (final f in json['files'] as List) {
        filesList.add(FileMeta.fromJson(f as Map<String, dynamic>));
      }
    }
    final text = json['text'] as String? ?? '';
    // An older preview can still contain the wire payload. Treat it as
    // display-only until a fresh history row supplies the native decision.
    final legacy =
        text.startsWith('__group_invite__:') &&
        json['group_invitation'] == null;
    return ChatMessage(
      groupInvitation: legacy
          ? const GroupInvitation(uid: '', name: '', status: 'legacy')
          : json['group_invitation'] is Map<String, dynamic>
          ? GroupInvitation.fromJson(
              json['group_invitation'] as Map<String, dynamic>,
            )
          : null,
      revision: json['revision'] as int? ?? 0,
      revisionId: json['revision_id'] as String? ?? '',
      editedAt: DateTime.tryParse(json['edited_at'] as String? ?? ''),
      authorKey: json['author_key'] as String? ?? '',
      from: json['from'] as String? ?? '',
      chatId: json['chat_id'] as String? ?? '',
      text: legacy ? '' : text,
      timestamp: json['timestamp'] != null
          ? DateTime.tryParse(json['timestamp'] as String) ?? DateTime.now()
          : DateTime.now(),
      msgId: json['msg_id'] as String? ?? '',
      files: filesList,
      sendError: json['send_error'] as String? ?? '',
      delivery: MessageDelivery.parse(json['delivery_status']),
      deliveryUpdatedAt: json['delivery_updated_at'] as int? ?? 0,
      replyMarkup: json['reply_markup'] is Map<String, dynamic>
          ? InlineKeyboardMarkup.fromJson(
              json['reply_markup'] as Map<String, dynamic>,
            )
          : null,
      callbackQuery: json['callback_query'] as Map<String, dynamic>?,
      replyToMessageId:
          (json['reply_parameters'] as Map<String, dynamic>?)?['message_id']
              as String? ??
          '',
      hidden: json['hidden'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    if (groupInvitation != null) 'group_invitation': groupInvitation!.toJson(),
    'revision': revision,
    if (revisionId.isNotEmpty) 'revision_id': revisionId,
    if (editedAt != null) 'edited_at': editedAt!.toIso8601String(),
    if (authorKey.isNotEmpty) 'author_key': authorKey,
    'from': from,
    'chat_id': chatId,
    'text': text,
    'timestamp': timestamp.toIso8601String(),
    'msg_id': msgId,
    if (replyMarkup != null) 'reply_markup': replyMarkup!.toJson(),
    if (callbackQuery != null) 'callback_query': callbackQuery,
    if (replyToMessageId.isNotEmpty)
      'reply_parameters': {'message_id': replyToMessageId},
    if (hidden) 'hidden': true,
    if (sendError.isNotEmpty) 'send_error': sendError,
    'delivery_status': ?delivery?.code,
    if (deliveryUpdatedAt != 0) 'delivery_updated_at': deliveryUpdatedAt,
    if (files.isNotEmpty) 'files': files.map((file) => file.toJson()).toList(),
  };

  String localizedPreview(String Function(String, String) t) {
    if (isGroupInvitation) return invitationLabel(t);
    final textPreview = FormattedMessageText.makePreview(
      text,
      spoilerLabel: t('[Spoiler]', '[Спойлер]'),
    );
    if (textPreview.isNotEmpty || files.isEmpty) return textPreview;
    final filename = files.first.filename;
    return filename.isEmpty
        ? t('[File]', '[Файл]')
        : t('[File: $filename]', '[Файл: $filename]');
  }

  String get preview {
    if (isGroupInvitation) return invitationLabel((en, ru) => en);
    final body = FormattedMessageText.parse(text).body.trim();
    final textPreview = FormattedMessageText.makePreview(body);
    if (textPreview.isNotEmpty) return textPreview;
    if (files.isEmpty) return '';
    final filename = files.first.filename;
    return filename.isEmpty ? '[File]' : '[File: $filename]';
  }
}

class MessageReplyQuote {
  final String author;
  final String preview;

  const MessageReplyQuote({required this.author, required this.preview});
}

class FormattedMessageText {
  static const _replyPrefix = '> ↩ ';
  static const _forwardPrefix = '> ↪ Forwarded from ';

  final String body;
  final MessageReplyQuote? reply;
  final String? forwardedFrom;

  const FormattedMessageText({
    required this.body,
    this.reply,
    this.forwardedFrom,
  });

  factory FormattedMessageText.parse(String text) {
    if (text.startsWith(_replyPrefix)) {
      final authorEnd = text.indexOf('\n');
      if (authorEnd > _replyPrefix.length) {
        final previewStart = authorEnd + 1;
        final bodySeparator = text.indexOf('\n\n', previewStart);
        if (bodySeparator >= previewStart &&
            text.substring(previewStart, bodySeparator).startsWith('> ')) {
          return FormattedMessageText(
            body: text.substring(bodySeparator + 2),
            reply: MessageReplyQuote(
              author: text.substring(_replyPrefix.length, authorEnd),
              preview: text.substring(previewStart + 2, bodySeparator),
            ),
          );
        }
      }
    }

    if (text.startsWith(_forwardPrefix)) {
      final authorEnd = text.indexOf('\n\n');
      if (authorEnd > _forwardPrefix.length) {
        return FormattedMessageText(
          body: text.substring(authorEnd + 2),
          forwardedFrom: text.substring(_forwardPrefix.length, authorEnd),
        );
      }
    }

    return FormattedMessageText(body: text);
  }

  static String encodeReply({
    required String author,
    required String preview,
    required String body,
  }) {
    return '$_replyPrefix${_singleLine(author)}\n> ${makePreview(preview)}\n\n$body';
  }

  static String forward({required String author, required String body}) {
    return '$_forwardPrefix${_singleLine(author)}\n\n$body';
  }

  static String makePreview(String text, {String spoilerLabel = '[Спойлер]'}) {
    final parsed = FormattedMessageText.parse(text);
    final visible = MessageMarkdown.parse(
      parsed.body,
    ).plainText(hideSpoilers: true, spoilerLabel: spoilerLabel);
    final firstLine = visible.split(RegExp(r'\r?\n')).first.trim();
    final normalized = firstLine.replaceAll(RegExp(r'\s+'), ' ');
    final runes = normalized.runes.toList();
    if (runes.length <= 50) return normalized;
    return '${String.fromCharCodes(runes.take(49))}…';
  }

  static String _singleLine(String value) {
    return value.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  }
}

class FileMeta {
  final String fileId;
  final String filename;
  final String filePath;
  FileMeta({required this.fileId, this.filename = '', this.filePath = ''});

  factory FileMeta.fromJson(Map<String, dynamic> json) => FileMeta(
    fileId: json['file_id'] as String? ?? '',
    filename: json['filename'] as String? ?? '',
    filePath: json['file_path'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'file_id': fileId,
    'filename': filename,
    if (filePath.isNotEmpty) 'file_path': filePath,
  };

  String? resolveLocalPath(Map<String, String> downloadedPaths) {
    if (filePath.isNotEmpty) return filePath;
    return downloadedPaths[fileId];
  }
}

class InlineKeyboardButton {
  final String text;
  final String callbackData;

  const InlineKeyboardButton({required this.text, required this.callbackData});

  factory InlineKeyboardButton.fromJson(Map<String, dynamic> json) =>
      InlineKeyboardButton(
        text: json['text'] as String? ?? '',
        callbackData: json['callback_data'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
    'text': text,
    'callback_data': callbackData,
  };
}

class InlineKeyboardMarkup {
  final List<List<InlineKeyboardButton>> inlineKeyboard;

  const InlineKeyboardMarkup({required this.inlineKeyboard});

  factory InlineKeyboardMarkup.fromJson(Map<String, dynamic> json) =>
      InlineKeyboardMarkup(
        inlineKeyboard: (json['inline_keyboard'] as List? ?? [])
            .map(
              (row) => (row as List)
                  .map(
                    (button) => InlineKeyboardButton.fromJson(
                      button as Map<String, dynamic>,
                    ),
                  )
                  .toList(),
            )
            .toList(),
      );

  Map<String, dynamic> toJson() => {
    'inline_keyboard': inlineKeyboard
        .map((row) => row.map((button) => button.toJson()).toList())
        .toList(),
  };
}
