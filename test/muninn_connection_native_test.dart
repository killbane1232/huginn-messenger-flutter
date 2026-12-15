import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/rns_connector.dart';

import 'support/offline_rns.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'RNS restarts rebuild only a missing config of the committed connection',
    () async {
      final root = await Directory.systemTemp.createTemp('huginn-rns-restore-');
      final fixture = await OfflineRns.create(root);
      final store = fixture.store;
      final config = File(store.configPath);
      final saved = fixture.settings;
      final dbPath = '${root.path}/core.db';
      final service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${root.path}/frontend.sqlite',
        ),
      );
      addTearDown(() async {
        await service.stopCore();
        await service.flushFrontendCache();
        service.dispose();
        await root.delete(recursive: true);
      });

      await config.delete();
      await RnsConnector.forService(
        service,
        store,
        dbPath: dbPath,
      ).connect(saved, onStatus: (_) {});
      final identity = service.currentUserId;
      expect(identity, isNotEmpty);
      expect(await config.readAsString(), saved.toReticulumConfig());

      // Simulate another Flutter engine claiming this database. Validation
      // must precede replace_existing so the old session remains usable.
      final typo = Directory('${root.path}/typo');
      for (final invalid in ['${typo.path}/config', root.path]) {
        expect(
          await messengerCreateAsync(
            'replacement',
            saved.address,
            dbPath,
            '1w',
            rnsConfig: invalid,
          ),
          lessThan(0),
        );
        expect(messengerGetMe(service.runtimeGeneration), contains(identity!));
      }
      expect(await typo.exists(), isFalse);

      await config.delete();
      expect(await service.setUsername('alice'), isTrue);
      expect(await config.readAsString(), saved.toReticulumConfig());
      await service.stopCore();
      await config.delete();
      // An explicit call still must not create the file implicitly.
      expect(await fixture.start(service, dbPath), isFalse);
      expect(await config.exists(), isFalse);
      expect(await service.recoverRnsConnection(), isTrue);
      expect(await config.readAsString(), saved.toReticulumConfig());
      expect(service.currentUserId, identity);
      expect(service.currentUsername, 'alice');

      await config.delete();
      final directory = await Directory(config.path).create();
      expect(await service.setUsername('should-not-save'), isFalse);
      expect(service.isReady, isTrue);
      expect(await directory.exists(), isTrue);
      expect(service.currentUsername, 'alice');
      await directory.delete();
      await store.saveConnection(
        const RnsSettings(
          destination: 'rns://abcdef0123456789abcdef0123456789',
        ),
      );
      expect(await service.recoverRnsConnection(), isFalse);
      expect(service.isReady, isTrue);
      expect(await config.exists(), isFalse);
      await store.saveConnection(saved);
      expect(await service.recoverRnsConnection(), isTrue);
      expect(service.currentUserId, identity);
      expect(service.currentUsername, 'alice');
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'native RNS connection states survive stop and resume while offline',
    () async {
      final root = await Directory.systemTemp.createTemp('huginn-state-');
      final fixture = await OfflineRns.create(root);
      final service = MessengerService(
        frontendDatabase: FrontendDatabase(
          path: '${root.path}/frontend.sqlite',
        ),
      );
      final states = <MuninnConnectionState>[];
      final events = service.events.listen((e) {
        if (e is MuninnConnectionEvent) states.add(e.state);
      });
      addTearDown(() async {
        await events.cancel();
        await service.stopCore();
        await service.flushFrontendCache();
        service.dispose();
        await root.delete(recursive: true);
      });
      expect(
        await fixture.start(service, '${root.path}/core.db', username: 'alice'),
        isTrue,
      );
      expect(service.muninnConnectionState, MuninnConnectionState.connecting);
      await service.stopCore();
      expect(service.muninnConnectionState, MuninnConnectionState.disconnected);
      expect(await service.recoverRnsConnection(), isTrue);
      expect(service.muninnConnectionState, MuninnConnectionState.connecting);
      expect(
        states,
        containsAllInOrder([
          MuninnConnectionState.connecting,
          MuninnConnectionState.disconnected,
          MuninnConnectionState.connecting,
        ]),
      );
      expect(service.currentUsername, 'alice');
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
  );
}
