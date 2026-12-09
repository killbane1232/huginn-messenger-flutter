import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/rns_settings.dart';
import 'package:huginn_messenger/src/services/rns_settings_transfer.dart';
import 'package:huginn_messenger/src/widgets/rns_setup_screen.dart';

import 'rns_settings_test.dart' show destination, tapConnect;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('miguelruivo.flutter.plugins.filepicker');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Object? picked;
  Uint8List? exported;
  Future<Object?> Function(MethodCall)? handler;

  void selectJson(String text) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    picked = [
      {'name': 'connection.json', 'size': bytes.length, 'bytes': bytes},
    ];
  }

  setUp(() {
    picked = null;
    exported = null;
    handler = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (handler != null) return handler!(call);
      if (call.method == 'custom') return picked;
      if (call.method == 'save') {
        exported = call.arguments['bytes'] as Uint8List;
        expect(call.arguments['fileName'], 'huginn-rns-connection.json');
        return '/selected/connection.json';
      }
      throw StateError('Unexpected file picker call: ${call.method}');
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  for (final mode in RnsInterfaceMode.values) {
    test('export and import preserve ${mode.name} connection', () async {
      final settings = RnsSettings(
        destination: destination,
        mode: mode,
        host: mode.usesTcp ? 'node.example' : '',
        port: 5242,
        nodeName: mode.usesPublic ? 'Общий узел' : '',
        nodeLatencyMs: mode.usesPublic ? 17 : null,
      );
      expect(await RnsSettingsTransfer.exportSettings(settings), isTrue);
      selectJson(utf8.decode(exported!));
      final imported = await RnsSettingsTransfer.importSettings();
      expect(imported!.toJson(), settings.toJson());
    });
  }

  test(
    'legacy connections and automatic mode without a selected node import',
    () {
      final legacy = RnsSettingsTransfer.decode(
        jsonEncode({
          'destination': destination,
          'host': 'node.example',
          'port': 5242,
        }),
      );
      expect(legacy.mode, RnsInterfaceMode.tcp);
      final automatic = RnsSettingsTransfer.decode(
        jsonEncode({'destination': destination, 'mode': 'publicNode'}),
      );
      expect(automatic.host, isEmpty);
      expect(automatic.validationError, isNull);
    },
  );

  test('rejects malformed or invalid connections with a format error', () {
    final valid = {
      'destination': destination,
      'mode': 'tcp',
      'host': 'node.example',
      'port': 4242,
    };
    for (final text in [
      'not JSON',
      '[]',
      'null',
      '{}',
      jsonEncode({...valid, 'destination': 'https://node.example'}),
      jsonEncode({...valid, 'mode': 'unknown'}),
      jsonEncode({...valid, 'host': 'node.example\n[interfaces]'}),
      jsonEncode({...valid, 'host': 42}),
      jsonEncode({...valid, 'port': 0}),
      jsonEncode({...valid, 'port': 65536}),
      jsonEncode({...valid, 'port': '4242'}),
    ]) {
      expect(
        () => RnsSettingsTransfer.decode(text),
        throwsFormatException,
        reason: text,
      );
    }
  });

  testWidgets('exports edited fields and imports without connecting', (
    tester,
  ) async {
    RnsSettings? connected;
    Widget screen(int key) => MaterialApp(
      home: RnsSetupScreen(
        key: ValueKey(key),
        initial: const RnsSettings(
          destination: destination,
          mode: RnsInterfaceMode.tcp,
          host: 'old.example',
        ),
        onConnect: (settings) async => connected = settings,
      ),
    );
    await tester.pumpWidget(screen(1));
    await tester.enterText(
      find.widgetWithText(TextField, 'TCP node host'),
      'new.example',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'TCP node port'),
      '5242',
    );
    await tester.ensureVisible(find.text('Export config'));
    await tester.tap(find.text('Export config'));
    await tester.pumpAndSettle();
    expect(exported, isNotNull);
    expect(connected, isNull);

    selectJson(utf8.decode(exported!));
    await tester.pumpWidget(screen(2));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import config'));
    await tester.pumpAndSettle();
    expect(find.text('new.example'), findsOneWidget);
    expect(find.text('5242'), findsOneWidget);
    expect(connected, isNull);
    await tapConnect(tester);
    await tester.pumpAndSettle();
    expect(connected!.host, 'new.example');
    expect(connected!.port, 5242);
  });

  testWidgets('import replaces the mode and cached public node', (
    tester,
  ) async {
    RnsSettings? connected;
    const imported = RnsSettings(
      destination: destination,
      mode: RnsInterfaceMode.publicNode,
      host: 'new.example',
      port: 5242,
      nodeName: 'Новый узел',
      nodeLatencyMs: 17,
    );
    selectJson(jsonEncode(imported.toJson()));
    await tester.pumpWidget(
      MaterialApp(
        home: RnsSetupScreen(
          initial: const RnsSettings(destination: destination),
          onConnect: (settings) async => connected = settings,
        ),
      ),
    );
    await tester.tap(find.text('Import config'));
    await tester.pumpAndSettle();
    expect(find.text('Internet (automatic node)'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Last selected: Новый узел · new.example:5242'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.text('Last selected: Новый узел · new.example:5242'),
      findsOneWidget,
    );
    expect(find.text('TCP node host'), findsNothing);
    expect(connected, isNull);
    await tapConnect(tester);
    await tester.pumpAndSettle();
    expect(connected!.toJson(), imported.toJson());
  });

  testWidgets('invalid import and cancelled dialogs keep form values', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RnsSetupScreen(
          initial: const RnsSettings(destination: destination),
          onConnect: (_) async {},
        ),
      ),
    );
    selectJson('{"destination":"invalid","mode":"tcp"}');
    await tester.tap(find.text('Import config'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Import failed.'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      destination,
    );
    expect(find.text('AutoInterface (local network)'), findsOneWidget);
    handler = (_) async => null;
    await tester.tap(find.text('Import config'));
    await tester.pumpAndSettle();
    expect(find.textContaining('RNS config imported.'), findsNothing);
    await tester.tap(find.text('Export config'));
    await tester.pumpAndSettle();
    expect(find.text('RNS config exported.'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      destination,
    );
  });

  testWidgets('file dialogs and connection attempts lock config actions', (
    tester,
  ) async {
    final picker = Completer<Object?>();
    final connecting = Completer<void>();
    handler = (_) => picker.future;
    await tester.pumpWidget(
      MaterialApp(
        home: RnsSetupScreen(
          initial: const RnsSettings(destination: destination),
          onConnect: (_) => connecting.future,
        ),
      ),
    );
    void expectLocked() {
      for (final button in tester.widgetList<OutlinedButton>(
        find.byType(OutlinedButton),
      )) {
        expect(button.onPressed, isNull);
      }
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
    }

    await tester.tap(find.text('Import config'));
    await tester.pump();
    expectLocked();
    picker.complete(null);
    await tester.pumpAndSettle();
    await tapConnect(tester);
    await tester.pump();
    expectLocked();
    connecting.complete();
    await tester.pumpAndSettle();
  });
}
