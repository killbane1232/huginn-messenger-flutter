import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Handles physical keyboards; the TextField's input action handles soft ones.
class MessageInputShortcuts extends StatelessWidget {
  const MessageInputShortcuts({
    super.key,
    required this.controller,
    required this.sendOnEnter,
    required this.onSend,
    required this.child,
  });

  final TextEditingController controller;
  final bool sendOnEnter;
  final VoidCallback onSend;
  final Widget child;

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final value = controller.value;
    if (value.composing.isValid && !value.composing.isCollapsed) {
      // Let the IME confirm its candidate without sending the draft.
      return KeyEventResult.skipRemainingHandlers;
    }
    if (event is KeyDownEvent) {
      if (sendOnEnter != keyboard.isShiftPressed) {
        onSend();
      } else {
        final selection = value.selection.isValid
            ? value.selection
            : TextSelection.collapsed(offset: value.text.length);
        controller.value = TextEditingValue(
          text: value.text.replaceRange(selection.start, selection.end, '\n'),
          selection: TextSelection.collapsed(offset: selection.start + 1),
        );
      }
    }
    // Holding Enter must not repeatedly send messages.
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(canRequestFocus: false, onKeyEvent: _onKeyEvent, child: child);
}
