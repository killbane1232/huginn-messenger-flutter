import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/appearance_settings.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'appearance and language persist without overwriting input settings',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'huginn-appearance-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/frontend.sqlite';
      final database = FrontendDatabase(path: path);
      await database.writeCache('device_settings', {'send_on_enter': 'false'});
      final settings = AppearanceSettings(database);
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.themeMode, ThemeMode.system);
      await settings.update(
        theme: ThemeMode.dark,
        color: AppearanceSettings.accents.last,
        colorful: false,
        locale: 'ru',
      );
      await Future.wait([
        settings.update(theme: ThemeMode.light),
        settings.update(locale: 'en'),
      ]);
      expect(settings.themeMode, ThemeMode.light);
      expect(settings.language, 'en');
      await settings.update(theme: ThemeMode.dark, locale: 'ru');
      final restored = AppearanceSettings(FrontendDatabase(path: path));
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.themeMode, ThemeMode.dark);
      expect(restored.accent, AppearanceSettings.accents.last);
      expect(restored.colorfulMenu, isFalse);
      expect(restored.language, 'ru');
      expect(
        (await database.readCache('device_settings'))['send_on_enter'],
        'false',
      );
      final db = sqlite3.open(path);
      addTearDown(db.close);
      db.execute(
        "CREATE TRIGGER fail_appearance BEFORE INSERT ON frontend_cache WHEN NEW.scope = 'appearance' BEGIN SELECT RAISE(ABORT, 'write failure'); END",
      );
      await expectLater(
        settings.update(theme: ThemeMode.light),
        throwsA(isA<SqliteException>()),
      );
      expect(settings.themeMode, ThemeMode.dark);
    },
  );
}
