import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/config.dart';
import 'package:huginn_messenger/src/models/rns_settings.dart';
import 'package:huginn_messenger/src/services/rns_settings_store.dart';
import 'package:huginn_messenger/src/widgets/rns_setup_screen.dart';

const destination = 'rns://0123456789abcdef0123456789abcdef';
void main() {
  test('RNS destination and config survive serialization', () {
    final config = AppConfig.fromJson({
      'muninn': destination,
      'rns_config': '/private/config',
    });
    expect(config.isRns, isTrue);
    expect(AppConfig.fromJson(config.toJson()).rnsConfig, '/private/config');
    expect(
      AppConfig.normalizeMuninnAddr(destination.toUpperCase()),
      destination,
    );
    for (final invalid in [
      '$destination/',
      '$destination:4242',
      '$destination?x=1',
      '$destination#x',
      'rns://short',
      'rns://user@0123456789abcdef0123456789abcdef',
    ]) {
      expect(AppConfig.isValidMuninnAddr(invalid), isFalse, reason: invalid);
    }
  });
  test('connection cannot inject Reticulum config or use an HTTP URL', () {
    for (final host in [
      'localhost\n[interfaces]',
      '127.0.0.1 # comment',
      'https://node.example',
      'node.example:4242',
      '',
    ]) {
      final settings = RnsSettings(destination: destination, host: host);
      expect(settings.validationError, isNotNull, reason: host);
      expect(settings.toReticulumConfig, throwsFormatException);
    }
    expect(
      const RnsSettings(destination: destination, host: '::1').validationError,
      isNull,
    );
    expect(
      const RnsSettings(
        destination: destination,
        host: 'localhost',
        port: 65536,
      ).validationError,
      isNotNull,
    );
  });
  test(
    'restart reloads destination and TCP node without changing identity',
    () async {
      final dir = await Directory.systemTemp.createTemp('rns-settings-');
      addTearDown(() => dir.delete(recursive: true));
      final store = RnsSettingsStore(dir);
      expect(await store.load(), isNull);
      final identity = File('${dir.path}/identity');
      await identity.writeAsString('persistent identity');
      await store.save(
        const RnsSettings(destination: destination, host: '192.168.1.10'),
      );
      final restored = await RnsSettingsStore(dir).load();
      expect(restored!.address, destination);
      expect(restored.host, '192.168.1.10');
      expect(
        await File(store.configPath).readAsString(),
        contains('target_port = 4242'),
      );
      await store.save(
        const RnsSettings(
          destination: destination,
          host: '10.0.2.2',
          port: 4243,
        ),
      );
      expect(await identity.readAsString(), 'persistent identity');
    },
  );
  testWidgets(
    'setup validates input and allows retry after connection failure',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: RnsSetupScreen(
            onConnect: (_) async {
              calls++;
              throw StateError('offline');
            },
          ),
        ),
      );
      await tester.tap(find.text('Connect'));
      await tester.pump();
      expect(calls, 0);
      await tester.enterText(
        find.widgetWithText(TextField, 'Muninn destination'),
        destination,
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'TCP node host'),
        '127.0.0.1',
      );
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.textContaining('Connection failed.'), findsOneWidget);
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(calls, 2);
    },
  );
}
