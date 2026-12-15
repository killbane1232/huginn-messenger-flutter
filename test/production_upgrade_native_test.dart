import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:huginn_messenger/src/ffi/messenger_bridge.dart' as bridge;
import 'package:huginn_messenger/src/models/chat_message.dart';
import 'package:huginn_messenger/src/services/frontend_cache.dart';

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

// Older libraries may omit the public key in messenger_get_me.
String _keyFingerprint(String dbPath) {
  final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
  try {
    final stored =
        db
                .select(
                  "SELECT value FROM config_values WHERE name = 'crypto_keys'",
                )
                .single['value']
            as String;
    expect(stored.isNotEmpty, isTrue);
    return sha256.convert(utf8.encode(stored)).toString();
  } finally {
    db.close();
  }
}

// Only the fixture writer loads the previous release. It does not go through
// the RNS-only public Dart API or require a running directory.
Future<void> _writePreviousRelease(String dbPath, File manifest) async {
  final library = DynamicLibrary.open(
    Platform.environment['HUGINN_LIBRARY_PATH']!,
  );
  final create = library
      .lookupFunction<
        Int64 Function(Pointer<Utf8>, Pointer<Utf8>),
        int Function(Pointer<Utf8>, Pointer<Utf8>)
      >('messenger_create_with_config');
  const login = 'release-upgrade-fixture';
  final config = jsonEncode({
    'username': login,
    'muninn': 'http://127.0.0.1:1',
    'chunk_ttl': '1m',
  }).toNativeUtf8();
  final path = dbPath.toNativeUtf8();
  final handle = create(config, path);
  calloc.free(path);
  calloc.free(config);
  expect(handle, greaterThan(0));
  final service = MessengerService();
  try {
    final account = jsonDecode(bridge.messengerGetMe(handle)) as Map;
    final id = account['id'] as String;
    final group =
        jsonDecode(bridge.messengerCreateGroup(handle, 'release group'))['uid']
            as String;
    expect(
      jsonDecode(
        bridge.messengerSendMessage(
          handle,
          'unknown-recipient',
          'release message',
          0,
        ),
      )['status'],
      'ok',
    );
    expect(
      jsonDecode(
        bridge.messengerSendMessage(handle, group, 'release group history', 0),
      )['status'],
      'ok',
    );
    final message = ChatMessage.fromJson(
      (jsonDecode(bridge.messengerGetMessages(handle, group)) as List).single
          as Map<String, dynamic>,
    );
    final cache = FrontendCache(service.frontendDatabase);
    await cache.open(FrontendCache.scopeFor(dbPath, id, login));
    cache.previews[group] = message;
    cache.notifiedMessages.add('release-notification');
    cache.unreadChats.add(group);
    cache.filePaths['release-file'] = 'release-path';
    cache.save();
    await cache.flush();
    cache.dispose();
    await service.chatFolders.open(FrontendCache.scopeFor(dbPath, id, login));
    await service.chatFolders.saveFolder(
      name: 'release chats',
      chatIds: [group],
    );
    await service.stickers.addSticker(
      text: 'release sticker',
      categoryName: 'release collection',
      createCategory: true,
    );
    await manifest.writeAsString(
      jsonEncode({
        'userId': id,
        'username': login,
        'group': group,
        'keyFingerprint': _keyFingerprint(dbPath),
      }),
    );
  } finally {
    service.dispose();
    await bridge.messengerDestroyAsync(handle);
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
      addTearDown(() => PathProviderPlatform.instance = previousPaths);
      final dbPath = '${directory.path}/documents/huginn.db';
      if (writing) {
        await _writePreviousRelease(dbPath, manifest);
        return;
      }
      final service = MessengerService();
      addTearDown(() async {
        await service.stopCore();
        await service.flushFrontendCache();
        service.dispose();
      });
      expect(await File(dbPath).exists(), isTrue);
      final store = await RnsSettingsStore.open();
      expect(await store.load(), isNull);
      const destination = 'rns://0123456789abcdef0123456789abcdef';
      Future<void> verify() async {
        expect(service.currentUserId, matches(RegExp(r'^[0-9a-f]{32}$')));
        expect(_keyFingerprint(dbPath), baseline['keyFingerprint']);
        expect(service.currentUsername, baseline['username']);
        expect(service.config.hasRnsConnection, isTrue);
        expect(service.config.muninnAddr, destination);
        expect(service.config.chunkTtl, '1m');
        expect(
          await File('${directory.path}/documents/huginn-rns.db').exists(),
          isFalse,
        );
        expect(
          (await service.getMessages('unknown-recipient')).single.text,
          'release message',
        );
        expect(
          (await service.getMessages(baseline['group'] as String)).single.text,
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
        expect(service.hasUnreadMessages(baseline['group'] as String), isTrue);
        expect(service.filePaths['release-file'], 'release-path');
        expect(service.chatFolders.folders.single.name, 'release chats');
        expect(
          service.chatFolders.folders.single.chatIds,
          contains(baseline['group']),
        );
        await service.stickers.load();
        expect(
          service.stickers.categories
              .singleWhere((category) => category.name == 'release collection')
              .stickers,
          ['release sticker'],
        );
        final config =
            jsonDecode(bridge.messengerGetConfig(service.runtimeGeneration))
                as Map;
        expect(config['peer_id'], service.currentUserId);
        final me =
            jsonDecode(bridge.messengerGetMe(service.runtimeGeneration)) as Map;
        expect(me['legacy_peer_id'], baseline['userId']);
      }

      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final unusedPort = listener.port;
      await listener.close();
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
              destination: destination,
            ),
            onStatus: (status) {
              if (status.startsWith('2/2')) {
                cancel ??= Timer(const Duration(seconds: 1), connector.cancel);
              }
            },
          ),
          throwsA(isA<RnsSearchCancelled>()),
        );
      } finally {
        cancel?.cancel();
      }
      expect(await store.load(), isNull);
      expect(service.isReady, isFalse);
      // As in the app, complete setup after the failed first attempt and
      // open the same on-device database. No transport-specific clone.
      final selected = await RnsConnector.forService(service, store).connect(
        RnsSettings(
          destination: destination,
          mode: RnsInterfaceMode.tcp,
          host: '127.0.0.1',
          port: unusedPort,
        ),
        onStatus: (_) {},
      );
      await verify();
      final endpoint = service.currentUserId;
      await service.stopCore();
      expect(await RnsConnector.resumeSaved(service, store, selected), isTrue);
      await verify();
      expect(service.currentUserId, endpoint);
    },
    skip: Platform.environment['HUGINN_UPGRADE_FIXTURE_DIR'] == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
