import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';

import 'support/offline_rns.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'RNS keeps local messages, pending delivery, failures and profile across restart',
    () async {
      final directory = await Directory.systemTemp.createTemp('huginn-muninn-');
      final dbPath = '${directory.path}/core.db';
      final fixture = await OfflineRns.create(directory);
      var service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      addTearDown(() async {
        service.dispose();
        await service.flushFrontendCache();
        await directory.delete(recursive: true);
      });
      expect(await fixture.start(service, dbPath, username: 'alice'), isTrue);
      expect(service.config.muninnAddr, fixture.settings.address);
      expect(service.config.rnsConfig, fixture.store.configPath);
      final identity = service.currentUserId;
      expect(
        service.sendMessage('unknown-recipient', 'keep this message'),
        isTrue,
      );
      expect(service.lastSendError, isNull);
      final failed = (await service.getMessages('unknown-recipient')).single;
      expect(failed.sendError, 'recipient not found');
      expect(failed.text, 'keep this message');
      expect(service.retryMessage(failed.msgId), isNull);
      expect((await service.getMessages('unknown-recipient')).length, 1);
      final group = await service.createGroup('delivery regression');
      expect(group, isNotNull);
      expect(
        service.sendFile(
          group!.uid,
          'attachment',
          '${directory.path}/missing.txt',
        ),
        isFalse,
      );
      expect(service.lastSendError, 'cannot read attachment');
      expect(await service.getMessages(group.uid), isEmpty);
      expect(service.sendMessage(group.uid, 'durably queued'), isTrue);
      expect(service.lastSendError, isNull);
      expect(
        (await service.getMessages(group.uid)).single.text,
        'durably queued',
      );

      expect(await service.setUsername('bob'), isTrue);
      expect(service.currentUsername, 'bob');
      expect(service.currentUserId, identity);

      await service.getMessagesPaginated(group.uid, limit: 1);
      expect(service.messagePreviews[group.uid]!.text, 'durably queued');
      expect(service.markMessageForNotification('already-notified'), isTrue);

      service.dispose();
      await service.flushFrontendCache();
      service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      expect(await fixture.start(service, dbPath), isTrue);
      expect(service.currentUsername, 'bob');
      expect(service.currentUserId, identity);
      expect(service.messagePreviews[group.uid]!.text, 'durably queued');
      expect(service.markMessageForNotification('already-notified'), isFalse);
      expect(service.config.muninnAddr, fixture.settings.address);
      expect(service.config.rnsConfig, fixture.store.configPath);
      expect(
        (await service.getMessages(group.uid)).single.text,
        'durably queued',
      );
      expect(service.deleteChat(''), isFalse);
      final restoredFailure = (await service.getMessages(
        'unknown-recipient',
      )).single;
      expect(restoredFailure.msgId, failed.msgId);
      expect(restoredFailure.sendFailed, isTrue);
      expect(
        service.deleteFailedMessage('unknown-recipient', failed.msgId),
        isTrue,
      );
      expect(await service.getMessages('unknown-recipient'), isEmpty);
      expect(service.deleteChat(group.uid), isTrue);
      expect(await service.getMessages(group.uid), isEmpty);
      expect(service.getHiddenChatIds(), contains(group.uid));
      expect(service.messagePreviews, isNot(contains(group.uid)));
      service.dispose();
      await service.flushFrontendCache();
      service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      expect(await fixture.start(service, dbPath), isTrue);
      expect(await service.getMessages(group.uid), isEmpty);
      expect(await service.getMessages('unknown-recipient'), isEmpty);
      expect(service.getHiddenChatIds(), contains(group.uid));
      expect(service.getGroups().map((g) => g.uid), contains(group.uid));
      expect(service.sendMessage(group.uid, 'new conversation'), isTrue);
      expect(service.getHiddenChatIds(), isNot(contains(group.uid)));
      expect(
        (await service.getMessages(group.uid)).single.text,
        'new conversation',
      );
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
  );
}
