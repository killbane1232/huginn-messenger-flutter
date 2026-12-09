import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/messenger_service.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/models/peer_link.dart';

// The native fixture uses real loopback HTTP; bypass the widget binding's
// default client, which returns an empty 400 response for every request.
class _LoopbackHttp extends HttpOverrides {}

Future<void> _serveDirectory(SendPort output) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  var online = true;
  var listRequests = 0;
  var recipientRequests = 0;
  final peer = {
    'id': 'recipient-endpoint',
    'login': 'offline-recipient',
    'encryption_key': base64Encode(List.filled(32, 3)),
    'signature_key': base64Encode(List.filled(32, 4)),
    'last_seen': DateTime.now().toUtc().toIso8601String(),
    'ttl_seconds': 120,
  };
  output.send('http://127.0.0.1:${server.port}');
  await for (final request in server) {
    request.response.headers.contentType = ContentType.json;
    if (request.uri.path == '/health') {
      request.response.write('{"status":"ok"}');
    } else if (request.uri.path == '/test/requests') {
      request.response.write(
        jsonEncode({'list': listRequests, 'recipient': recipientRequests}),
      );
    } else if (request.uri.path == '/test/offline') {
      online = false;
      request.response.write('{}');
    } else if (request.uri.path == '/api/v1/peers') {
      if (request.method == 'GET') {
        listRequests++;
        request.response.write(jsonEncode(online ? [peer] : []));
      } else {
        await request.drain<void>();
        request.response.statusCode = HttpStatus.created;
      }
    } else if (request.uri.path.startsWith('/api/v1/keys/')) {
      final matches =
          request.uri.path == '/api/v1/keys/offline-recipient' &&
          request.uri.queryParameters['signature'] == peer['signature_key'];
      if (matches) recipientRequests++;
      if (!matches) {
        request.response.write('[]');
      } else if (online) {
        request.response.write(jsonEncode([peer]));
      } else {
        request.response.statusCode = HttpStatus.notFound;
        request.response.write('{"error":"peer not found"}');
      }
    } else {
      request.response.write('[]');
    }
    await request.response.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'stored offline recipient accepts text and files after restart',
    () async {
      final port = ReceivePort();
      final server = await Isolate.spawn(_serveDirectory, port.sendPort);
      final directory = await Directory.systemTemp.createTemp(
        'huginn-offline-',
      );
      var service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      final client = _LoopbackHttp().createHttpClient(null);
      addTearDown(() async {
        service.dispose();
        await service.flushFrontendCache();
        client.close(force: true);
        server.kill(priority: Isolate.immediate);
        port.close();
        await directory.delete(recursive: true);
      });
      final address = await port.first as String;
      final dbPath = '${directory.path}/huginn.db';
      expect(
        await service.init(
          username: 'sender',
          dbPath: dbPath,
          muninnAddr: address,
        ),
        isTrue,
      );
      expect(service.searchPeers('offline-recipient'), isEmpty);
      final link = PeerLink.fromPeerKey(
        'offline-recipient:${base64Encode(List.filled(32, 4))}',
      )!;
      final shared = service.searchPeers(link.url).single;
      expect(shared.key, link.peerKey);
      expect(service.setPeerName(shared.key, 'Мой контакт'), isTrue);
      expect(service.searchPeers('мой контакт').single.key, shared.key);
      expect(service.setPeerName('invalid-key', 'bad'), isFalse);
      expect(service.sendMessage(shared.key, 'hello via peer link'), isTrue);
      expect(
        (await service.getMessages(shared.key)).single.sendFailed,
        isFalse,
      );
      final recipient = service.getPeers().singleWhere(
        (peer) => peer.key == link.peerKey,
      );
      expect(
        service.searchPeers('offline-recipient').single.key,
        recipient.key,
      );
      final countersRequest = await client.getUrl(
        Uri.parse('$address/test/requests'),
      );
      final counters =
          jsonDecode(
                await utf8.decoder.bind(await countersRequest.close()).join(),
              )
              as Map;
      expect(counters['list'], 0);
      expect(counters['recipient'], greaterThan(0));
      final request = await client.postUrl(Uri.parse('$address/test/offline'));
      final response = await request.close();
      expect(response.statusCode, HttpStatus.ok);
      await response.drain<void>();
      service.dispose();
      await service.flushFrontendCache();

      service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      expect(await service.init(dbPath: dbPath), isTrue);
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
      final attachment = File('${directory.path}/attachment.txt');
      await attachment.writeAsString('offline attachment');
      expect(
        service.sendFile(recipient.key, 'with file', attachment.path),
        isTrue,
      );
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
      expect(await service.init(dbPath: dbPath), isTrue);
      expect(await service.getMessages(recipient.key), hasLength(3));
      expect(
        service.filePaths[messages.last.files.single.fileId],
        attachment.path,
      );
      server.kill(priority: Isolate.immediate);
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
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
  );
}
