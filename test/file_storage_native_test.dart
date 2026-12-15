import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/models/file_storage.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/offline_rns.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('FFI lists and deletes only personal attachments and downloaded copies', () async {
    final directory = await Directory.systemTemp.createTemp(
      'huginn-storage-native-',
    );

    final path = '${directory.path}/core.db';
    final service = MessengerService(
      frontendDatabase: FrontendDatabase(
        path: '${directory.path}/frontend.sqlite',
      ),
    );
    addTearDown(() async {
      service.dispose();
      await service.flushFrontendCache();

      await directory.delete(recursive: true);
    });
    expect(
      await (await OfflineRns.create(
        directory,
      )).start(service, path, username: 'alice'),
      isTrue,
    );
    final original = File('${directory.path}/original.txt')
      ..writeAsStringSync('original');
    final downloaded = File('${directory.path}/downloaded.txt')
      ..writeAsStringSync('downloaded');
    final db = sqlite3.open(path);
    addTearDown(db.close);
    db.execute('PRAGMA busy_timeout = 5000');
    final message = jsonEncode({
      'from': 'alice',
      'files': [
        {
          'file_id': 'sent',
          'filename': 'original.txt',
          'file_path': original.path,
        },
        {'file_id': 'received', 'filename': 'downloaded.txt'},
      ],
    });
    db.execute(
      'INSERT INTO messages(message_uid, login, sender_login, chat_id, data, created_at) VALUES (?, ?, ?, ?, ?, ?)',
      [
        'message',
        'bob',
        'alice',
        'bob',
        message,
        DateTime.now().microsecondsSinceEpoch,
      ],
    );
    for (final id in ['sent', 'received', 'relay']) {
      db.execute(
        'INSERT INTO chunks(file_id, chunk_index, data, created_at, ttl_seconds) VALUES (?, 0, ?, ?, 3600)',
        [
          id,
          [1, 2, 3],
          DateTime.now().toIso8601String(),
        ],
      );
    }
    db.execute(
      'INSERT INTO file_downloads(file_id, first_seen_at, expires_at, completed_at, local_path) VALUES (?, ?, ?, ?, ?)',
      ['received', 1, 2, 1, downloaded.path],
    );
    final files = await service.getPersonalFileStorage();
    expect(files.map((f) => f.fileId), unorderedEquals(['sent', 'received']));
    expect(files.firstWhere((f) => f.fileId == 'received').downloadBytes, 10);
    await expectLater(
      service.clearPersonalFileChunks(['sent', 'relay']),
      throwsStateError,
    );
    expect(db.select('SELECT file_id FROM chunks'), hasLength(3));
    await service.clearPersonalFileChunks(['sent']);
    expect(
      db.select("SELECT file_id FROM chunks WHERE file_id = 'sent'"),
      isEmpty,
    );
    expect(original.existsSync(), isTrue);
    await expectLater(
      service.deletePersonalDownloads(['sent']),
      throwsStateError,
    );
    // A pre-upgrade path may point at a pre-existing user file.
    expect((await service.storedFile('received'))!.canDelete, isFalse);
    await expectLater(
      service.deletePersonalDownloads(['received']),
      throwsStateError,
    );
    await expectLater(service.retryFileDownload('relay'), throwsStateError);
    expect(downloaded.existsSync(), isTrue);
    expect(original.existsSync(), isTrue);
    expect(
      db.select("SELECT file_id FROM chunks WHERE file_id = 'relay'"),
      hasLength(1),
    );
    // The FFI request has one explicit TTL for delivery. It must not
    // shorten attachment retention, even when both share one message.
    const day = Duration(days: 1);
    const year = Duration(days: 365);
    final group = await service.createGroup('retention');
    final queued = await service.sendAttachment(
      group!.uid,
      'caption',
      original.path,
      ttl: day.inSeconds,
    );
    expect(queued.status, SendStatus.queued);
    final queuedFileId = queued.message!.files.single.fileId;
    final queuedRows = db.select(
      'SELECT file_id, ttl_seconds FROM pending_chunks WHERE file_id IN (?, ?)',
      [queued.messageId, queuedFileId],
    );
    Set<int> ttlFor(String id) => {
      for (final row in queuedRows)
        if (row['file_id'] == id) row['ttl_seconds'] as int,
    };
    expect(ttlFor(queued.messageId), {day.inSeconds});
    expect(ttlFor(queuedFileId), {year.inSeconds});

    // Saved Messages reconstructs a genuine managed download from the
    // encrypted chunks without network access or forged deletion receipts.
    final sent = await service.sendAttachment(
      savedMessagesChatId,
      'saved file',
      original.path,
      ttl: day.inSeconds,
    );
    expect(sent.status, SendStatus.queued);
    final meta = sent.message!.files.single;
    final id = meta.fileId;
    final stored = db.select(
      'SELECT DISTINCT ttl_seconds FROM chunks WHERE file_id = ?',
      [id],
    );
    expect(stored.single['ttl_seconds'], year.inSeconds);

    Future<StoredFile> completed() async {
      for (var i = 0; i < 200; i++) {
        final item = await service.storedFile(id);
        if (item?.status == DownloadStatus.ready) return item!;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      fail('The core never published the saved download');
    }

    final first = await completed();
    expect(first.canDelete, isTrue);
    expect(first.localPath, isNot(original.path));
    expect(await File(first.localPath).readAsString(), 'original');
    expect(await service.localFilePath(meta), first.localPath);
    await expectLater(
      service.deletePersonalDownloads([id, 'received']),
      throwsStateError,
    );
    expect(await File(first.localPath).exists(), isTrue);
    await service.deletePersonalDownloads([id]);
    expect(await File(first.localPath).exists(), isFalse);
    expect(await service.localFilePath(meta), isNull);
    final removed = await service.storedFile(id);
    expect(removed!.status, DownloadStatus.deleted);
    expect(removed.canRetry, isTrue);
    await service.retryFileDownload(id);
    final second = await completed();
    expect(await File(second.localPath).readAsString(), 'original');

    // The copy itself becomes a protected original for a failed forward.
    final forwarded = await service.sendAttachment(
      'offline-contact',
      'forward',
      second.localPath,
    );
    expect(forwarded.status, SendStatus.savedForRetry);
    expect((await service.storedFile(id))!.canDelete, isFalse);
    await expectLater(service.deletePersonalDownloads([id]), throwsStateError);
    expect(service.deleteChat('offline-contact'), isTrue);
    expect((await service.storedFile(id))!.canDelete, isTrue);

    // Reuse a real download receipt and simulate two chats referring to
    // the same incoming attachment. Deleting the first must keep the link.
    db.execute('UPDATE messages SET chat_id=? WHERE message_uid=?', [
      'group-a',
      sent.messageId,
    ]);
    db.execute(
      'INSERT INTO messages(message_uid, login, sender_login, chat_id, data, created_at) '
      'SELECT ?,login,sender_login,?,data,created_at FROM messages WHERE message_uid=?',
      ['shared-message', 'group-b', sent.messageId],
    );
    service.chatDraft('group-a').input.text = 'remove this draft';
    service.chatDraft('group-b').input.text = 'keep this draft';
    expect(service.deleteChat('group-a'), isTrue);
    expect(service.chatDraft('group-a').empty, isTrue);
    expect(service.chatDraft('group-b').input.text, 'keep this draft');
    expect((await service.storedFile(id))!.referenced, isTrue);
    expect(service.deleteChat('group-b'), isTrue);
    final detached = await service.storedFile(id);
    expect(detached!.referenced, isFalse);
    expect(detached.canDelete, isTrue);
    expect(detached.canRetry, isFalse);
    expect(await File(detached.localPath).readAsString(), 'original');
    await service.deletePersonalDownloads([id]);
    expect(await File(second.localPath).exists(), isFalse);

    expect(await original.readAsString(), 'original');
    expect(await downloaded.readAsString(), 'downloaded');
  }, skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1');
}
