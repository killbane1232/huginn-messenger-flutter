import 'package:flutter/material.dart';
import '../services/appearance_settings.dart';

class AppearanceSettingsPanel extends StatefulWidget {
  const AppearanceSettingsPanel({
    super.key,
    required this.settings,
    this.languageOnly = false,
  });
  final AppearanceSettings settings;
  final bool languageOnly;

  @override
  State<AppearanceSettingsPanel> createState() =>
      _AppearanceSettingsPanelState();
}

class _AppearanceSettingsPanelState extends State<AppearanceSettingsPanel> {
  bool _saving = false;

  Future<void> _save({
    ThemeMode? theme,
    Color? color,
    bool? colorful,
    String? locale,
  }) async {
    setState(() => _saving = true);
    try {
      await widget.settings.update(
        theme: theme,
        color: color,
        colorful: colorful,
        locale: locale,
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.settings.text(
                'Could not save settings. Try again.',
                'Не удалось сохранить настройки. Повторите попытку.',
              ),
            ),
          ),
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
      final settings = widget.settings;
      final t = settings.text;
      if (widget.languageOnly) {
        return Column(
          children: [
            for (final (code, name, subtitle) in [
              ('ru', 'Русский', 'Russian'),
              ('en', 'English', 'Английский'),
            ])
              ListTile(
                key: ValueKey('language-$code'),
                title: Text(name),
                subtitle: Text(subtitle),
                trailing: settings.language == code
                    ? const Icon(Icons.check_circle)
                    : null,
                selected: settings.language == code,
                enabled: !_saving,
                onTap: () => _save(locale: code),
              ),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            t('Theme', 'Тема'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (mode, icon, label) in [
                (
                  ThemeMode.system,
                  Icons.brightness_auto,
                  t('System', 'Системная'),
                ),
                (
                  ThemeMode.light,
                  Icons.light_mode_outlined,
                  t('Light', 'Светлая'),
                ),
                (ThemeMode.dark, Icons.dark_mode_outlined, t('Dark', 'Тёмная')),
              ])
                ChoiceChip(
                  key: ValueKey('theme-${mode.name}'),
                  avatar: Icon(icon, size: 18),
                  label: Text(label),
                  selected: settings.themeMode == mode,
                  onSelected: _saving ? null : (_) => _save(theme: mode),
                ),
            ],
          ),
          const SizedBox(height: 28),
          Text(
            t('Menu accent color', 'Акцентный цвет меню'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final (index, color) in AppearanceSettings.accents.indexed)
                Semantics(
                  label: t(
                    'Accent color ${index + 1}',
                    'Акцентный цвет ${index + 1}',
                  ),
                  selected: settings.accent == color,
                  child: IconButton.filled(
                    key: ValueKey('accent-$index'),
                    tooltip: t('Color ${index + 1}', 'Цвет ${index + 1}'),
                    style: IconButton.styleFrom(
                      backgroundColor: color,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(44, 44),
                    ),
                    onPressed: _saving ? null : () => _save(color: color),
                    icon: Icon(
                      settings.accent == color ? Icons.check : Icons.circle,
                      color: settings.accent == color ? Colors.white : color,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 20),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(t('Multicolor menu icons', 'Разноцветные значки меню')),
            subtitle: Text(
              t(
                'Turn off to use the accent color for every section.',
                'Выключите, чтобы все разделы использовали акцентный цвет.',
              ),
            ),
            value: settings.colorfulMenu,
            onChanged: _saving ? null : (value) => _save(colorful: value),
          ),
          const SizedBox(height: 24),
          Card(
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            child: ListTile(
              leading: Icon(Icons.palette, color: settings.accent),
              title: Text(t('Menu preview', 'Предпросмотр меню')),
              selected: true,
              selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
        ],
      );
    },
  );
}
