import 'dart:async';
import 'dart:io';
import 'package:flutter/widgets.dart';

import '../models/chat_message.dart';
import 'attachment_batch.dart';
import 'messenger_service.dart';

/// Drafts live only in this process. Do not copy unsent text or file paths to
/// the frontend cache, logs, backups or another account on the same device.
class ChatDrafts extends ChangeNotifier {
  final _entries = <({String? key, int? session, String chat}), ChatDraft>{};

  ChatDraft forChat(MessengerService service, String chat) {
    final key = service.currentPeerKey;
    // A core without a signing identity must not share drafts across restarts.
    final scope = (
      key: key,
      session: key == null || key.isEmpty ? service.runtimeGeneration : null,
      chat: chat,
    );
    return _entries.putIfAbsent(
      scope,
      () => ChatDraft._(
        chat,
        () => _entries.remove(scope),
        service.canReadDraftFile,
      ),
    );
  }

  /// Existing routes rebind to the new account even when the chat ID matches.
  void accountChanged() => notifyListeners();

  @override
  void dispose() {
    for (final draft in _entries.values.toList()) {
      draft._sending?.stopping = true;
    }
    _entries.clear();
    super.dispose();
  }
}

class DraftFile {
  DraftFile({required this.path, required this.name});
  final String path;
  final String name;
  bool unavailable = false;

  /// A picked document may be a temporary copy that has since been evicted.
  /// Test access without reading, copying or logging the contents.
  Future<bool> canRead() async {
    try {
      final file = File(path);
      if (!await file.exists()) return false;
      final reader = await file.open();
      await reader.close();
      return true;
    } catch (_) {
      return false;
    }
  }
}

class ChatDraft extends ChangeNotifier {
  ChatDraft._(this.chatId, this._remove, this._canRead);
  final Future<bool> Function(DraftFile) _canRead;
  final String chatId;
  final VoidCallback _remove;
  final input = TextEditingController();
  final files = <DraftFile>[];
  ChatMessage? _reply;
  AttachmentBatch? _sending;
  int _check = 0;
  bool _checking = false;
  bool _checkAfterSend = false;

  ChatMessage? get reply => _reply;
  set reply(ChatMessage? value) {
    _reply = value;
    notifyListeners();
  }

  AttachmentBatch? get sending => _sending;
  bool get empty => input.text.isEmpty && _reply == null && files.isEmpty;
  bool get checking => _checking;
  bool get unavailable => files.any((file) => file.unavailable);

  void addFiles(List<DraftFile> additions) {
    files.addAll(additions);
    notifyListeners();
  }

  void removeFile(DraftFile file) {
    files.remove(file);
    if (files.isEmpty) _cancelChecks();
    notifyListeners();
  }

  void _cancelChecks() {
    _check++;
    _checking = false;
  }

  Future<void> checkFiles({bool opening = false}) async {
    if (files.isEmpty) return;
    if (sending != null) {
      _checkAfterSend = true;
      return;
    }
    final check = ++_check;
    _checking = true;
    if (!opening) notifyListeners();
    for (final file in files.toList()) {
      final available = await _canRead(file);
      if (check != _check) return;
      file.unavailable = !available;
    }
    _checking = false;
    notifyListeners();
  }

  /// A new route can attach while a previous controller is waiting for the
  /// native send. Settle the original selection exactly once, in this draft.
  Future<AttachmentBatch> send(MessengerService service, String text) async {
    final selected = files.toList();
    final caption = input.text;
    final quote = _reply;
    final batch = _sending = AttachmentBatch([
      for (final file in selected)
        AttachmentTransfer(
          FileMeta(fileId: '', filename: file.name, filePath: file.path),
          text,
          replyTo: quote?.msgId,
        ),
    ]);
    try {
      await batch.run(service, chatId, notifyListeners);
    } finally {
      if (identical(_sending, batch)) {
        _sending = null;
        for (final (index, item) in batch.items.indexed) {
          // An error with a message ID is already in history. Retrying that
          // ID is the only safe way to send it again without a duplicate.
          if (item.persisted) files.remove(selected[index]);
        }
        if (files.isEmpty) {
          if (input.text == caption) input.clear();
          if (identical(_reply, quote)) _reply = null;
        } else if (hasListeners && _checkAfterSend) {
          unawaited(checkFiles());
        }
        _checkAfterSend = false;
        notifyListeners();
        _releaseIfEmpty();
      }
    }
    return batch;
  }

  void clear() {
    _cancelChecks();
    _sending?.stopping = true;
    _sending = null;
    _reply = null;
    files.clear();
    input.clear();
    notifyListeners();
    _releaseIfEmpty();
  }

  void detach() {
    if (hasListeners) return;
    _sending?.stopping = true;
    _cancelChecks();
    _releaseIfEmpty();
  }

  void _releaseIfEmpty() {
    if (hasListeners || !empty || sending != null) return;
    _remove();
    input.dispose();
    dispose();
  }
}
