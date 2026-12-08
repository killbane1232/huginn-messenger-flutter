import 'package:flutter/material.dart';

import '../models/chat_message.dart';

class InlineKeyboard extends StatelessWidget {
  final InlineKeyboardMarkup markup;
  final bool enabled;
  final void Function(int row, int column) onPressed;

  const InlineKeyboard({
    super.key,
    required this.markup,
    required this.onPressed,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var row = 0; row < markup.inlineKeyboard.length; row++)
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 3,
            children: [
              for (
                var column = 0;
                column < markup.inlineKeyboard[row].length;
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
                        enabled &&
                            markup
                                .inlineKeyboard[row][column]
                                .callbackData
                                .isNotEmpty
                        ? () => onPressed(row, column)
                        : null,
                    child: Text(
                      markup.inlineKeyboard[row][column].text,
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
