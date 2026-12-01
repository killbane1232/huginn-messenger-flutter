import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum MessageFormat {
  bold('Жирный', '**', '**', Icons.format_bold, LogicalKeyboardKey.keyB),
  italic('Курсив', '__', '__', Icons.format_italic, LogicalKeyboardKey.keyI),
  code(
    'Моноширинный',
    '```',
    '```',
    Icons.code,
    LogicalKeyboardKey.keyM,
    shift: true,
  ),
  strike(
    'Зачёркнутый',
    '~~',
    '~~',
    Icons.strikethrough_s,
    LogicalKeyboardKey.keyX,
    shift: true,
  ),
  underline(
    'Подчёркнутый',
    '<u>',
    '</u>',
    Icons.format_underlined,
    LogicalKeyboardKey.keyU,
  ),
  spoiler(
    'Спойлер',
    '||',
    '||',
    Icons.visibility_off_outlined,
    LogicalKeyboardKey.keyP,
    shift: true,
  );

  final String label;
  final String opening;
  final String closing;
  final IconData icon;
  final LogicalKeyboardKey key;
  final bool shift;

  const MessageFormat(
    this.label,
    this.opening,
    this.closing,
    this.icon,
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

class MessageFormattingMenu extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;

  const MessageFormattingMenu({
    super.key,
    required this.controller,
    required this.focusNode,
  });

  @override
  Widget build(BuildContext context) {
    final mac = Theme.of(context).platform == TargetPlatform.macOS;
    return PopupMenuButton<MessageFormat>(
      tooltip: 'Форматирование',
      icon: const Icon(Icons.text_format_rounded, size: 22),
      requestFocus: false,
      onSelected: (format) {
        format.apply(controller);
        focusNode.requestFocus();
      },
      itemBuilder: (_) => [
        for (final format in MessageFormat.values)
          PopupMenuItem(
            value: format,
            child: Row(
              children: [
                Icon(format.icon, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    format.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    '${mac ? '⌘' : 'Ctrl+'}${format.shift ? (mac ? '⇧' : 'Shift+') : ''}${format.key.keyLabel}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
