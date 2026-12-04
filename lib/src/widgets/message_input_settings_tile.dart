import 'package:flutter/material.dart';

import '../services/message_input_settings.dart';

class MessageInputSettingsTile extends StatefulWidget {
  const MessageInputSettingsTile({super.key, required this.settings});

  final MessageInputSettings settings;

  @override
  State<MessageInputSettingsTile> createState() =>
      _MessageInputSettingsTileState();
}

class _MessageInputSettingsTileState extends State<MessageInputSettingsTile> {
  bool _saving = false;

  Future<void> _save(bool value) async {
    setState(() => _saving = true);
    try {
      await widget.settings.setSendOnEnter(value);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to save input settings')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.settings,
    builder: (context, _) {
      final platform = Theme.of(context).platform;
      final sendOnEnter = widget.settings.sendOnEnter(platform);
      final mobile = MessageInputSettings.isMobile(platform);
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        secondary: const Icon(Icons.keyboard_return),
        title: const Text('Enter sends message'),
        subtitle: Text(
          mobile
              ? (sendOnEnter
                    ? 'Enter sends a message'
                    : 'Enter inserts a new line')
              : (sendOnEnter
                    ? 'Enter to send, Shift+Enter for a new line'
                    : 'Enter for a new line, Shift+Enter to send'),
        ),
        value: sendOnEnter,
        onChanged: _saving ? null : _save,
      );
    },
  );
}
