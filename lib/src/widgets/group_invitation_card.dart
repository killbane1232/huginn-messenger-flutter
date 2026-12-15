import 'package:flutter/material.dart';

import '../models/chat_message.dart';
import '../services/messenger_service.dart';

class GroupInvitationCard extends StatefulWidget {
  const GroupInvitationCard({
    super.key,
    required this.message,
    required this.service,
    required this.onResolved,
    this.sender,
  });

  final ChatMessage message;
  final MessengerService service;
  final ValueChanged<ChatMessage> onResolved;
  final String? sender;

  @override
  State<GroupInvitationCard> createState() => _GroupInvitationCardState();
}

class _GroupInvitationCardState extends State<GroupInvitationCard> {
  late final _account = widget.service.account.value;
  bool _busy = false;
  String? _error;
  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);

  void _respond(bool accept) {
    if (_busy || widget.service.account.value != _account) return;
    setState(() => _busy = true);
    try {
      final result = widget.service.respondGroupInvitation(
        widget.message.msgId,
        accept: accept,
      );
      widget.onResolved(result);
    } catch (e) {
      final code = e is StateError ? e.message : '';
      setState(() {
        _busy = false;
        _error = switch (code) {
          'invitation_invalid' || 'invitation_not_found' => _t(
            'This invitation is no longer valid. Ask for a new one.',
            'Приглашение больше не действует. Запросите новое.',
          ),
          'invitation_conflict' => _t(
            'This invitation conflicts with an earlier decision or group. Check your groups.',
            'Приглашение не соответствует предыдущему решению или группе. Проверьте список групп.',
          ),
          _ => _t(
            'Could not save your choice. Try again.',
            'Не удалось сохранить выбор. Повторите попытку.',
          ),
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (widget.sender case final name?)
        Text(name, style: Theme.of(context).textTheme.labelLarge),
      Text(widget.message.invitationLabel(_t)),
      if (widget.message.groupInvitation?.status == 'pending') ...[
        if (_error case final error?)
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: _busy ? null : () => _respond(true),
              child: Text(_t('Accept', 'Принять')),
            ),
            TextButton(
              onPressed: _busy ? null : () => _respond(false),
              child: Text(_t('Decline', 'Отклонить')),
            ),
          ],
        ),
      ],
    ],
  );
}
