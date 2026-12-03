import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/rns_settings.dart';
import 'package:huginn_messenger/src/models/app_event.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/messenger_service.dart';
import 'package:huginn_messenger/src/services/rns_settings_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Go RNS FFI connects, renames and reopens the same identity',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'huginn-flutter-rns-',
      );
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = listener.port;
      await listener.close();
      final serverDirectory = Directory('${directory.path}/server');
      await serverDirectory.create();
      final serverConfig = File('${serverDirectory.path}/config');
      await serverConfig.writeAsString('''[reticulum]
  share_instance = No
  enable_transport = Yes
[interfaces]
  [[Test TCP]]
    type = TCPServerInterface
    enabled = Yes
    listen_ip = 127.0.0.1
    listen_port = $port
''');
      final process = await Process.start(
        Platform.environment['HUGINN_RNS_MUNINN']!,
        [],
        environment: {
          'MUNINN_TRANSPORT': 'rns',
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
      final store = RnsSettingsStore(Directory('${directory.path}/client-rns'));
      await store.save(
        RnsSettings(destination: destination, host: '127.0.0.1', port: port),
      );
      final dbPath = '${directory.path}/huginn.db';
      expect(
        await service.init(
          username: 'flutter-rns-test',
          muninnAddr: destination,
          muninnServers: const [],
          dbPath: dbPath,
          rnsConfig: store.configPath,
        ),
        isTrue,
      );
      expect(service.config.isRns, isTrue);
      expect(service.config.rnsConfig, store.configPath);
      await waitConnected(service);
      expect(await service.setUsername('flutter-rns-renamed'), isTrue);
      expect(service.currentUsername, 'flutter-rns-renamed');
      expect(service.config.rnsConfig, store.configPath);
      await waitConnected(service);
      expect(await service.createGroup('RNS Flutter test'), isNotNull);
      final id = service.currentUserId;
      await service.stopCore();
      expect(
        await service.init(
          muninnAddr: destination,
          muninnServers: const [],
          dbPath: dbPath,
          rnsConfig: store.configPath,
        ),
        isTrue,
      );
      expect(service.currentUserId, id);
      expect(service.currentUsername, 'flutter-rns-renamed');
    },
    skip: Platform.environment['HUGINN_RNS_MUNINN'] == null,
    timeout: const Timeout(Duration(minutes: 4)),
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
