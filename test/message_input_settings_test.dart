import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/message_input_settings.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late String path;
  late MessageInputSettings settings;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('huginn-input-');
    path = '${directory.path}/frontend.sqlite';
    settings = MessageInputSettings(FrontendDatabase(path: path));
    await settings.load();
  });
  tearDown(() async {
    settings.dispose();
    await directory.delete(recursive: true);
  });

  test('existing databases use platform defaults until a choice is saved', () {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      expect(settings.sendOnEnter(platform), isFalse);
    }
    for (final platform in [
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    ]) {
      expect(settings.sendOnEnter(platform), isTrue);
    }
  });

  test('both choices survive reopening the database', () async {
    for (final value in [true, false]) {
      await settings.setSendOnEnter(value);
      final restored = MessageInputSettings(FrontendDatabase(path: path));
      await restored.load();
      for (final platform in TargetPlatform.values) {
        expect(restored.sendOnEnter(platform), value);
      }
      restored.dispose();
    }
  });

  test('failed save preserves the previous choice and can be retried', () async {
    await settings.setSendOnEnter(false);
    final db = sqlite3.open(path);
    addTearDown(db.close);
    db.execute(
      "CREATE TRIGGER fail_input BEFORE INSERT ON frontend_cache WHEN NEW.key = 'send_on_enter' BEGIN SELECT RAISE(ABORT, 'write failure'); END",
    );
    await expectLater(
      settings.setSendOnEnter(true),
      throwsA(isA<SqliteException>()),
    );
    expect(settings.sendOnEnter(TargetPlatform.macOS), isFalse);
    db.execute('DROP TRIGGER fail_input');
    await settings.setSendOnEnter(true);
    expect(settings.sendOnEnter(TargetPlatform.macOS), isTrue);
  });
}
