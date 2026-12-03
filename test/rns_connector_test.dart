import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/rns_settings.dart';
import 'package:huginn_messenger/src/models/rns_public_node.dart';
import 'package:huginn_messenger/src/services/rns_connector.dart';
import 'package:huginn_messenger/src/services/rns_node_directory.dart';
import 'package:huginn_messenger/src/services/rns_settings_store.dart';
import 'rns_node_directory_test.dart' show node, response;

const destination = 'rns://0123456789abcdef0123456789abcdef';
const manual = RnsSettings(
  destination: destination,
  mode: RnsInterfaceMode.tcp,
  host: '127.0.0.1',
);
const automatic = RnsSettings(
  destination: destination,
  mode: RnsInterfaceMode.publicNode,
);

void main() {
  late Directory dir;
  late RnsSettingsStore store;
  late RnsNodeDirectory directory;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('rns-connector-test-');
    store = RnsSettingsStore(dir);
    directory = RnsNodeDirectory(
      cacheDirectory: dir,
      fetch: (_) async => response([node('1.1.1.1'), node('8.8.8.8')]),
      probe: (n) async => RnsNodeProbe(
        n,
        InternetAddress(n.host),
        Duration(milliseconds: n.host.startsWith('1') ? 10 : 30),
      ),
    );
  });
  tearDown(() => dir.delete(recursive: true));
  test(
    'combined mode verifies Internet without a possible LAN shortcut',
    () async {
      final activated = <(RnsInterfaceMode, bool)>[];
      final connector = RnsConnector(
        store: store,
        directory: directory,
        stop: () async {},
        activate: (settings, verify) async {
          activated.add((settings.mode, verify));
          final config = await File(store.configPath).readAsString();
          expect(config.contains('AutoInterface'), !verify);
          return true;
        },
      );
      final selected = await connector.connect(
        const RnsSettings(
          destination: destination,
          mode: RnsInterfaceMode.autoAndPublic,
        ),
        onStatus: (_) {},
      );
      expect(activated, [
        (RnsInterfaceMode.publicNode, true),
        (RnsInterfaceMode.autoAndPublic, false),
      ]);
      expect(selected.usesAuto, isTrue);
      expect((await store.load())!.mode, RnsInterfaceMode.autoAndPublic);
    },
  );
  test(
    'an open port cannot win without a working RNS route; successful choice is persisted',
    () async {
      await store.save(manual);
      final attempts = <String>[];
      final connector = RnsConnector(
        store: store,
        directory: directory,
        stop: () async {},
        activate: (settings, verify) async {
          expect(verify, isTrue);
          expect((await store.load())!.host, manual.host);
          attempts.add(settings.host);
          return settings.host == '8.8.8.8';
        },
      );
      final selected = await connector.connect(automatic, onStatus: (_) {});
      expect(attempts, ['1.1.1.1', '8.8.8.8']);
      expect(selected.host, '8.8.8.8');
      expect((await store.load())!.host, '8.8.8.8');
      expect(
        await File(store.configPath).readAsString(),
        contains('target_host = 8.8.8.8'),
      );
    },
  );
  test(
    'failed candidates restore the saved config and reactivate the previous core',
    () async {
      await store.save(manual);
      final restored = <String>[];
      final connector = RnsConnector(
        store: store,
        directory: directory,
        stop: () async {},
        activate: (settings, verify) async {
          if (!verify) restored.add(settings.host);
          return !verify;
        },
      );
      await expectLater(
        connector.connect(automatic, onStatus: (_) {}),
        throwsStateError,
      );
      expect(restored, ['127.0.0.1']);
      expect((await store.load())!.mode, RnsInterfaceMode.tcp);
      expect(
        await File(store.configPath).readAsString(),
        manual.toReticulumConfig(),
      );
    },
  );
  test(
    'directory failure leaves the running manual connection untouched',
    () async {
      await store.save(manual);
      var stopped = false;
      final connector = RnsConnector(
        store: store,
        directory: RnsNodeDirectory(
          cacheDirectory: dir,
          fetch: (_) async => throw const SocketException('offline'),
        ),
        stop: () async {
          stopped = true;
        },
        activate: (_, _) async => fail('Must not replace the core'),
      );
      await expectLater(
        connector.connect(automatic, onStatus: (_) {}),
        throwsStateError,
      );
      expect(stopped, isFalse);
      expect((await store.load())!.host, '127.0.0.1');
    },
  );
  test(
    'restarting reuses a saved verified public node before consulting the directory',
    () async {
      final saved = automatic.withNode(
        host: '1.1.1.1',
        port: 4242,
        name: 'last node',
        latencyMs: 20,
      );
      await store.save(saved);
      var fetched = false;
      final connector = RnsConnector(
        store: store,
        directory: RnsNodeDirectory(
          cacheDirectory: dir,
          fetch: (_) async {
            fetched = true;
            throw StateError('unavailable');
          },
        ),
        stop: () async {},
        activate: (_, verify) async {
          expect(verify, isTrue);
          return true;
        },
      );
      expect(
        (await connector.connect(saved, onStatus: (_) {})).host,
        '1.1.1.1',
      );
      expect(fetched, isFalse);
    },
  );
}
