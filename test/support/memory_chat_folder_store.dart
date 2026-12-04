import 'package:huginn_messenger/src/models/chat_folder.dart';
import 'package:huginn_messenger/src/services/chat_folder_library.dart';

class MemoryChatFolderStore implements ChatFolderStore {
  final Map<String, List<ChatFolder>> profiles = {};
  bool failWrites = false;

  @override
  Future<List<ChatFolder>> load(String scope) async => profiles[scope] ?? [];

  @override
  Future<void> save(String scope, List<ChatFolder> folders) async {
    if (failWrites) throw StateError('Storage unavailable');
    profiles[scope] = List.of(folders);
  }
}
