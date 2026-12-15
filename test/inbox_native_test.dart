import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:sqlite3/sqlite3.dart';
import 'support/offline_rns.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('batch confirmation removes only the displayed IDs from SQLite', () async {
    final dir = await Directory.systemTemp.createTemp('notification-');
    final service = MessengerService(
      frontendDatabase: FrontendDatabase(path: '${dir.path}/frontend.sqlite'),
    );
    addTearDown(() async {
      service.dispose();
      await service.flushFrontendCache();
      await dir.delete(recursive: true);
    });
    final fixture = await OfflineRns.create(dir);
    final path = '${dir.path}/core.db';
    expect(await fixture.start(service, path, username: 'alice'), isTrue);
    const chat = savedMessagesChatId;
    for (final body in ['older', 'visible', 'newer']) {
      expect(service.sendMessage(chat, body), isTrue);
    }
    final db = sqlite3.open(path);
    try {
      // The offline fixture has no remote peer. Use existing local message
      // IDs to exercise the exact same durable inbox as incoming traffic.
      db.execute(
        'INSERT INTO notification_inbox(message_uid) SELECT message_uid FROM messages',
      );
    } finally {
      db.close();
    }
    final messages = service.pendingNotifications();
    expect(messages, hasLength(3));
    final seen = messages.singleWhere((m) => m.text == 'visible');
    await service.acknowledgeNotifications([seen.msgId]);
    expect(
      service.pendingNotifications().map((m) => m.text),
      unorderedEquals(['older', 'newer']),
    );
  }, skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1');
}
