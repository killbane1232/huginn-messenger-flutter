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
        Long Function(Pointer<Utf8>, Pointer<Utf8>),
        int Function(Pointer<Utf8>, Pointer<Utf8>)
      >('messenger_create_with_config');
  const login = 'release-upgrade-fixture';
  final previousDay = DateTime.now().toUtc().subtract(const Duration(days: 1));
  final timedStart = DateTime.utc(
    previousDay.year,
    previousDay.month,
    previousDay.day,
  );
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
    // Write the release's single JSON map explicitly. Its first read must
    // migrate to per-chat rows even when the new client no longer writes it.
    await service.frontendDatabase.writeCache(
      FrontendCache.scopeFor(dbPath, id, login),
      {
        'previews': jsonEncode({group: message.toJson()}),
        'notified_messages': jsonEncode(['release-notification']),
        'unread_chats': jsonEncode([group]),
        'file_paths': jsonEncode({'release-file': 'release-path'}),
      },
    );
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
        'timedStart': timedStart.millisecondsSinceEpoch ~/ 1000,
      }),
    );
  } finally {
    service.dispose();
    await bridge.messengerDestroyAsync(handle);
  }

  // Seed the actual release schema only after the old core has stopped.
  // The old timestamp makes immediate expiry at upgrade observable.
  final db = sqlite3.open(dbPath);
  try {
    for (final (id, created, seconds) in [
      ('legacy-untimed', DateTime.utc(2020), 0),
      ('legacy-timed', timedStart, const Duration(days: 7).inSeconds),
    ]) {
      db.execute(
        'INSERT INTO chunks(file_id,chunk_index,data,created_at,ttl_seconds) '
        'VALUES (?,0,?,?,?)',
        [
          id,
          [1, 2, 3],
          created.toIso8601String(),
          seconds,
        ],
      );
    }
  } finally {
    db.close();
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
      final upgradeStarted = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      int? migratedAt;
      Future<void> verify() async {
        expect(service.currentUserId, matches(RegExp(r'^[0-9a-f]{32}$')));
        expect(_keyFingerprint(dbPath), baseline['keyFingerprint']);
        expect(service.currentUsername, baseline['username']);
        expect(service.config.hasRnsConnection, isTrue);
        expect(service.config.muninnAddr, destination);
        expect(service.config.chunkTtl, '1m');
        final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
        try {
          final migrated = db
              .select(
                "SELECT ttl_seconds, unixepoch(created_at) AS started "
                "FROM chunks WHERE file_id='legacy-untimed'",
              )
              .single;
          expect(migrated['ttl_seconds'], const Duration(days: 365).inSeconds);
          expect(
            migrated['started'],
            inInclusiveRange(
              upgradeStarted,
              DateTime.now().millisecondsSinceEpoch ~/ 1000,
            ),
          );
          migratedAt ??= migrated['started'] as int;
          expect(
            migrated['started'],
            migratedAt,
            reason: 'Restart must not renew retention.',
          );
          final timed = db
              .select(
                "SELECT ttl_seconds, unixepoch(created_at) AS started "
                "FROM chunks WHERE file_id='legacy-timed'",
              )
              .single;
          expect(timed['ttl_seconds'], const Duration(days: 7).inSeconds);
          expect(timed['started'], baseline['timedStart']);
        } finally {
          db.close();
        }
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
