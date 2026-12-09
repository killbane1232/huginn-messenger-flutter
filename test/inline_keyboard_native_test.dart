import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> _serveBotDirectory(SendPort output) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final peer = {
    'login': 'keyboard-bot',
    'encryption_key': base64Encode(List.filled(32, 3)),
    'signature_key': base64Encode(List.filled(32, 4)),
  };
  output.send('http://127.0.0.1:${server.port}');
  await for (final request in server) {
    request.response.headers.contentType = ContentType.json;
    if (request.uri.path == '/health') {
      request.response.write('{"status":"ok"}');
    } else if (request.method == 'POST') {
      await request.drain<void>();
      request.response.statusCode = HttpStatus.created;
    } else if (request.uri.path == '/api/v1/peers' ||
        request.uri.path.startsWith('/api/v1/keys/')) {
      request.response.write(jsonEncode([peer]));
    } else {
      request.response.write('[]');
    }
    await request.response.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native callback is queued durably and hidden after restart', () async {
    final port = ReceivePort();
    final server = await Isolate.spawn(_serveBotDirectory, port.sendPort);
    final directory = await Directory.systemTemp.createTemp('huginn-buttons-');
    final corePath = '${directory.path}/core.db';
    MessengerService createService() => MessengerService(
      frontendDatabase: FrontendDatabase(path: '${directory.path}/frontend.db'),
    );
    var service = createService();
    var serviceDisposed = false;
    Future<void> closeService() async {
      if (serviceDisposed) return;
      serviceDisposed = true;
      service.dispose();
      await service.flushFrontendCache();
    }

    addTearDown(() async {
      await closeService();
      server.kill(priority: Isolate.immediate);
      port.close();
      await directory.delete(recursive: true);
    });
    expect(
      await service.init(
        username: 'player',
        dbPath: corePath,
        muninnAddr: await port.first as String,
      ),
      isTrue,
    );
    expect(service.searchPeers('keyboard-bot'), isEmpty);
    final bot = Peer(
      login: 'keyboard-bot',
      encryptionKey: base64Encode(List.filled(32, 3)),
      signatureKey: base64Encode(List.filled(32, 4)),
    );
    await closeService();

    // Transport/decryption is tested in Go; seed the resulting incoming row to
    // exercise Dart -> C ABI -> outbox and the real frontend history/event path.
    final database = sqlite3.open(corePath);
    final timestamp = DateTime.now().toUtc();
    database.execute(
      'INSERT INTO stored_peers(login, peer_id, encryption_key, signature_key, last_seen, is_fake) VALUES (?, ?, ?, ?, ?, FALSE)',
      [
        bot.login,
        bot.key,
        bot.encryptionKey,
        bot.signatureKey,
        timestamp.toIso8601String(),
      ],
    );
    final message = {
      'msg_id': 'menu',
      'from': bot.login,
      'chat_id': bot.key,
      'text': 'Choose',
      'timestamp': timestamp.toIso8601String(),
      'reply_markup': {
        'inline_keyboard': [
          [
            {'text': 'Карта', 'callback_data': 'map:2:9'},
          ],
        ],
      },
    };
    database.execute(
      'INSERT INTO messages(message_uid, login, sender_login, chat_id, data, created_at, state_updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [
        'menu',
        bot.key,
        bot.login,
        bot.key,
        jsonEncode(message),
        timestamp.microsecondsSinceEpoch,
        timestamp.microsecondsSinceEpoch,
      ],
    );
    database.close();
    service = createService();
    serviceDisposed = false;
    expect(await service.init(dbPath: corePath), isTrue);
    final events = <AppEvent>[];
    final subscription = service.events.listen(events.add);
    final original = (await service.getMessagesPaginated(bot.key)).single;
    expect(
      original.replyMarkup!.inlineKeyboard.single.single.callbackData,
      'map:2:9',
    );
    expect(
      service.sendCallback(original.msgId, 0, 0, expectedRevision: 1),
      isFalse,
    );
    expect(
      service.sendCallback(original.msgId, 0, 0, expectedRevision: 0),
      isTrue,
    );
    expect(service.sendCallback(original.msgId, 0, 1), isFalse);
    expect(service.sendCallback('missing', 0, 0), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(events.whereType<MessageEvent>(), isEmpty);
    expect(service.hasUnreadMessages(bot.key), isFalse);
    expect(service.pendingNotifications(), isEmpty);
    expect(
      (await service.getMessagesPaginated(bot.key, limit: 1)).single.msgId,
      'menu',
    );
    expect(
      await service.getMessagesPaginated(bot.key, limit: 1, offset: 1),
      isEmpty,
    );
    await subscription.cancel();
    await closeService();

    final persisted = sqlite3.open(corePath);
    final hidden = persisted.select(
      "SELECT data FROM messages WHERE json_extract(data, '\$.hidden') = 1",
    );
    expect(hidden, hasLength(1));
    final callback =
        jsonDecode(utf8.decode(hidden.single['data'] as List<int>))
            as Map<String, dynamic>;
    expect(callback['reply_parameters'], {'message_id': 'menu'});
    expect(callback['callback_query']['data'], 'map:2:9');
    expect(callback['callback_query']['button_text'], 'Карта');
    expect(
      persisted.select('SELECT file_id FROM pending_chunks WHERE file_id = ?', [
        callback['msg_id'],
      ]),
      isNotEmpty,
    );
    persisted.close();

    service = createService();
    serviceDisposed = false;
    expect(await service.init(dbPath: corePath), isTrue);
    expect((await service.getMessages(bot.key)).single.msgId, 'menu');
    expect(service.messagePreviews[bot.key]!.msgId, 'menu');
    expect(service.hasUnreadMessages(bot.key), isFalse);
    expect(
      service.sendMessage(
        bot.key,
        'original outgoing',
        replyToMessageId: 'menu',
      ),
      isTrue,
    );
    final outgoing = (await service.getMessages(
      bot.key,
    )).firstWhere((m) => m.from == 'player');
    final edited = service.editMessage(outgoing, 'first edit');
    expect(outgoing.replyToMessageId, 'menu');
    expect(edited, isNotNull);
    expect(edited!.revision, 1);
    expect(edited.msgId, outgoing.msgId);
    expect(service.editMessage(outgoing, 'stale edit'), isNull);
    final newest = service.editMessage(edited, 'latest edit');
    expect(newest!.revision, 2);
    expect(service.editMessage(original, 'cannot edit bot'), isNull);
    await closeService();
    service = createService();
    serviceDisposed = false;
    expect(await service.init(dbPath: corePath), isTrue);
    final restored = (await service.getMessages(
      bot.key,
    )).firstWhere((m) => m.msgId == outgoing.msgId);
    expect(restored.text, 'latest edit');
    expect(restored.revision, 2);
    expect(restored.revisionId, newest.revisionId);
    expect(restored.timestamp, outgoing.timestamp);
    expect(restored.replyToMessageId, 'menu');
    final attachment = File('${directory.path}/reply.txt');
    await attachment.writeAsString('reply attachment');
    expect(
      service.sendFile(bot.key, '', attachment.path, replyToMessageId: 'menu'),
      isTrue,
    );
    final fileReply = (await service.getMessages(
      bot.key,
    )).firstWhere((m) => m.files.isNotEmpty);
    expect(fileReply.replyToMessageId, 'menu');
    expect(fileReply.isHidden, isFalse);
    expect(service.hasUnreadMessages(bot.key), isFalse);
  }, skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1');
}
