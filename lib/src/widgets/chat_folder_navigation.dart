import 'package:flutter/material.dart';

import '../models/chat_folder.dart';

bool useChatFolderRail(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      _ => MediaQuery.orientationOf(context) == Orientation.landscape,
    };

IconData chatFolderIcon(ChatFolderType type) => switch (type) {
  ChatFolderType.custom => Icons.folder_rounded,
  ChatFolderType.unread => Icons.mark_chat_unread_rounded,
  ChatFolderType.personal => Icons.person_rounded,
  ChatFolderType.groups => Icons.group_rounded,
};

class ChatFolderNavigation extends StatefulWidget {
  const ChatFolderNavigation({
    super.key,
    required this.vertical,
    required this.folders,
    required this.selectedId,
    required this.unreadCounts,
    required this.allUnreadCount,
    required this.onSelected,
    required this.onManage,
  });

  final bool vertical;
  final List<ChatFolder> folders;
  final String? selectedId;
  final Map<String, int> unreadCounts;
  final int allUnreadCount;
  final ValueChanged<String?> onSelected;
  final VoidCallback onManage;

  @override
  State<ChatFolderNavigation> createState() => _ChatFolderNavigationState();
}

class _ChatFolderNavigationState extends State<ChatFolderNavigation> {
  final _selectedKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _revealSelection();
  }

  @override
  void didUpdateWidget(ChatFolderNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.vertical != widget.vertical ||
        oldWidget.selectedId != widget.selectedId ||
        oldWidget.folders != widget.folders) {
      _revealSelection();
    }
  }

  void _revealSelection() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final selectedContext = _selectedKey.currentContext;
      if (mounted && selectedContext != null) {
        Scrollable.ensureVisible(selectedContext, alignment: 0.5);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final buttons = [
      _item(
        context,
        null,
        'All chats',
        Icons.forum_rounded,
        widget.allUnreadCount,
      ),
      for (final folder in widget.folders)
        _item(
          context,
          folder.id,
          folder.name,
          chatFolderIcon(folder.type),
          widget.unreadCounts[folder.id] ?? 0,
        ),
    ];
    final manage = IconButton(
      key: const ValueKey('manage-chat-folders'),
      tooltip: 'Chat folders',
      onPressed: widget.onManage,
      icon: const Icon(Icons.folder_copy_outlined),
    );
    if (widget.vertical) {
      return Container(
        key: const ValueKey('chat-folder-rail'),
        width: 88,
        decoration: BoxDecoration(
          color: colors.surfaceContainerLow,
          border: Border(right: BorderSide(color: colors.outlineVariant)),
        ),
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Column(children: buttons),
              ),
            ),
            manage,
            const SizedBox(height: 8),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Material(
        key: const ValueKey('chat-folder-tabs'),
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(28),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.all(4),
                child: Row(children: buttons),
              ),
            ),
            manage,
          ],
        ),
      ),
    );
  }

  Widget _item(
    BuildContext context,
    String? id,
    String name,
    IconData icon,
    int unread,
  ) {
    final colors = Theme.of(context).colorScheme;
    final selected = widget.selectedId == id;
    final foreground = selected ? colors.primary : colors.onSurfaceVariant;
    final badge = Container(
      key: ValueKey('folder-unread:${id ?? 'all'}'),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: selected ? colors.primary : colors.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        unread > 99 ? '99+' : '$unread',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: selected ? colors.onPrimary : colors.onSecondaryContainer,
        ),
      ),
    );
    final label = Text(
      name,
      maxLines: widget.vertical ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: TextStyle(
        color: foreground,
        fontSize: widget.vertical ? 11 : 14,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
    );
    return Padding(
      key: selected ? _selectedKey : null,
      padding: EdgeInsets.symmetric(vertical: widget.vertical ? 2 : 0),
      child: Semantics(
        selected: selected,
        button: true,
        onTap: () => widget.onSelected(id),
        label: '$name${unread > 0 ? ', $unread unread chats' : ''}',
        excludeSemantics: true,
        child: Tooltip(
          message: name,
          child: Material(
            color: selected ? colors.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(widget.vertical ? 12 : 24),
            child: InkWell(
              key: ValueKey('chat-folder:${id ?? 'all'}'),
              borderRadius: BorderRadius.circular(widget.vertical ? 12 : 24),
              onTap: () => widget.onSelected(id),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: widget.vertical ? 4 : 14,
                  vertical: widget.vertical ? 12 : 10,
                ),
                child: widget.vertical
                    ? SizedBox(
                        width: double.infinity,
                        child: Column(
                          children: [
                            Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Icon(icon, size: 28, color: foreground),
                                if (unread > 0)
                                  Positioned(right: -10, top: -6, child: badge),
                              ],
                            ),
                            const SizedBox(height: 6),
                            label,
                          ],
                        ),
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          label,
                          if (unread > 0) ...[const SizedBox(width: 6), badge],
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
