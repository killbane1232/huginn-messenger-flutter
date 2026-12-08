import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/chat_folder.dart';

/// Keeps touch paging and the folder navigation on the same selection.
class ChatFolderPages extends StatefulWidget {
  const ChatFolderPages({
    super.key,
    required this.folders,
    required this.selectedId,
    required this.onSelected,
    required this.itemBuilder,
  });

  final List<ChatFolder> folders;
  final String? selectedId;
  final ValueChanged<String?> onSelected;
  final Widget Function(BuildContext, ChatFolder?) itemBuilder;

  @override
  State<ChatFolderPages> createState() => _ChatFolderPagesState();
}

class _ChatFolderPagesState extends State<ChatFolderPages> {
  late final _controller = PageController(initialPage: _selectedIndex);
  bool _syncPending = false;

  int get _selectedIndex =>
      widget.folders.indexWhere((folder) => folder.id == widget.selectedId) + 1;

  @override
  void didUpdateWidget(ChatFolderPages oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedId != widget.selectedId ||
        !listEquals(
          oldWidget.folders.map((folder) => folder.id).toList(),
          widget.folders.map((folder) => folder.id).toList(),
        )) {
      _syncSelection();
    }
  }

  void _syncSelection() {
    if (_syncPending) return;
    _syncPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // onPageChanged fires halfway through a swipe. Do not interrupt that
      // gesture when the parent rebuilds with the newly selected folder.
      if (_controller.hasClients &&
          _controller.page?.round() != _selectedIndex) {
        _controller.jumpToPage(_selectedIndex);
      }
      // jumpToPage can report an intermediate index before the viewport has
      // laid out folders added while another route covered this screen.
      _syncPending = false;
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageView.builder(
    key: const ValueKey('chat-folder-pages'),
    controller: _controller,
    itemCount: widget.folders.length + 1,
    onPageChanged: (index) {
      if (_syncPending) return;
      final id = index == 0 ? null : widget.folders[index - 1].id;
      if (id != widget.selectedId) widget.onSelected(id);
    },
    findChildIndexCallback: (key) {
      final id = (key as ValueKey<String?>).value;
      if (id == null) return 0;
      final index = widget.folders.indexWhere((folder) => folder.id == id);
      return index < 0 ? null : index + 1;
    },
    itemBuilder: (context, index) {
      final folder = index == 0 ? null : widget.folders[index - 1];
      return KeyedSubtree(
        key: ValueKey<String?>(folder?.id),
        child: widget.itemBuilder(context, folder),
      );
    },
  );
}
