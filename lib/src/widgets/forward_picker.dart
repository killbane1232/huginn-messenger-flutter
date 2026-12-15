import 'package:flutter/material.dart';

import '../models/saved_messages.dart';
import '../services/messenger_service.dart';

class ForwardTarget {
  const ForwardTarget(this.id, this.name, this.description, this.icon);
  final String id;
  final String name;
  final String description;
  final IconData icon;
}

/// Use the complete destination as the identity, even when two users have
/// the same login, an identical local nickname or a matching group title.
Future<ForwardTarget?> chooseForwardTarget(
  BuildContext context,
  MessengerService service,
) async {
  final t = service.appearanceSettings.text;
  final groups = service.getGroups();
  final live = service.getPeers();
  final seen = <String>{};
  String short(String key) => key.length <= 16
      ? key
      : '${key.substring(0, 8)}…${key.substring(key.length - 6)}';
  final targets = [
    ForwardTarget(
      savedMessagesChatId,
      service.savedMessagesName,
      '',
      Icons.bookmark,
    ),
    for (final group in groups)
      ForwardTarget(
        group.uid,
        group.name,
        '${t("Group", "Группа")} · ${short(group.uid)}',
        Icons.group,
      ),
    for (final peer in live.isEmpty ? service.peers : live)
      if (!groups.any((group) => group.uid == peer.displayLogin))
        ForwardTarget(
          peer.key,
          peer.displayName,
          [
            peer.displayLogin,
            if (peer.signatureKey.isNotEmpty) short(peer.signatureKey),
          ].join(' · '),
          Icons.person,
        ),
  ].where((target) => seen.add(target.id)).toList();
  var query = '';
  final target = await showModalBottomSheet<ForwardTarget>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: StatefulBuilder(
          builder: (context, update) {
            final visible = targets
                .where(
                  (entry) => '${entry.name} ${entry.description} ${entry.id}'
                      .toLowerCase()
                      .contains(query),
                )
                .toList();
            return ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Text(
                      t('Forward to', 'Переслать в'),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: TextField(
                      onChanged: (value) =>
                          update(() => query = value.toLowerCase().trim()),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: t(
                          'Search name, login or key',
                          'Имя, логин или ключ',
                        ),
                      ),
                    ),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        if (visible.isEmpty)
                          ListTile(
                            title: Text(t('No matches', 'Нет совпадений')),
                          ),
                        for (final entry in visible)
                          ListTile(
                            key: ValueKey('forward-${entry.id}'),
                            leading: CircleAvatar(child: Icon(entry.icon)),
                            title: Text(entry.name),
                            subtitle: entry.description.isEmpty
                                ? null
                                : Text(entry.description),
                            onTap: () => Navigator.pop(context, entry),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
  if (target == null || !context.mounted) return null;
  final ambiguous = targets.any(
    (entry) =>
        entry.id != target.id &&
        entry.name.trim().toLowerCase() == target.name.trim().toLowerCase(),
  );
  if (!ambiguous) return target;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(t('Confirm recipient', 'Проверьте получателя')),
      content: SingleChildScrollView(
        child: SelectableText('${target.name}\n${target.id}'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(t('Cancel', 'Отмена')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(t('Forward', 'Переслать')),
        ),
      ],
    ),
  );
  return confirmed == true ? target : null;
}
