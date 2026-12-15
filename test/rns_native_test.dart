import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/ffi/messenger_bridge.dart' as bridge;
import 'package:huginn_messenger/src/models/rns_settings.dart';
import 'package:huginn_messenger/src/models/rns_public_node.dart';
import 'package:huginn_messenger/src/models/app_event.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/messenger_service.dart';
import 'package:huginn_messenger/src/services/rns_settings_store.dart';
import 'package:huginn_messenger/src/services/rns_connector.dart';
import 'package:huginn_messenger/src/services/rns_node_directory.dart';

import 'support/account_source.dart';

// These tests exercise delivery/lifecycle, not production proof-of-work costs.
const _testStamps = '''[stamps]
 destination_cost = 8
 destination_value = 8
 pr_cost = 4
 pr_value = 4
 lr_cost = 4
''';

class _LocalRnsSettingsStore extends RnsSettingsStore {
  _LocalRnsSettingsStore(super.directory);
  @override
  Future<void> writeConfig(RnsSettings settings) async {
    await super.writeConfig(settings);
    final file = File(configPath);
    await file.writeAsString('${await file.readAsString()}\n$_testStamps');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Go RNS FFI connects, renames and reopens the same identity',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'huginn-flutter-rns-',
      );
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final publicHost = Platform.environment['HUGINN_RNS_PUBLIC_HOST'];
      final port = publicHost == null
          ? listener.port
          : int.parse(Platform.environment['HUGINN_RNS_PUBLIC_PORT'] ?? '4242');
      await listener.close();
      final serverDirectory = Directory('${directory.path}/server');
      await serverDirectory.create();
      final serverConfig = File('${serverDirectory.path}/config');
      final autoServer =
          publicHost == null &&
          Platform.environment['HUGINN_RNS_SERVER_AUTO'] == '1';
      await serverConfig.writeAsString('''[reticulum]
  share_instance = No
  enable_transport = ${publicHost == null ? 'Yes' : 'No'}
${publicHost == null ? _testStamps : ''}[interfaces]
${autoServer ? '  [[Test Auto]]\n    type = AutoInterface\n    enabled = Yes\n    group_id = reticulum\n    discovery_scope = link\n    watch_interfaces = Yes\n' : ''}  [[Test TCP]]
    type = ${publicHost == null ? 'TCPServerInterface' : 'TCPClientInterface'}
    enabled = Yes
    ${publicHost == null ? 'listen_ip = 127.0.0.1\n    listen_port = $port' : 'target_host = $publicHost\n    target_port = $port'}
''');
      final process = await Process.start(
        Platform.environment['HUGINN_RNS_MUNINN']!,
        [],
        environment: {
          'MUNINN_RNS_CONFIG': serverConfig.path,
          'MUNINN_STORE_DRIVER': 'sqlite',
          'MUNINN_STORE_DSN': '${serverDirectory.path}/muninn.db',
        },
      );
      final address = Completer<String>();
      final logs = StringBuffer();
      void log(String line) {
        logs.writeln(line);

        final match = RegExp(
          r'Muninn native RNS listening on (rns://[a-f0-9]{32})',
        ).firstMatch(line);
        if (match != null && !address.isCompleted) {
          address.complete(match.group(1)!);
        }
      }

      final stdout = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(log);
      final stderr = process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(log);
      final service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      addTearDown(() async {
        await service.stopCore();
        service.dispose();
        await service.flushFrontendCache();
        process.kill();
        await process.exitCode.timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            process.kill(ProcessSignal.sigkill);
            return -1;
          },
        );
        await stdout.cancel();
        await stderr.cancel();
        await directory.delete(recursive: true);
      });
      final destination = await address.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () => throw StateError('$logs'),
      );
      if (autoServer) {
        expect(logs.toString(), contains('AutoInterface started'));
      }
      final store = publicHost == null
          ? _LocalRnsSettingsStore(Directory('${directory.path}/client-rns'))
          : RnsSettingsStore(Directory('${directory.path}/client-rns'));
      final dbPath = '${directory.path}/huginn.db';
      // Only the directory and preliminary TCP probe are fixtures. The route
      // verification below uses the real Go core and authenticated Muninn RPC.
      final selected =
          await RnsConnector.forService(
            service,
            store,
            dbPath: dbPath,
            directory: RnsNodeDirectory(
              cacheDirectory: store.directory,
              fetch: (_) async => jsonEncode({
                'data': [
                  {
                    'name': 'Local RNS fixture',
                    'host': 'node.example',
                    'port': port,
                    'status': 'online',
                    'network': 'clearnet',
                    'type': 'tcp',
                  },
                ],
              }),
              probe: (node) async => RnsNodeProbe(
                node,
                publicHost == null
                    ? InternetAddress.loopbackIPv4
                    : InternetAddress(publicHost),
                Duration.zero,
              ),
            ),
          ).connect(
            RnsSettings(
              mode: RnsInterfaceMode.publicNode,
              destination: destination,
            ),
            onStatus: (_) {},
          );
      expect(selected.host, publicHost ?? '127.0.0.1');
      expect((await store.load())!.nodeName, 'Local RNS fixture');
      expect(service.muninnConnectionState, MuninnConnectionState.connected);
      expect(service.config.hasRnsConnection, isTrue);
      expect(service.config.rnsConfig, store.configPath);
      await waitConnected(service);
      if (publicHost != null) {
        // Opt-in Internet smoke test: both sides have only this public uplink.
        expect(await service.createGroup('Public RNS route test'), isNotNull);
        await Future<void>.delayed(const Duration(seconds: 21));
        return;
      }
      expect(await service.setUsername('flutter-rns-renamed'), isTrue);
      expect(service.currentUsername, 'flutter-rns-renamed');
      expect(service.config.rnsConfig, store.configPath);
      await waitConnected(service);
      expect(await service.createGroup('RNS Flutter test'), isNotNull);
      final id = service.currentUserId;
      expect(await service.recoverRnsConnection(), isTrue);
      await waitConnected(service);
      expect(service.currentUserId, id);
      expect(await service.createGroup('After background resume'), isNotNull);
      final core = Platform.environment['HUGINN_RNS_CORE'];
      if (core != null) {
        await checkInvitations(
          service,
          directory,
          store.configPath,
          destination,
          core,
        );
      }
      await service.stopCore();
      // Simulate an engine discarded without Dart dispose: Go retains its core,
      // but the new frontend has no handle with which to stop it.
      final orphan = await bridge.messengerCreateAsync(
        'discarded-engine',
        destination,
        dbPath,
        '1w',
        rnsConfig: store.configPath,
      );
      expect(orphan, greaterThan(0));
      expect(
        await service.init(
          muninnAddr: destination,
          dbPath: dbPath,
          rnsConfig: store.configPath,
        ),
        isTrue,
      );
      expect(service.currentUserId, id);
      expect(service.currentUsername, 'flutter-rns-renamed');
      await waitConnected(service);
      await bridge.messengerDestroyAsync(orphan);
      expect(await service.createGroup('After engine recreation'), isNotNull);
      if (Platform.isMacOS &&
          Platform.environment['HUGINN_LIBRARY_PATH'] != null) {
        await checkAccountTransfer(
          service,
          directory,
          store.configPath,
          destination,
        );
      }
    },
    skip: Platform.environment['HUGINN_RNS_MUNINN'] == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );
  test(
    'Flutter core starts AutoInterface on a real host network interface',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'huginn-auto-native-',
      );
      final store = RnsSettingsStore(Directory('${directory.path}/rns'));
      await store.save(
        const RnsSettings(
          destination: 'rns://0123456789abcdef0123456789abcdef',
        ),
      );
      final file = File(store.configPath);
      // Fail the test if Go cannot start Auto; a live core alone is not proof.
      await file.writeAsString(
        (await file.readAsString()).replaceFirst(
          '[reticulum]',
          '[reticulum]\n  panic_on_interface_error = Yes',
        ),
      );
      final service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${directory.path}/frontend.sqlite',
        ),
      );
      addTearDown(() async {
        await service.stopCore();
        service.dispose();
        await service.flushFrontendCache();
        await directory.delete(recursive: true);
      });
      expect(
        await service.init(
          username: 'auto-native',
          muninnAddr: 'rns://0123456789abcdef0123456789abcdef',
          dbPath: '${directory.path}/core.db',
          rnsConfig: store.configPath,
          useAutoInterface: true,
        ),
        isTrue,
      );
      expect(service.config.rnsConfig, store.configPath);
      expect(await file.readAsString(), isNot(contains('TCPClientInterface')));
    },
    skip: Platform.environment['HUGINN_RNS_SERVER_AUTO'] != '1',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> waitConnected(MessengerService service) async {
  if (service.muninnConnectionState == MuninnConnectionState.connected) return;
  await service.events
      .firstWhere(
        (event) =>
            event is MuninnConnectionEvent &&
            event.state == MuninnConnectionState.connected,
      )
      .timeout(const Duration(seconds: 90));
}

// The second client must be a separate process because native RNS owns
// process-wide state. Exercise the same FFI calls as the invitation dialog.
Future<void> checkInvitations(
  MessengerService service,
  Directory root,
  String config,
  String address,
  String executable,
) async {
  final dir = await Directory('${root.path}/sender').create();
  final source = await File(config).copy('${dir.path}/config');
  final sender = await Process.start(executable, [
    '--stdio',
    '--rns-config',
    source.path,
    '--username',
    'inviter',
    '--muninn',
    address,
    '--db',
    '${dir.path}/sender.db',
  ], workingDirectory: dir.path);
  final errors = sender.stderr.drain<void>();
  final output = StreamIterator(
    sender.stdout.transform(utf8.decoder).transform(const LineSplitter()),
  );
  Future<Map<String, dynamic>> run(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    sender.stdin.writeln(jsonEncode({'id': op, 'op': op, ...args}));
    await sender.stdin.flush();
    while (await output.moveNext().timeout(const Duration(seconds: 60))) {
      if (!output.current.startsWith('{')) continue;
      final data = jsonDecode(output.current) as Map<String, dynamic>;
      if (data['id'] != op) continue;
      expect(data['error'], isNull);
      return data['result'] as Map<String, dynamic>;
    }
    throw StateError('Sender exited during $op');
  }

  try {
    final until = DateTime.now().add(const Duration(seconds: 60));
    while ((await run('info'))['connected'] != true) {
      if (DateTime.now().isAfter(until)) fail('Sender did not connect');
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    for (final name in ['Accept me', 'Decline me']) {
      final group = await run('group-create', {'text': name});
      expect(group.containsKey('sign_private'), isFalse);
      final result = await run('group-invite', {
        'group': group['uid'],
        'to': service.currentPeerKey,
      });
      expect(result['status'], 'ok');
    }
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    while (service.getGroupInvitations().length < 2 &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    expect(service.getGroupInvitations(), hasLength(2));
    expect(await service.recoverRnsConnection(), isTrue);
    await waitConnected(service);
    final pending = service.getGroupInvitations();
    expect(pending, hasLength(2));
    for (final msg in pending) {
      final invitation = msg.groupInvitation!;
      final accept = invitation.name == 'Accept me';
      expect(invitation.status, 'pending');
      expect(service.getGroups().any((g) => g.uid == invitation.uid), isFalse);
      final updated = service.respondGroupInvitation(msg.msgId, accept: accept);
      expect(updated.groupInvitation!.status, accept ? 'accepted' : 'declined');
      expect(service.getGroups().any((g) => g.uid == invitation.uid), accept);
      final history = await service.getMessages(msg.chatId);
      expect(
        history
            .singleWhere((m) => m.msgId == msg.msgId)
            .groupInvitation!
            .status,
        updated.groupInvitation!.status,
      );
    }
    expect(service.getGroupInvitations(), isEmpty);
    expect(service.getGroups().map((g) => g.name), contains('Accept me'));
    expect(
      service.getGroups().map((g) => g.name),
      isNot(contains('Decline me')),
    );
  } finally {
    await sender.stdin.close();
    await sender.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        sender.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    await output.cancel();
    await errors;
  }
}
