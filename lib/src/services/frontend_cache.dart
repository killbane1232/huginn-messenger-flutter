import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../models/chat_message.dart';
import '../models/group_chat.dart';
import '../models/peer.dart';
import 'frontend_database.dart';

/// Persistent UI snapshots, scoped to a core database and local identity.
/// Core history, keys and delivery queues remain authoritative.
class FrontendCache {
  FrontendCache(this.database);

  final FrontendDatabase database;
  List<Peer> peers = [];
  List<GroupChat> groups = [];
  final Map<String, ChatMessage> previews = {};
  final Map<String, String> filePaths = {};
  final Set<String> hiddenChats = {};
  final Set<String> unreadChats = {};
  final Set<String> deletedMessages = {};
  final List<String> notifiedMessages = [];
  String? _scope;
  int _generation = 0;
  final _encoded = <String, String>{};
  final _dirty = <String, Map<String, String>>{};
  final _failed = <String, Map<String, String>>{};
  static const _previewPrefix = 'preview:';
  final _errors = <String, Object>{};
  Future<void>? _writing;

  Object? get lastError => _errors[_scope];
  String? get scope => _scope;

  static String scopeFor(String corePath, String userId, String username) =>
      sha256
          .convert(
            utf8.encode(
              jsonEncode([File(corePath).absolute.path, userId, username]),
            ),
          )
          .toString();

  Future<void> open(String scope) async {
    final generation = ++_generation;
    _scope = null;
    _clear();
    await flush();
    final values = await database.readCache(scope);
    if (generation != _generation) return;
    _encoded.addAll(values);
    List<dynamic> list(String key) => jsonDecode(values[key] ?? '[]') as List;
    Map<String, dynamic> map(String key) =>
        jsonDecode(values[key] ?? '{}') as Map<String, dynamic>;
    // Presence must be confirmed by the live core after each launch.
    peers = list('peers')
        .map(
          (value) => Peer.fromJson({
            ...value as Map<String, dynamic>,
            'online': false,
          }),
        )
        .toList();
    groups = list('groups')
        .map((value) => GroupChat.fromJson(value as Map<String, dynamic>))
        .toList();
    previews.addAll(
      map('previews').map(
        (key, value) =>
            MapEntry(key, ChatMessage.fromJson(value as Map<String, dynamic>)),
      ),
    );
    for (final entry in values.entries) {
      if (!entry.key.startsWith(_previewPrefix)) continue;
      final id = entry.key.substring(_previewPrefix.length);
      previews[id] = ChatMessage.fromJson(
        jsonDecode(entry.value) as Map<String, dynamic>,
      );
    }
    filePaths.addAll(map('file_paths').cast<String, String>());
    hiddenChats.addAll(list('hidden_chats').cast<String>());
    unreadChats.addAll(list('unread_chats').cast<String>());
    unreadChats.removeAll(hiddenChats);
    deletedMessages.addAll(list('deleted_messages').cast<String>());
    notifiedMessages.addAll(list('notified_messages').cast<String>());
    _scope = scope;
    for (final entry in previews.entries) {
      if (entry.value.groupInvitation?.status == 'legacy') {
        savePreview(entry.key);
      }
    }
    if (values.containsKey('previews') && values['previews'] != '{}') {
      // Split the legacy map once. The replacement and all new rows commit
      // together, so a failed migration leaves the old map readable.
      for (final id in previews.keys) {
        savePreview(id);
      }
      _save('previews', '{}');
    }
  }

  /// Rebuild from core on relogin/recreation instead of carrying old UI state.
  void reset(String scope) {
    _generation++;
    _clear();
    _scope = scope;
  }

  void _clear() {
    _encoded.clear();
    peers = [];
    groups = [];
    previews.clear();
    filePaths.clear();
    hiddenChats.clear();
    unreadChats.clear();
    deletedMessages.clear();
    notifiedMessages.clear();
  }

  void savePeers() => _save('peers', jsonEncode(peers));
  void saveGroups() => _save('groups', jsonEncode(groups));
  void saveFilePaths() => _save('file_paths', jsonEncode(filePaths));
  void saveHidden() => _save('hidden_chats', jsonEncode(hiddenChats.toList()));
  void saveUnread() => _save('unread_chats', jsonEncode(unreadChats.toList()));
  void saveDeleted() =>
      _save('deleted_messages', jsonEncode(deletedMessages.toList()));
  void saveNotifications() =>
      _save('notified_messages', jsonEncode(notifiedMessages));
  void savePreview(String chatId) =>
      _save('$_previewPrefix$chatId', jsonEncode(previews[chatId]));

  /// For complete imports. Live changes save only the affected rows.
  void save() {
    savePeers();
    saveGroups();
    saveFilePaths();
    saveHidden();
    saveUnread();
    saveDeleted();
    saveNotifications();
    final ids = {
      ...previews.keys,
      for (final key in _encoded.keys)
        if (key.startsWith(_previewPrefix))
          key.substring(_previewPrefix.length),
    };
    ids.forEach(savePreview);
  }

  void _save(String key, String value) {
    final scope = _scope;
    if (scope == null) return;
    if (_encoded[key] != value) {
      _encoded[key] = value;
      (_dirty[scope] ??= {})[key] = value;
    } else if (_failed.containsKey(scope)) {
      _dirty.putIfAbsent(scope, () => {});
    } else {
      return;
    }
    // A native event or a batch of 1000 previews belongs in one transaction.
    _writing ??= Future.microtask(_drain);
  }

  Future<void> _drain() async {
    try {
      while (_dirty.isNotEmpty) {
        final scope = _dirty.keys.first;
        final values = {...?_failed.remove(scope), ..._dirty.remove(scope)!};
        try {
          await database.writeCache(scope, values);
          _errors.remove(scope);
        } catch (error) {
          // Retry this scope on the next save, preserving newer fields and
          // avoiding an immediate retry loop on a persistent database error.
          _failed[scope] = values;
          _errors[scope] = error;
        }
      }
    } finally {
      _writing = null;
    }
  }

  Future<void> flush() async {
    await _writing;
    final error = lastError;
    if (error != null) throw error;
  }

  void dispose() {
    _generation++;
    _scope = null;
  }
}
