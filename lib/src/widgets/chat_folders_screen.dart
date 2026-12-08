import 'package:flutter/material.dart';

import '../models/chat_folder.dart';
import '../models/saved_messages.dart';
import '../services/chat_folder_library.dart';
import '../services/messenger_service.dart';
import 'chat_folder_navigation.dart';

class _ChatChoice {
  const _ChatChoice(this.id, this.name, this.isGroup);
  final String id;
  final String name;
  final bool isGroup;
}

List<_ChatChoice> _chatChoices(MessengerService service) {
  final hidden = service.getHiddenChatIds();
  final groups = service.getGroups();
  final groupIds = groups.map((group) => group.uid).toSet();
  final choices = <String, _ChatChoice>{
    savedMessagesChatId: _ChatChoice(
      savedMessagesChatId,
      service.savedMessagesName,
      false,
    ),
    for (final peer in service.peers)
      if (!hidden.contains(peer.key) && !groupIds.contains(peer.displayLogin))
        peer.key: _ChatChoice(peer.key, peer.displayLogin, false),
    for (final group in groups)
      if (!hidden.contains(group.uid))
        group.uid: _ChatChoice(group.uid, group.name, true),
  }.values.toList();
  choices.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return choices;
}

String _folderTypeLabel(ChatFolderType type) => switch (type) {
  ChatFolderType.custom => 'Selected chats',
  ChatFolderType.unread => 'Unread chats',
  ChatFolderType.personal => 'Personal chats',
  ChatFolderType.groups => 'Groups',
};

String _saveError(Object error) => error is ChatFolderException
    ? error.message
    : 'Could not save chat folders. Please try again.';

Future<void> editChatFolder(
  BuildContext context,
  MessengerService service, {
  ChatFolder? folder,
  String? initialChatId,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => _ChatFolderEditor(
      service: service,
      folder: folder,
      initialChatId: initialChatId,
    ),
  ),
);

Future<void> showChatFolderPicker(
  BuildContext context,
  MessengerService service,
  String chatId,
) async {
  final custom = service.chatFolders.folders
      .where((folder) => folder.type == ChatFolderType.custom)
      .toList();
  if (custom.isEmpty) {
    await editChatFolder(context, service, initialChatId: chatId);
    return;
  }
  final selected = {
    for (final folder in custom)
      if (folder.chatIds.contains(chatId)) folder.id,
  };
  var saving = false;
  String? error;
  final create = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Add to folders'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final folder in custom)
                  CheckboxListTile(
                    title: Text(folder.name),
                    value: selected.contains(folder.id),
                    onChanged: saving
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              selected.add(folder.id);
                            } else {
                              selected.remove(folder.id);
                            }
                          }),
                  ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(context, true),
            child: const Text('New folder'),
          ),
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: saving
                ? null
                : () async {
                    setState(() {
                      saving = true;
                      error = null;
                    });
                    try {
                      await service.chatFolders.setChatFolders(
                        chatId,
                        selected,
                      );
                      if (context.mounted) Navigator.pop(context);
                    } catch (failure) {
                      if (context.mounted) {
                        setState(() {
                          saving = false;
                          error = _saveError(failure);
                        });
                      }
                    }
                  },
            child: Text(saving ? 'Saving…' : 'Save'),
          ),
        ],
      ),
    ),
  );
  if (create == true && context.mounted) {
    await editChatFolder(context, service, initialChatId: chatId);
  }
}

class ChatFoldersScreen extends StatefulWidget {
  const ChatFoldersScreen({super.key, required this.service});
  final MessengerService service;

  @override
  State<ChatFoldersScreen> createState() => _ChatFoldersScreenState();
}

class _ChatFoldersScreenState extends State<ChatFoldersScreen> {
  bool _saving = false;
  ChatFolderLibrary get _library => widget.service.chatFolders;

  Future<void> _save(Future<void> Function() change) async {
    setState(() => _saving = true);
    try {
      await change();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_saveError(error))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete(ChatFolder folder) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete folder?'),
        content: Text(
          'Delete “${folder.name}”? Your chats and messages will be kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _save(() => _library.delete(folder.id));
    }
  }

  void _move(int oldIndex, int newIndex) {
    final ids = _library.folders.map((folder) => folder.id).toList();
    ids.insert(newIndex, ids.removeAt(oldIndex));
    _save(() => _library.reorder(ids));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Chat folders')),
    body: SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: _library,
        builder: (context, _) {
          if (_library.loadError != null) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Could not load chat folders.'),
                  TextButton(
                    onPressed: _library.retry,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            );
          }
          if (!_library.ready) {
            return const Center(child: CircularProgressIndicator());
          }
          final colors = Theme.of(context).colorScheme;
          final folders = _library.folders;
          final choices = _chatChoices(widget.service);
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  const SizedBox(height: 12),
                  Icon(
                    Icons.folder_copy_rounded,
                    size: 72,
                    color: colors.primary,
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Create folders for different groups of chats and quickly switch between them.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 28),
                  Text(
                    'FOLDERS',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 8),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        ReorderableListView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          buildDefaultDragHandles: false,
                          itemCount: folders.length,
                          onReorderItem: _saving ? (_, _) {} : _move,
                          itemBuilder: (context, index) {
                            final folder = folders[index];
                            final count = choices
                                .where(
                                  (chat) => folder.contains(
                                    chat.id,
                                    isGroup: chat.isGroup,
                                    unread: widget.service.hasUnreadMessages(
                                      chat.id,
                                    ),
                                  ),
                                )
                                .length;
                            return ListTile(
                              key: ValueKey('manage-folder:${folder.id}'),
                              leading: Icon(chatFolderIcon(folder.type)),
                              title: Text(folder.name),
                              subtitle: Text('$count chats'),
                              onTap: _saving
                                  ? null
                                  : () => editChatFolder(
                                      context,
                                      widget.service,
                                      folder: folder,
                                    ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  PopupMenuButton<String>(
                                    enabled: !_saving,
                                    tooltip: 'Folder options',
                                    onSelected: (action) {
                                      switch (action) {
                                        case 'edit':
                                          editChatFolder(
                                            context,
                                            widget.service,
                                            folder: folder,
                                          );
                                        case 'up':
                                          _move(index, index - 1);
                                        case 'down':
                                          _move(index, index + 1);
                                        case 'delete':
                                          _delete(folder);
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      const PopupMenuItem(
                                        value: 'edit',
                                        child: Text('Edit folder'),
                                      ),
                                      if (index > 0)
                                        const PopupMenuItem(
                                          value: 'up',
                                          child: Text('Move up'),
                                        ),
                                      if (index < folders.length - 1)
                                        const PopupMenuItem(
                                          value: 'down',
                                          child: Text('Move down'),
                                        ),
                                      const PopupMenuItem(
                                        value: 'delete',
                                        child: Text('Delete folder'),
                                      ),
                                    ],
                                  ),
                                  ReorderableDragStartListener(
                                    index: index,
                                    enabled: !_saving,
                                    child: const Tooltip(
                                      message: 'Drag to reorder',
                                      child: Padding(
                                        padding: EdgeInsets.all(8),
                                        child: Icon(Icons.drag_handle),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        ListTile(
                          leading: Icon(
                            Icons.create_new_folder_outlined,
                            color: colors.primary,
                          ),
                          title: Text(
                            'Create folder',
                            style: TextStyle(color: colors.primary),
                          ),
                          onTap: _saving
                              ? null
                              : () => editChatFolder(context, widget.service),
                        ),
                      ],
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                      'Drag folders to change their order. A chat can appear in several folders.',
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'RECOMMENDED',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 8),
                  for (final type in [
                    ChatFolderType.unread,
                    ChatFolderType.personal,
                    ChatFolderType.groups,
                  ])
                    if (!folders.any((folder) => folder.type == type))
                      Card(
                        child: ListTile(
                          leading: Icon(chatFolderIcon(type)),
                          title: Text(_folderTypeLabel(type)),
                          subtitle: const Text(
                            'Automatically includes matching chats',
                          ),
                          trailing: TextButton(
                            onPressed: _saving
                                ? null
                                : () {
                                    var name = _folderTypeLabel(type);
                                    var suffix = 2;
                                    while (_library.nameError(name) != null) {
                                      name =
                                          '${_folderTypeLabel(type)} ${suffix++}';
                                    }
                                    _save(
                                      () => _library.saveFolder(
                                        name: name,
                                        type: type,
                                      ),
                                    );
                                  },
                            child: const Text('Add'),
                          ),
                        ),
                      ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _ChatFolderEditor extends StatefulWidget {
  const _ChatFolderEditor({
    required this.service,
    this.folder,
    this.initialChatId,
  });
  final MessengerService service;
  final ChatFolder? folder;
  final String? initialChatId;

  @override
  State<_ChatFolderEditor> createState() => _ChatFolderEditorState();
}

class _ChatFolderEditorState extends State<_ChatFolderEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.folder?.name ?? '');
  late final _selected = <String>{
    ...?widget.folder?.chatIds,
    if (widget.initialChatId != null) widget.initialChatId!,
  };
  late ChatFolderType _type = widget.folder?.type ?? ChatFolderType.custom;
  late final _choices = _chatChoices(widget.service);
  String _query = '';
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.service.chatFolders.saveFolder(
        id: widget.folder?.id,
        name: _name.text,
        type: _type,
        chatIds: _selected,
      );
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = _saveError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _choices
        .where((chat) => chat.name.toLowerCase().contains(_query))
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.folder == null ? 'Create folder' : 'Edit folder'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'Saving…' : 'Save'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Form(
              key: _form,
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  TextFormField(
                    key: const ValueKey('chat-folder-name'),
                    controller: _name,
                    enabled: !_saving,
                    maxLength: 32,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'Folder name',
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) => widget.service.chatFolders.nameError(
                      value ?? '',
                      exceptId: widget.folder?.id,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<ChatFolderType>(
                    initialValue: _type,
                    decoration: const InputDecoration(
                      labelText: 'Include',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final type in ChatFolderType.values)
                        DropdownMenuItem(
                          value: type,
                          child: Text(_folderTypeLabel(type)),
                        ),
                    ],
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _type = value!),
                  ),
                  const SizedBox(height: 20),
                  if (_type == ChatFolderType.custom) ...[
                    Text('${_selected.length} chats selected'),
                    const SizedBox(height: 12),
                    TextField(
                      decoration: const InputDecoration(
                        hintText: 'Search chats',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (value) =>
                          setState(() => _query = value.trim().toLowerCase()),
                    ),
                    const SizedBox(height: 8),
                    if (visible.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'No chats found',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    for (final chat in visible)
                      CheckboxListTile(
                        key: ValueKey('folder-chat:${chat.id}'),
                        contentPadding: EdgeInsets.zero,
                        secondary: Icon(
                          chat.isGroup
                              ? Icons.group_outlined
                              : Icons.person_outline,
                        ),
                        title: Text(chat.name),
                        value: _selected.contains(chat.id),
                        onChanged: _saving
                            ? null
                            : (value) => setState(() {
                                if (value == true) {
                                  _selected.add(chat.id);
                                } else {
                                  _selected.remove(chat.id);
                                }
                              }),
                      ),
                  ] else
                    const Text(
                      'Matching chats are added automatically. The folder updates as chats change.',
                    ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
