import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../models/chat_folder.dart';
import 'frontend_database.dart';

abstract interface class ChatFolderStore {
  Future<List<ChatFolder>> load(String scope);
  Future<void> save(String scope, List<ChatFolder> folders);
}

class DatabaseChatFolderStore implements ChatFolderStore {
  DatabaseChatFolderStore(this.database);
  final FrontendDatabase database;

  @override
  Future<List<ChatFolder>> load(String scope) async {
    final values = await database.readCache(scope);
    final encoded = values['chat_folders'];
    if (encoded == null) return [];
    final json = jsonDecode(encoded);
    if (json is! Map<String, dynamic> ||
        json['version'] != 1 ||
        json['folders'] is! List) {
      throw const FormatException('Invalid chat folders');
    }
    final folders = (json['folders'] as List)
        .map((value) => ChatFolder.fromJson(value as Map<String, dynamic>))
        .toList();
    if (folders.map((folder) => folder.id).toSet().length != folders.length) {
      throw const FormatException('Duplicate chat folder ID');
    }
    return folders;
  }

  @override
  Future<void> save(String scope, List<ChatFolder> folders) =>
      database.writeCache(scope, {
        'chat_folders': jsonEncode({
          'version': 1,
          'folders': folders.map((folder) => folder.toJson()).toList(),
        }),
      });
}

class ChatFolderException implements Exception {
  const ChatFolderException(this.message);
  final String message;
}

/// Durable, account-scoped preferences. Publish edits only after SQLite commits.
class ChatFolderLibrary extends ChangeNotifier {
  ChatFolderLibrary({required this.store});

  final ChatFolderStore store;
  List<ChatFolder> _folders = const [];
  String? _scope;
  int _generation = 0;
  Future<void>? _pending;
  bool _disposed = false;
  bool _ready = false;
  Object? _loadError;

  List<ChatFolder> get folders => _folders;
  bool get ready => _ready;
  Object? get loadError => _loadError;

  Future<void> open(String scope) async {
    final generation = ++_generation;
    _scope = scope;
    _folders = const [];
    _ready = false;
    _loadError = null;
    _notify();
    try {
      await _pending;
      final folders = await store.load(scope);
      if (_disposed || generation != _generation) return;
      _folders = List.unmodifiable(folders);
      _ready = true;
    } catch (error) {
      if (_disposed || generation != _generation) return;
      _loadError = error;
    }
    _notify();
  }

  Future<void> retry() async {
    final scope = _scope;
    if (scope != null) await open(scope);
  }

  String? nameError(String name, {String? exceptId}) {
    final value = name.trim();
    if (value.isEmpty) return 'Enter a folder name';
    if (value.characters.length > 32) return 'Use 32 characters or fewer';
    if (_folders.any(
      (folder) =>
          folder.id != exceptId &&
          folder.name.toLowerCase() == value.toLowerCase(),
    )) {
      return 'A folder with this name already exists';
    }
    return null;
  }

  Future<void> saveFolder({
    String? id,
    required String name,
    ChatFolderType type = ChatFolderType.custom,
    Iterable<String> chatIds = const [],
  }) {
    final members = Set<String>.of(chatIds);
    return _update((folders) {
      final error = nameError(name, exceptId: id);
      if (error != null) throw ChatFolderException(error);
      final folder = ChatFolder(
        id: id ?? const Uuid().v4(),
        name: name.trim(),
        type: type,
        chatIds: members,
      );
      if (id == null) {
        folders.add(folder);
      } else {
        final index = folders.indexWhere((folder) => folder.id == id);
        if (index < 0) {
          throw const ChatFolderException('Folder no longer exists');
        }
        folders[index] = folder;
      }
    });
  }

  Future<void> delete(String id) =>
      _update((folders) => folders.removeWhere((folder) => folder.id == id));

  Future<void> reorder(List<String> ids) => _update((folders) {
    final byId = {for (final folder in folders) folder.id: folder};
    if (ids.length != folders.length ||
        ids.toSet().length != folders.length ||
        !ids.every(byId.containsKey)) {
      throw const ChatFolderException('Folders changed. Please try again.');
    }
    folders
      ..clear()
      ..addAll(ids.map((id) => byId[id]!));
  });

  Future<void> setChatFolders(String chatId, Set<String> folderIds) =>
      _update((folders) {
        for (var index = 0; index < folders.length; index++) {
          final folder = folders[index];
          if (folder.type != ChatFolderType.custom) continue;
          final members = Set<String>.of(folder.chatIds);
          if (folderIds.contains(folder.id)) {
            members.add(chatId);
          } else {
            members.remove(chatId);
          }
          folders[index] = ChatFolder(
            id: folder.id,
            name: folder.name,
            chatIds: members,
          );
        }
      });

  Future<void> _update(void Function(List<ChatFolder>) change) {
    final scope = _scope;
    final generation = _generation;
    final previous = _pending;
    final operation = () async {
      await previous;
      if (_disposed || !_ready || scope == null || generation != _generation) {
        throw const ChatFolderException('Chat folders are not available yet');
      }
      final folders = List<ChatFolder>.of(_folders);
      change(folders);
      await store.save(scope, folders);
      if (_disposed || generation != _generation) return;
      _folders = List.unmodifiable(folders);
      _notify();
    }();
    // Keep the queue usable after a failed transaction; the caller sees errors.
    _pending = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
