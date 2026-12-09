import 'package:flutter/material.dart';

import '../services/messenger_service.dart';

Future<void> showRenamePeerDialog(
  BuildContext context,
  MessengerService service,
  String peerKey,
) => showDialog<void>(
  context: context,
  builder: (_) => _RenamePeerDialog(service: service, peerKey: peerKey),
);

class _RenamePeerDialog extends StatefulWidget {
  const _RenamePeerDialog({required this.service, required this.peerKey});

  final MessengerService service;
  final String peerKey;

  @override
  State<_RenamePeerDialog> createState() => _RenamePeerDialogState();
}

class _RenamePeerDialogState extends State<_RenamePeerDialog> {
  late final TextEditingController _controller;
  String? _error;

  String text(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);

  @override
  void initState() {
    super.initState();
    final peer = widget.service.peers
        .where((p) => p.key == widget.peerKey)
        .firstOrNull;
    _controller = TextEditingController(text: peer?.customName ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save(String name) {
    if (!widget.service.setPeerName(widget.peerKey, name.trim())) {
      setState(
        () => _error = text(
          'Could not save name. Try again.',
          'Не удалось сохранить имя. Попробуйте ещё раз.',
        ),
      );
      return;
    }
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(text('Rename peer', 'Переименовать пир')),
    content: SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text(
              'Visible only to you. Syncs to your other devices.',
              'Это имя видно только вам. Оно переносится на ваши другие устройства.',
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('peer-name-input'),
            controller: _controller,
            autofocus: true,
            maxLength: 128,
            decoration: InputDecoration(
              labelText: text('Custom name', 'Ваше имя для пира'),
              hintText: widget.peerKey.split(':').first,
              helperText: text(
                'Leave empty to use the login',
                'Пустое поле возвращает логин',
              ),
              errorText: _error,
            ),
            onSubmitted: _save,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => _save(''),
        child: Text(text('Reset', 'Сбросить')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(text('Cancel', 'Отмена')),
      ),
      FilledButton(
        onPressed: () => _save(_controller.text),
        child: Text(text('Save', 'Сохранить')),
      ),
    ],
  );
}
