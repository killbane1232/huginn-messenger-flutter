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
  final _dirty = <String, Map<String, String>>{};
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
    filePaths.addAll(map('file_paths').cast<String, String>());
    hiddenChats.addAll(list('hidden_chats').cast<String>());
    unreadChats.addAll(list('unread_chats').cast<String>());
    unreadChats.removeAll(hiddenChats);
    deletedMessages.addAll(list('deleted_messages').cast<String>());
    notifiedMessages.addAll(list('notified_messages').cast<String>());
    _scope = scope;
  }

  /// Rebuild from core on relogin/recreation instead of carrying old UI state.
  void reset(String scope) {
    _generation++;
    _clear();
    _scope = scope;
  }

  void _clear() {
    peers = [];
    groups = [];
    previews.clear();
    filePaths.clear();
    hiddenChats.clear();
    unreadChats.clear();
    deletedMessages.clear();
    notifiedMessages.clear();
  }

  void save() {
    final scope = _scope;
    if (scope == null) return;
    _dirty[scope] = {
      'peers': jsonEncode(peers.map((peer) => peer.toJson()).toList()),
      'groups': jsonEncode(groups.map((group) => group.toJson()).toList()),
      'previews': jsonEncode(
        previews.map((id, message) => MapEntry(id, message.toJson())),
      ),
      'file_paths': jsonEncode(filePaths),
      'hidden_chats': jsonEncode(hiddenChats.toList()),
      'unread_chats': jsonEncode(unreadChats.toList()),
      'deleted_messages': jsonEncode(deletedMessages.toList()),
      'notified_messages': jsonEncode(notifiedMessages),
    };
    _writing ??= _drain();
  }

  Future<void> _drain() async {
    try {
      while (_dirty.isNotEmpty) {
        final scope = _dirty.keys.first;
        final values = _dirty.remove(scope)!;
        try {
          await database.writeCache(scope, values);
          _errors.remove(scope);
        } catch (error) {
          // A later snapshot retries all state; cache failures never stop core
          // delivery. flush() exposes failures to callers without logging data.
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
