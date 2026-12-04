import 'package:flutter/material.dart';

import 'frontend_database.dart';

/// Preferences belong to this device, independently of the transport/account.
class AppearanceSettings extends ChangeNotifier {
  AppearanceSettings(this.database);

  final FrontendDatabase database;
  ThemeMode themeMode = ThemeMode.system;
  Color accent = const Color(0xff2a9ef4);
  bool colorfulMenu = true;
  String language = 'en';
  bool _disposed = false;
  Future<void>? _loading;
  Future<void> _writing = Future<void>.value();

  static const accents = <Color>[
    Color(0xff2a9ef4),
    Color(0xff6366f1),
    Color(0xff9c59d1),
    Color(0xffe65186),
    Color(0xffe58724),
    Color(0xff219b74),
  ];

  String text(String english, String russian) =>
      language == 'ru' ? russian : english;

  Future<void> load() => _loading ??= _load();
  Future<void> _load() async {
    try {
      final values = await database.readCache('appearance');
      themeMode =
          ThemeMode.values
              .where((v) => v.name == values['theme'])
              .firstOrNull ??
          ThemeMode.system;
      final color = int.tryParse(values['accent'] ?? '');
      if (color != null && accents.any((c) => c.toARGB32() == color)) {
        accent = Color(color);
      }
      colorfulMenu = values['colorful_menu'] != 'false';
      language = values['language'] == 'ru' ? 'ru' : 'en';
      if (!_disposed) notifyListeners();
    } catch (_) {
      _loading = null;
      rethrow;
    }
  }

  Future<void> update({
    ThemeMode? theme,
    Color? color,
    bool? colorful,
    String? locale,
  }) {
    final write = _writing.then(
      (_) => _update(
        theme: theme,
        color: color,
        colorful: colorful,
        locale: locale,
      ),
    );
    _writing = write.catchError((Object _) {});
    return write;
  }

  Future<void> _update({
    ThemeMode? theme,
    Color? color,
    bool? colorful,
    String? locale,
  }) async {
    await load();
    final nextTheme = theme ?? themeMode;
    final nextColor = color ?? accent;
    final nextColorful = colorful ?? colorfulMenu;
    final nextLanguage = locale ?? language;
    if (!['ru', 'en'].contains(nextLanguage) || !accents.contains(nextColor)) {
      throw ArgumentError('Unsupported appearance preference');
    }
    await database.writeCache('appearance', {
      'theme': nextTheme.name,
      'accent': nextColor.toARGB32().toString(),
      'colorful_menu': nextColorful.toString(),
      'language': nextLanguage,
    });
    themeMode = nextTheme;
    accent = nextColor;
    colorfulMenu = nextColorful;
    language = nextLanguage;
    if (!_disposed) notifyListeners();
  }

  ThemeData theme(Brightness brightness) => ThemeData(
    colorSchemeSeed: accent,
    brightness: brightness,
    useMaterial3: true,
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
  );

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
