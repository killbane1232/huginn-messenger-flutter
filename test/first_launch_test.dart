import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';

const _temporaryLogin = '550e8400-e29b-41d4-a716-446655440000';

class _FirstLaunchService extends MessengerService {
  AppConfig value = AppConfig(
    username: _temporaryLogin,
    muninnAddr: 'https://first.example',
  );
  bool saveSucceeds = true;
  int connectionSaves = 0;
  Future<bool>? pendingRnsSave;
  final logins = <String>[];

  @override
  AppConfig get config => value;

  @override
  bool saveConfig(AppConfig config) {
    connectionSaves++;
    if (saveSucceeds) value = config;
    return saveSucceeds;
  }

  @override
  Future<bool> saveRnsConfig(AppConfig config) async {
    connectionSaves++;
    final ok = await pendingRnsSave!;
    if (ok) value = config;
    return ok;
  }

  @override
  Future<bool> setUsername(String username) async {
    logins.add(username);
    value.username = username;
    return true;
  }
}

void main() {
  late _FirstLaunchService service;
  late int completions;
  setUp(() {
    service = _FirstLaunchService();
    completions = 0;
  });
  tearDown(() => service.dispose());

  Future<void> show(WidgetTester tester, {Size? size}) async {
    if (size != null) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
    }
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => completions > 0
              ? const Scaffold(body: Text('Chats'))
              : FirstLaunchScreen(
                  service: service,
                  onComplete: () => setState(() => completions++),
                ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> continueSetup(WidgetTester tester) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, 'Continue');
    if (find.byType(SettingsScreen).evaluate().isNotEmpty) {
      await tester.scrollUntilVisible(
        button,
        300,
        scrollable: find.byType(Scrollable).first,
      );
    } else {
      await tester.ensureVisible(button);
    }
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  for (final size in [const Size(390, 844), const Size(1120, 800)]) {
    testWidgets('connection precedes login and relogin at $size', (
      tester,
    ) async {
      await show(tester, size: size);
      expect(find.text('Connect to Muninn'), findsOneWidget);
      expect(find.text('Muninn servers'), findsOneWidget);
      expect(find.text('RNS network'), findsOneWidget);
      expect(find.byType(FirstLoginScreen), findsNothing);
      expect(find.text('Scan relogin QR code'), findsNothing);
      expect(find.byKey(const ValueKey('settings-profile')), findsNothing);
      expect(find.byType(BackButton), findsNothing);

      final server = find.widgetWithText(TextField, 'New Muninn server');
      await tester.ensureVisible(server);
      await tester.enterText(server, ' https://SECOND.example:443/ ');
      await continueSetup(tester);

      expect(service.connectionSaves, 1);
      expect(service.value.allMuninnServers, [
        'https://first.example',
        'https://second.example',
      ]);
      expect(service.value.username, _temporaryLogin);
      expect(service.logins, isEmpty);
      expect(completions, 0);
      expect(find.byType(FirstLoginScreen), findsOneWidget);
      expect(find.text('Scan relogin QR code'), findsOneWidget);
      expect(find.text('Connect to Muninn'), findsNothing);

      await tester.enterText(find.widgetWithText(TextField, 'Login'), 'alice');
      await continueSetup(tester);
      expect(service.logins, ['alice']);
      expect(completions, 1);
      expect(find.text('Chats'), findsOneWidget);
      expect(
        service.value.allMuninnServers,
        contains('https://second.example'),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('failed connection save stays on setup and allows retry', (
    tester,
  ) async {
    service.saveSucceeds = false;
    await show(tester);
    await continueSetup(tester);
    expect(find.text('Failed to save'), findsOneWidget);
    expect(find.byType(FirstLoginScreen), findsNothing);
    expect(completions, 0);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    service.saveSucceeds = true;
    await continueSetup(tester);
    expect(service.connectionSaves, 2);
    expect(find.byType(FirstLoginScreen), findsOneWidget);
    expect(completions, 0);
  });

  testWidgets('empty server list cannot advance to login', (tester) async {
    await show(tester);
    await tester.tap(find.byTooltip('Remove server'));
    await tester.pumpAndSettle();
    await continueSetup(tester);
    expect(find.text('Add at least one Muninn server'), findsOneWidget);
    expect(service.connectionSaves, 0);
    expect(find.byType(FirstLoginScreen), findsNothing);
    expect(completions, 0);
  });

  testWidgets('RNS setup waits for saving before showing login', (
    tester,
  ) async {
    service.value = AppConfig(
      username: _temporaryLogin,
      muninnAddr: 'rns://0123456789abcdef0123456789abcdef',
      rnsConfig: '/private/config',
    );
    final pending = Completer<bool>();
    service.pendingRnsSave = pending.future;
    await show(tester);
    await continueSetup(tester);
    expect(service.connectionSaves, 1);
    expect(find.text('Saving…'), findsOneWidget);
    expect(find.byType(FirstLoginScreen), findsNothing);
    expect(completions, 0);

    pending.complete(true);
    await tester.pumpAndSettle();
    expect(find.byType(FirstLoginScreen), findsOneWidget);
    expect(service.value.rnsConfig, '/private/config');
    expect(service.value.username, _temporaryLogin);
    expect(completions, 0);
  });
}
