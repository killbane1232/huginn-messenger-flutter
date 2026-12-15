import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';

import 'support/offline_rns.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
