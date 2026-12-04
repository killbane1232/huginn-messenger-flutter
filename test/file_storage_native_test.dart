import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> _serve(SendPort output) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  output.send('http://127.0.0.1:${server.port}');
  await for (final request in server) {
    await request.drain<void>();
    if (request.uri.path == '/health') {
      request.response.write('{"status":"ok"}');
    } else if (request.method == 'POST') {
      request.response.statusCode = HttpStatus.created;
    } else {
      request.response.write('[]');
    }
    await request.response.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'FFI lists and deletes only personal attachments and downloaded copies',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'huginn-storage-native-',
      );
      final output = ReceivePort();
      final server = await Isolate.spawn(_serve, output.sendPort);
      final address = await output.first as String;
      output.close();
      final path = '${directory.path}/core.db';
      final service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      addTearDown(() async {
        service.dispose();
        await service.flushFrontendCache();
        server.kill(priority: Isolate.immediate);
        await directory.delete(recursive: true);
      });
      expect(
        await service.init(
          username: 'alice',
          muninnAddr: address,
          dbPath: path,
        ),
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
      await service.deletePersonalDownloads(['received']);
      expect(downloaded.existsSync(), isFalse);
      expect(original.existsSync(), isTrue);
      expect(
        db.select("SELECT file_id FROM chunks WHERE file_id = 'relay'"),
        hasLength(1),
      );
      expect(
        (await service.getPersonalFileStorage()).every(
          (f) => f.localPath.isEmpty,
        ),
        isTrue,
      );
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
  );
}
