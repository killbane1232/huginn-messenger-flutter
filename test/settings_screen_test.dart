import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';

class _SettingsService extends MessengerService {
  final value = AppConfig(
    username: 'alice',
    muninnAddr: 'rns://0123456789abcdef0123456789abcdef',
    rnsConfig: '/private/config',
    chunkTtl: '1m',
  );
  @override
  AppConfig get config => value;
}

void main() {
  for (final size in [const Size(390, 844), const Size(1120, 800)]) {
    testWidgets(
      'connection settings expose only the current RNS network at $size',
      (tester) async {
        final service = _SettingsService();
        addTearDown(service.dispose);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(home: SettingsScreen(service: service)),
        );
        await tester.tap(find.byKey(const ValueKey('settings-connection')));
        await tester.pumpAndSettle();
        expect(find.text('RNS network'), findsOneWidget);
        expect(find.text(service.value.muninnAddr), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(find.text('Save'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
