import 'package:flutter/material.dart';

import '../services/notification_preferences.dart';
import '../services/notification_service.dart';
import '../services/platform_service.dart';

class NotificationSettingsPanel extends StatefulWidget {
  const NotificationSettingsPanel({
    super.key,
    required this.preferences,
    required this.text,
  });

  final NotificationPreferences preferences;
  final String Function(String en, String ru) text;

  @override
  State<NotificationSettingsPanel> createState() =>
      _NotificationSettingsPanelState();
}

class _NotificationSettingsPanelState extends State<NotificationSettingsPanel> {
  bool _saving = false;

  Future<void> _save(bool value) async {
    setState(() => _saving = true);
    try {
      await widget.preferences.setShowPreviews(value);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.text(
              'Could not save notification settings.',
              'Не удалось сохранить настройки уведомлений.',
            ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final supported = NotificationService.supportsMessages(platform);
    final canOpen =
        platform == TargetPlatform.macOS || platform == TargetPlatform.android;
    final t = widget.text;
    return Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.notifications_outlined),
          title: Text(t('Notification settings', 'Настройки уведомлений')),
          subtitle: Text(
            !supported
                ? t(
                    'System notifications are unavailable on this platform. Open Huginn to check for messages.',
                    'На этой платформе системные уведомления недоступны. Откройте Huginn, чтобы проверить сообщения.',
                  )
                : !canOpen
                ? t(
                    'Open Notifications in your Linux desktop settings and allow alerts for Huginn.',
                    'Откройте раздел «Уведомления» в настройках рабочего стола Linux и разрешите уведомления для Huginn.',
                  )
                : t(
                    'Manage alerts and sounds in system settings',
                    'Управление уведомлениями и звуками в настройках системы',
                  ),
          ),
          trailing: canOpen ? const Icon(Icons.open_in_new) : null,
          onTap: canOpen ? PlatformService.openNotificationSettings : null,
        ),
        if (supported)
          FutureBuilder<bool>(
            future: widget.preferences.load(),
            builder: (context, loaded) => SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.visibility_outlined),
              title: Text(t('Show message text', 'Показывать текст сообщений')),
              subtitle: Text(
                loaded.data == false
                    ? t(
                        'Could not read settings. Message text is hidden.',
                        'Не удалось загрузить настройки. Текст сообщений скрыт.',
                      )
                    : t(
                        'When off, notifications still show sender and group names.',
                        'При отключении в уведомлениях останутся имя отправителя и название группы.',
                      ),
              ),
              value: widget.preferences.showPreviews,
              onChanged: loaded.data == true && !_saving ? _save : null,
            ),
          ),
      ],
    );
  }
}
