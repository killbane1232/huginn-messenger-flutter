enum ChatFolderType { custom, unread, personal, groups }

/// A chat can belong to any number of folders; membership never moves history.
class ChatFolder {
  ChatFolder({
    required this.id,
    required this.name,
    this.type = ChatFolderType.custom,
    Iterable<String> chatIds = const [],
  }) : chatIds = Set.unmodifiable(chatIds);

  final String id;
  final String name;
  final ChatFolderType type;
  final Set<String> chatIds;

  bool contains(String chatId, {required bool isGroup, required bool unread}) =>
      switch (type) {
        ChatFolderType.custom => chatIds.contains(chatId),
        ChatFolderType.unread => unread,
        ChatFolderType.personal => !isGroup,
        ChatFolderType.groups => isGroup,
      };

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'type': type.name,
    'chat_ids': chatIds.toList(),
  };

  factory ChatFolder.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final type = json['type'];
    final ids = json['chat_ids'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        !ChatFolderType.values.any((value) => value.name == type) ||
        ids is! List ||
        ids.any((id) => id is! String || id.isEmpty)) {
      throw const FormatException('Invalid chat folder');
    }
    return ChatFolder(
      id: id,
      name: name,
      type: ChatFolderType.values.byName(type as String),
      chatIds: ids.cast<String>(),
    );
  }
}
