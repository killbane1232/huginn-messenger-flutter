import 'package:flutter/semantics.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Provide a keyboard equivalent of the long-press action without
/// intercepting keyboard actions in links or inline buttons.
class MessageActionsFocus extends StatefulWidget {
  const MessageActionsFocus({
    super.key,
    required this.onOpen,
    required this.label,
    required this.child,
  });
  final ValueChanged<Offset> onOpen;
  final Widget child;
  final String label;

  @override
  State<MessageActionsFocus> createState() => _MessageActionsFocusState();
}

class _MessageActionsFocusState extends State<MessageActionsFocus> {
  bool _focused = false;
  void _open() {
    final box = context.findRenderObject() as RenderBox;
    widget.onOpen(box.localToGlobal(box.size.center(Offset.zero)));
  }

  @override
  Widget build(BuildContext context) => Semantics(
    customSemanticsActions: {CustomSemanticsAction(label: widget.label): _open},
    child: FocusableActionDetector(
      onShowFocusHighlight: (value) => setState(() => _focused = value),
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.f10, shift: true): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.contextMenu): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _open();
            return null;
          },
        ),
      },
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: _focused
              ? Border.all(
                  color: Theme.of(context).colorScheme.primary,
                  width: 2,
                )
              : null,
        ),
        child: widget.child,
      ),
    ),
  );
}
