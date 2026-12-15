import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/config.dart';
import 'package:huginn_messenger/src/models/rns_settings.dart';
import 'package:huginn_messenger/src/services/rns_settings_store.dart';
import 'package:huginn_messenger/src/services/rns_search_cancellation.dart';
import 'package:huginn_messenger/src/widgets/rns_setup_screen.dart';

const destination = 'rns://0123456789abcdef0123456789abcdef';
void main() {
  testWidgets('cancel search returns to editable connection settings', (
    tester,
  ) async {
    final pending = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: RnsSetupScreen(
          initial: const RnsSettings(
            destination: destination,
            mode: RnsInterfaceMode.publicNode,
          ),
          onConnect: (_) => pending.future,
          onCancel: () => pending.completeError(const RnsSearchCancelled()),
        ),
      ),
    );
    await tapConnect(tester);
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();
    await tester.tap(find.text('Cancel search'));
    await tester.pumpAndSettle();
    expect(find.text('Connection search cancelled.'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Connect'))
          .onPressed,
      isNotNull,
    );
  });
  testWidgets(
    'automatic Internet setup hides IP and shows selection progress',
    (tester) async {
      final progress = ValueNotifier('Loading public nodes');
      final complete = Completer<void>();
      RnsSettings? connected;
      await tester.pumpWidget(
        MaterialApp(
          home: RnsSetupScreen(
            initial: const RnsSettings(destination: destination),
            progress: progress,
            onConnect: (settings) {
              connected = settings;
              return complete.future;
            },
          ),
        ),
      );
      await tester.tap(find.text('AutoInterface (local network)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Internet (automatic node)').last);
      await tester.pumpAndSettle();
      expect(find.text('TCP node host'), findsNothing);
      await tapConnect(tester);
      await tester.pump();
      expect(connected!.mode, RnsInterfaceMode.publicNode);
      expect(connected!.host, isEmpty);
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pump();
      expect(find.text('Loading public nodes'), findsOneWidget);
      progress.value = 'Verifying RNS route';
      await tester.pump();
      expect(find.text('Verifying RNS route'), findsOneWidget);
      complete.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      progress.dispose();
    },
  );
  test('RNS destination and config survive serialization', () {
    final config = AppConfig.fromJson({
      'muninn': destination,
      'rns_config': '/private/config',
    });
    expect(config.hasRnsConnection, isTrue);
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
  test('Auto uses standard LAN discovery without a TCP host', () {
    const settings = RnsSettings(destination: destination);
    expect(settings.validationError, isNull);
    final config = settings.toReticulumConfig();
    expect(config, contains('type = AutoInterface'));
    expect(config, contains('group_id = reticulum'));
    expect(config, contains('watch_interfaces = Yes'));
    expect(config, isNot(contains('TCPClientInterface')));
    expect(config, isNot(contains('target_host')));
    expect(RnsSettings.fromJson(settings.toJson()).mode, RnsInterfaceMode.auto);
  });
  test(
    'legacy settings keep TCP and combined mode requires a valid TCP host',
    () {
      final legacy = RnsSettings.fromJson({
        'destination': destination,
        'host': '127.0.0.1',
        'port': 4242,
      });
      expect(legacy.mode, RnsInterfaceMode.tcp);
      expect(legacy.toReticulumConfig(), isNot(contains('AutoInterface')));
      const both = RnsSettings(
        mode: RnsInterfaceMode.autoAndTcp,
        destination: destination,
        host: 'node.example',
      );
      final config = both.toReticulumConfig();
      expect(config, contains('type = AutoInterface'));
      expect(config, contains('type = TCPClientInterface'));
      expect(
        RnsSettings.fromJson(both.toJson()).mode,
        RnsInterfaceMode.autoAndTcp,
      );
      expect(
        const RnsSettings(
          mode: RnsInterfaceMode.autoAndTcp,
          destination: destination,
        ).validationError,
        isNotNull,
      );
    },
  );
  testWidgets('fresh setup connects with Auto without asking for an IP', (
    tester,
  ) async {
    RnsSettings? connected;
    await tester.pumpWidget(
      MaterialApp(
        home: RnsSetupScreen(
          onConnect: (settings) async {
            connected = settings;
          },
        ),
      ),
    );
    expect(find.text('TCP node host'), findsNothing);
    await tester.enterText(
      find.widgetWithText(TextField, 'Muninn destination'),
      destination,
    );
    await tapConnect(tester);
    await tester.pumpAndSettle();
    expect(connected!.mode, RnsInterfaceMode.auto);
    expect(connected!.host, isEmpty);
  });
  testWidgets('switching interfaces keeps the TCP fields and destination', (
    tester,
  ) async {
    RnsSettings? connected;
    await tester.pumpWidget(
      MaterialApp(
        home: RnsSetupScreen(
          initial: const RnsSettings(
            mode: RnsInterfaceMode.tcp,
            destination: destination,
            host: '10.0.2.2',
          ),
          onConnect: (settings) async {
            connected = settings;
          },
        ),
      ),
    );
    await tester.tap(find.text('TCP node'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AutoInterface (local network)').last);
    await tester.pumpAndSettle();
    expect(find.text('TCP node host'), findsNothing);
    await tester.tap(find.text('AutoInterface (local network)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AutoInterface + TCP').last);
    await tester.pumpAndSettle();
    expect(find.text('10.0.2.2'), findsOneWidget);
    await tapConnect(tester);
    await tester.pumpAndSettle();
    expect(connected!.mode, RnsInterfaceMode.autoAndTcp);
    expect(connected!.host, '10.0.2.2');
  });
  test('connection cannot inject Reticulum config or use an HTTP URL', () {
    for (final host in [
      'localhost\n[interfaces]',
      '127.0.0.1 # comment',
      'https://node.example',
      'node.example:4242',
      '',
    ]) {
      final settings = RnsSettings(
        mode: RnsInterfaceMode.tcp,
        destination: destination,
        host: host,
      );
      expect(settings.validationError, isNotNull, reason: host);
      expect(settings.toReticulumConfig, throwsFormatException);
    }
    expect(
      const RnsSettings(
        mode: RnsInterfaceMode.tcp,
        destination: destination,
        host: '::1',
      ).validationError,
      isNull,
    );
    expect(
      const RnsSettings(
        mode: RnsInterfaceMode.tcp,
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
        const RnsSettings(
          mode: RnsInterfaceMode.tcp,
          destination: destination,
          host: '192.168.1.10',
        ),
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
          mode: RnsInterfaceMode.tcp,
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
            initial: const RnsSettings(
              mode: RnsInterfaceMode.tcp,
              destination: 'rns://',
              host: '',
            ),
            onConnect: (_) async {
              calls++;
              throw StateError('offline');
            },
          ),
        ),
      );
      await tapConnect(tester);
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
      await tapConnect(tester);
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.textContaining('Connection failed.'), findsOneWidget);
      await tapConnect(tester);
      await tester.pumpAndSettle();
      expect(calls, 2);
    },
  );
}

Future<void> tapConnect(WidgetTester tester) async {
  await tester.pumpAndSettle();
  final button = find.widgetWithText(FilledButton, 'Connect');
  await tester.scrollUntilVisible(
    button,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(button);
}
