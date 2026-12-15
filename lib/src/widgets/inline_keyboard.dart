import 'dart:async';
import 'package:flutter/material.dart';

import '../models/chat_message.dart';

class InlineKeyboard extends StatefulWidget {
  final InlineKeyboardMarkup markup;
  final bool enabled;
  final bool Function(int row, int column) onPressed;
  final String sentLabel;

  const InlineKeyboard({
    super.key,
    required this.markup,
    required this.onPressed,
    required this.sentLabel,
    this.enabled = true,
  });

  @override
  State<InlineKeyboard> createState() => _InlineKeyboardState();
}

class _InlineKeyboardState extends State<InlineKeyboard> {
  (int, int)? _sent;
  Timer? _timer;

  void _press(int row, int column) {
    if (_sent != null) return;
    if (!widget.onPressed(row, column)) return;
    setState(() => _sent = (row, column));
    _timer = Timer(
      const Duration(milliseconds: 500),
      () => setState(() => _sent = null),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var row = 0; row < widget.markup.inlineKeyboard.length; row++)
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 3,
            children: [
              for (
                var column = 0;
                column < widget.markup.inlineKeyboard[row].length;
                column++
              )
                Expanded(
                  child: FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    onPressed:
                        widget.enabled &&
                            _sent == null &&
                            widget
                                .markup
                                .inlineKeyboard[row][column]
                                .callbackData
                                .isNotEmpty
                        ? () => _press(row, column)
                        : null,
                    child: _sent == (row, column)
                        ? Icon(
                            Icons.check,
                            semanticLabel: widget.sentLabel,
                            size: 20,
                          )
                        : Text(
                            widget.markup.inlineKeyboard[row][column].text,
                            textAlign: TextAlign.center,
                          ),
                  ),
                ),
            ],
          ),
        ),
    ],
  );
}
