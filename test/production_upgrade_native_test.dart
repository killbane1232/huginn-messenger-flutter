import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:huginn_messenger/src/models/rns_public_node.dart';
import 'package:huginn_messenger/src/models/rns_settings.dart';
import 'package:huginn_messenger/src/services/messenger_service.dart';
import 'package:huginn_messenger/src/services/rns_connector.dart';
import 'package:huginn_messenger/src/services/rns_node_directory.dart';
import 'package:huginn_messenger/src/services/rns_search_cancellation.dart';
import 'package:huginn_messenger/src/services/rns_settings_store.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationDocumentsPath() async => '$root/documents';
  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
}

Future<void> _serve((SendPort, int) options) async {
  final server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    options.$2,
  );
  options.$1.send(server.port);
  await for (final request in server) {
    if (request.uri.path == '/health') {
      request.response.write('{"status":"ok"}');
    } else if (request.method == 'POST' &&
        request.uri.path == '/api/v1/peers') {
      await request.drain<void>();
      request.response.statusCode = HttpStatus.created;
    } else {
      request.response.headers.contentType = ContentType.json;
      request.response.write('[]');
    }
    await request.response.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'production release database survives upgrade and cancelled RNS switch',
    () async {
      final directory = Directory(
        Platform.environment['HUGINN_UPGRADE_FIXTURE_DIR']!,
      );
      final writing = Platform.environment['HUGINN_UPGRADE_PHASE'] == 'write';
      final manifest = File('${directory.path}/baseline.json');
      final baseline = writing
          ? <String, dynamic>{}
          : jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      await Directory('${directory.path}/documents').create(recursive: true);
      final previousPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(directory.path);
      final receive = ReceivePort();
      final server = await Isolate.spawn(_serve, (
        receive.sendPort,
        writing ? 0 : baseline['port'] as int,
      ));
      final port = await receive.first as int;
      receive.close();
      final address = 'http://127.0.0.1:$port';
      final service = MessengerService();
      addTearDown(() async {
        await service.stopCore();
        await service.flushFrontendCache();
        service.dispose();
        server.kill(priority: Isolate.immediate);
        PathProviderPlatform.instance = previousPaths;
      });
      expect(
        await service.init(
          username: writing ? 'release-upgrade-fixture' : null,
          muninnAddr: writing ? address : '',
          muninnServers: writing ? [address] : null,
        ),
        isTrue,
      );
      expect(
        await File('${directory.path}/documents/huginn.db').exists(),
        isTrue,
      );
      expect(
        await File('${directory.path}/documents/huginn-rns.db').exists(),
        isFalse,
      );
      expect(service.config.isRns, isFalse);
      expect(service.config.muninnAddr, address);

      if (writing) {
        expect(
          service.sendMessage('unknown-recipient', 'release message'),
          isTrue,
        );
        final group = await service.createGroup('release group');
        expect(group, isNotNull);
        expect(
          service.sendMessage(group!.uid, 'release group history'),
          isTrue,
        );
        await service.getMessagesPaginated(group.uid, limit: 1);
        expect(
          service.markMessageForNotification('release-notification'),
          isTrue,
        );
        await service.stickers.addSticker(
          text: 'release sticker',
          categoryName: 'release collection',
          createCategory: true,
        );
        await service.flushFrontendCache();
        await manifest.writeAsString(
          jsonEncode({
            'port': port,
            'userId': service.currentUserId,
            'username': service.currentUsername,
            'group': group.uid,
            'config': jsonDecode(service.snapshotConnection()),
          }),
        );
      } else {
        Future<void> verify() async {
          expect(service.currentUserId, baseline['userId']);
          expect(service.currentUsername, baseline['username']);
          expect(service.config.isRns, isFalse);
          expect(service.config.muninnAddr, address);
          expect(
            (await service.getMessages('unknown-recipient')).single.text,
            'release message',
          );
          expect(
            (await service.getMessages(
              baseline['group'] as String,
            )).single.text,
            'release group history',
          );
          expect(
            service.getGroups().any((g) => g.uid == baseline['group']),
            isTrue,
          );
          expect(
            service.messagePreviews[baseline['group']]!.text,
            'release group history',
          );
          expect(
            service.markMessageForNotification('release-notification'),
            isFalse,
          );
          await service.stickers.load();
          expect(
            service.stickers.categories
                .singleWhere(
                  (category) => category.name == 'release collection',
                )
                .stickers,
            ['release sticker'],
          );
          final config = jsonDecode(service.snapshotConnection()) as Map;
          expect(config['peer_id'], (baseline['config'] as Map)['peer_id']);
        }

        await verify();
        final listener = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final unusedPort = listener.port;
        await listener.close();
        final store = RnsSettingsStore(
          Directory('${directory.path}/support/rns'),
        );
        final connector = RnsConnector.forService(
          service,
          store,
          directory: RnsNodeDirectory(
            cacheDirectory: store.directory,
            fetch: (_) async => jsonEncode({
              'data': [
                {
                  'host': 'fixture.example',
                  'name': 'fixture',
                  'port': unusedPort,
                  'status': 'online',
                  'network': 'clearnet',
                  'type': 'tcp',
                },
              ],
            }),
            probe: (node) async =>
                RnsNodeProbe(node, InternetAddress.loopbackIPv4, Duration.zero),
          ),
        );
        Timer? cancel;
        try {
          await expectLater(
            connector.connect(
              const RnsSettings(
                mode: RnsInterfaceMode.publicNode,
                destination: 'rns://0123456789abcdef0123456789abcdef',
              ),
              onStatus: (status) {
                if (status.startsWith('2/2')) {
                  cancel ??= Timer(
                    const Duration(seconds: 1),
                    connector.cancel,
                  );
                }
              },
            ),
            throwsA(isA<RnsSearchCancelled>()),
          );
        } finally {
          cancel?.cancel();
        }
        expect(await store.load(), isNull);
        await verify();
      }
    },
    skip: Platform.environment['HUGINN_UPGRADE_FIXTURE_DIR'] == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
