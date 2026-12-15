import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:sqlite3/sqlite3.dart';
import 'support/offline_rns.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'an expired offline queue retains one retryable message and the original TTL',
    () async {
      final dir = await Directory.systemTemp.createTemp('delivery-status-');
      final path = '${dir.path}/core.db';
      final service = MessengerService(
        frontendDatabase: FrontendDatabase(path: '${dir.path}/frontend.sqlite'),
      );
      addTearDown(() async {
        service.dispose();
        await service.flushFrontendCache();
        await dir.delete(recursive: true);
      });
      final fixture = await OfflineRns.create(dir);
      expect(await fixture.start(service, path, username: 'alice'), isTrue);
      final chat = (await service.createGroup('offline'))!.uid;
      expect(service.sendMessage(chat, 'Retry in place', ttl: 1), isTrue);
      final original = (await service.getHistoryPage(chat)).messages.single;
      expect(original.delivery, MessageDelivery.queued);
      expect(original.deliveryUpdatedAt, greaterThan(0));
      expect(original.sendFailed, isFalse);
      await service.stopCore();
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await fixture.start(service, path), isTrue);
      final expired = (await service.getHistoryPage(chat)).messages.single;
      expect(expired.msgId, original.msgId);
      expect(expired.delivery, MessageDelivery.expiredUnconfirmed);
      expect(expired.sendError, 'delivery_unconfirmed');
      expect(expired.shouldReplace(original), isTrue);
      expect(
        (await service.getChatPreviews([chat]))[chat]!.deliveryUnconfirmed,
        isTrue,
      );

      final retried = service.retryMessage(expired.msgId);
      expect(retried, isNotNull);
      expect(retried!.msgId, original.msgId);
      expect(retried.delivery, MessageDelivery.queued);
      expect(retried.sendFailed, isFalse);
      expect(retried.shouldReplace(expired), isTrue);
      expect(expired.shouldReplace(retried), isFalse);
      final record = (await service.getHistoryPage(chat)).messages.single;
      expect(record.msgId, original.msgId);
      expect(record.deliveryUpdatedAt, retried.deliveryUpdatedAt);
      final db = sqlite3.open(path, mode: OpenMode.readOnly);
      try {
        expect(
          db.select(
            'SELECT DISTINCT ttl_seconds FROM pending_chunks WHERE file_id=?',
            [record.msgId],
          ).single['ttl_seconds'],
          1,
        );
      } finally {
        db.close();
      }
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
  );
}
