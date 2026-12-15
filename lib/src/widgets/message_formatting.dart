import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

typedef MessageTranslation = String Function(String en, String ru);

enum MessageFormat {
  bold('Bold', 'Жирный', '**', '**', LogicalKeyboardKey.keyB),
  italic('Italic', 'Курсив', '__', '__', LogicalKeyboardKey.keyI),
  code(
    'Monospace',
    'Моноширинный',
    '```',
    '```',
    LogicalKeyboardKey.keyM,
    shift: true,
  ),
  strike(
    'Strikethrough',
    'Зачёркнутый',
    '~~',
    '~~',
    LogicalKeyboardKey.keyX,
    shift: true,
  ),
  underline(
    'Underline',
    'Подчёркнутый',
    '<u>',
    '</u>',
    LogicalKeyboardKey.keyU,
  ),
  spoiler(
    'Spoiler',
    'Спойлер',
    '||',
    '||',
    LogicalKeyboardKey.keyP,
    shift: true,
  );

  final String englishLabel;
  final String label;
  final String opening;
  final String closing;
  final LogicalKeyboardKey key;
  final bool shift;

  const MessageFormat(
    this.englishLabel,
    this.label,
    this.opening,
    this.closing,
    this.key, {
    this.shift = false,
  });

  void apply(TextEditingController controller) {
    final value = controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    final selected = value.text.substring(start, end);
    // Keep multiline code fences on their own lines.
    final multiline = this == code && selected.contains('\n');
    final open = multiline ? '$opening\n' : opening;
    final close = multiline ? '\n$closing' : closing;
    final wrapped =
        start >= open.length &&
        value.text.substring(start - open.length, start) == open &&
        value.text.substring(end).startsWith(close);
    controller.value = TextEditingValue(
      text: wrapped
          ? value.text.replaceRange(
              start - open.length,
              end + close.length,
              selected,
            )
          : value.text.replaceRange(start, end, '$open$selected$close'),
      selection: TextSelection(
        baseOffset: start + (wrapped ? -open.length : open.length),
        extentOffset: end + (wrapped ? -open.length : open.length),
      ),
    );
  }
}

class MessageFormattingShortcuts extends StatelessWidget {
  final TextEditingController controller;
  final Widget child;

  const MessageFormattingShortcuts({
    super.key,
    required this.controller,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      for (final format in MessageFormat.values) ...{
        SingleActivator(format.key, control: true, shift: format.shift): () =>
            format.apply(controller),
        SingleActivator(format.key, meta: true, shift: format.shift): () =>
            format.apply(controller),
      },
    },
    child: child,
  );
}

class MessageFormattingContextMenu extends StatelessWidget {
  final EditableTextState editableTextState;
  final MessageTranslation? translate;

  const MessageFormattingContextMenu({
    super.key,
    required this.editableTextState,
    this.translate,
  });

  String _t(String en, String ru) => translate?.call(en, ru) ?? ru;

  // Keep the platform's callbacks and availability, but use the app language.
  ContextMenuButtonItem _localized(ContextMenuButtonItem item) {
    final label = switch (item.type) {
      ContextMenuButtonType.cut => _t('Cut', 'Вырезать'),
      ContextMenuButtonType.copy => _t('Copy', 'Копировать'),
      ContextMenuButtonType.paste => _t('Paste', 'Вставить'),
      ContextMenuButtonType.selectAll => _t('Select all', 'Выделить всё'),
      ContextMenuButtonType.delete => _t('Delete', 'Удалить'),
      ContextMenuButtonType.lookUp => _t('Look up', 'Найти в словаре'),
      ContextMenuButtonType.searchWeb => _t(
        'Search the web',
        'Искать в интернете',
      ),
      ContextMenuButtonType.share => _t('Share', 'Поделиться'),
      ContextMenuButtonType.liveTextInput => _t(
        'Scan text',
        'Сканировать текст',
      ),
      ContextMenuButtonType.custom => item.label,
    };
    return item.copyWith(label: label);
  }

  @override
  Widget build(BuildContext context) {
    final controller = editableTextState.widget.controller;
    final selection = controller.selection;
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: editableTextState.contextMenuAnchors,
      buttonItems: [
        ...editableTextState.contextMenuButtonItems.map(_localized),
        if (!editableTextState.widget.readOnly &&
            selection.isValid &&
            !selection.isCollapsed)
          for (final format in MessageFormat.values)
            ContextMenuButtonItem(
              label: _t(format.englishLabel, format.label),
              onPressed: () {
                editableTextState.hideToolbar();
                format.apply(controller);
                editableTextState.widget.focusNode.requestFocus();
              },
            ),
      ],
    );
  }
}
