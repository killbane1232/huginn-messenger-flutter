import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';

const destination = 'rns://0123456789abcdef0123456789abcdef';

void main() {
  test(
    'an explicit missing RNS file or directory cannot start a profile',
    () async {
      final dir = await Directory.systemTemp.createTemp('rns-explicit-');
      final service = MessengerService();
      addTearDown(() async {
        service.dispose();
        await dir.delete(recursive: true);
      });
      for (final path in ['${dir.path}/typo/config', dir.path]) {
        expect(
          await service.init(
            muninnAddr: destination,
            rnsConfig: path,
            dbPath: '${dir.path}/core.db',
          ),
          isFalse,
        );
      }
      expect(await dir.list().toList(), isEmpty);
      expect(service.isReady, isFalse);
    },
  );

  test('only an RNS address and a configuration path start the core', () async {
    final service = MessengerService();
    addTearDown(service.dispose);
    for (final invalid in [
      '',
      'http://127.0.0.1:8080',
      'https://server.example',
      'rns://1',
    ]) {
      expect(
        await service.init(muninnAddr: invalid, rnsConfig: 'config'),
        isFalse,
      );
      expect(
        () => messengerCreate(
          'alice',
          invalid,
          'unused',
          '1w',
          rnsConfig: 'config',
        ),
        throwsArgumentError,
      );
    }
    expect(
      await service.init(muninnAddr: destination, rnsConfig: '  '),
      isFalse,
    );
    expect(service.isReady, isFalse);
  });

  test('obsolete addresses are not carried forward as a valid destination', () {
    final config = AppConfig.fromJson({
      'username': 'alice',
      'muninn': 'https://old.example',
      'db_path': 'huginn.db',
      'chunk_ttl': '1m',
    });
    expect(config.hasRnsConnection, isFalse);
    expect(config.muninnAddr, isEmpty);
    config.muninnAddr = '  ${destination.toUpperCase()}  ';
    config.rnsConfig = '/network/config';
    expect(config.hasRnsConnection, isTrue);
    expect(config.toJson(), {
      'username': 'alice',
      'muninn': destination,
      'rns_config': '/network/config',
      'chunk_ttl': '1m',
    });
    expect(config.dbPath, 'huginn.db');
  });
}
