import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/messenger_service.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/models/peer_link.dart';
import 'package:huginn_messenger/src/models/send_result.dart';

import 'package:sqlite3/sqlite3.dart';
import 'support/offline_rns.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'stored offline recipient accepts text and files after restart',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'huginn-offline-',
      );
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

      final dbPath = '${directory.path}/huginn.db';
      final fixture = await OfflineRns.create(directory);
      expect(await fixture.start(service, dbPath, username: 'sender'), isTrue);
      expect(service.searchPeers('offline-recipient'), isEmpty);
      final link = PeerLink.fromPeerKey(
        'offline-recipient:${base64Encode(List.filled(32, 4))}',
      )!;
      final attachment = File('${directory.path}/attachment.txt');
      await attachment.writeAsString('offline attachment');
      // A lookup with an unavailable directory must leave the Dart event
      // loop responsive until the native result is available.
      var ticks = 0;
      final frames = Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => ticks++,
      );
      final failed = await service
          .sendAttachment(link.peerKey, 'unknown peer', attachment.path)
          .whenComplete(frames.cancel);
      expect(ticks, greaterThan(0));
      expect(failed.status, SendStatus.savedForRetry);
      expect(failed.error, 'recipient not found');
      expect(failed.messageId, isNotEmpty);
      expect(
        (await service.getMessages(link.peerKey)).single.msgId,
        failed.messageId,
      );
      await service.stopCore();
      // Seed a previously discovered contact. The route stays offline.
      final db = sqlite3.open(dbPath);
      try {
        db.execute(
          'INSERT INTO stored_peers(login, peer_id, encryption_key, signature_key, last_seen, is_fake) VALUES (?, ?, ?, ?, ?, FALSE)',
          [
            'offline-recipient',
            link.peerKey,
            base64Encode(List.filled(32, 3)),
            base64Encode(List.filled(32, 4)),
            DateTime.utc(2020).toIso8601String(),
          ],
        );
      } finally {
        db.close();
      }
      expect(await fixture.start(service, dbPath), isTrue);
      final shared = service.searchPeers(link.url).single;
      expect(shared.key, link.peerKey);
      expect(service.setPeerName(shared.key, 'Мой контакт'), isTrue);
      expect(service.searchPeers('мой контакт').single.key, shared.key);
      expect(service.setPeerName('invalid-key', 'bad'), isFalse);
      final retry = await service.retryAttachment(failed.messageId);
      expect(retry.status, SendStatus.queued);
      expect(retry.messageId, failed.messageId);
      final retried = (await service.getMessages(shared.key)).single;
      expect(retried.sendFailed, isFalse);
      expect(retried.msgId, failed.messageId);
      final recipient = service.getPeers().singleWhere(
        (peer) => peer.key == link.peerKey,
      );
      expect(
        service.searchPeers('offline-recipient').single.key,
        recipient.key,
      );
      service.dispose();
      await service.flushFrontendCache();

      service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      expect(await fixture.start(service, dbPath), isTrue);
      final restored = service.getPeers().singleWhere(
        (p) => p.key == recipient.key,
      );
      expect(restored.online, isFalse);
      expect(restored.displayName, 'Мой контакт');
      expect(restored.displayLogin, 'offline-recipient');
      expect(restored.encryptionKey, recipient.encryptionKey);
      expect(
        service.sendMessage(recipient.key, 'offline after restart'),
        isTrue,
      );
      expect(service.lastSendError, isNull);
      var handledOtherEvents = false;
      Timer.run(() => handledOtherEvents = true);
      final sending = service.sendAttachment(
        recipient.key,
        'with file',
        attachment.path,
      );
      final overlapping = await service.sendAttachment(
        recipient.key,
        'duplicate',
        attachment.path,
      );
      expect(overlapping.status, SendStatus.rejected);
      expect((await sending).status, SendStatus.queued);
      expect(handledOtherEvents, isTrue);
      final messages = await service.getMessages(recipient.key);
      expect(messages, hasLength(3));
      expect(messages.every((message) => !message.sendFailed), isTrue);
      expect(messages.last.files.single.filePath, attachment.path);
      service.dispose();
      await service.flushFrontendCache();

      service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      expect(await fixture.start(service, dbPath), isTrue);
      expect(await service.getMessages(recipient.key), hasLength(3));
      expect(
        service.filePaths[messages.last.files.single.fileId],
        attachment.path,
      );

      expect(service.sendMessage(recipient.key, 'directory is down'), isTrue);
      final retained = await service.getMessages(recipient.key);
      expect(retained, hasLength(4));
      expect(retained.every((message) => !message.sendFailed), isTrue);
      expect(service.setPeerName(recipient.key, ''), isTrue);
      expect(service.searchPeers('мой контакт'), isEmpty);
      expect(
        service
            .getPeers()
            .singleWhere((p) => p.key == recipient.key)
            .displayName,
        'offline-recipient',
      );
      // stopCore must not destroy a handle underneath an active worker.
      final pending = service.sendAttachment(
        recipient.key,
        'before shutdown',
        attachment.path,
      );
      await service.stopCore();
      expect((await pending).queued, isTrue);
      expect(await fixture.start(service, dbPath), isTrue);
      expect(
        (await service.getMessages(recipient.key)).last.text,
        'before shutdown',
      );
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
