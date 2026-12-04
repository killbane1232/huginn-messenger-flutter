import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/message_input_settings.dart';
import 'package:huginn_messenger/src/widgets/message_input_settings_tile.dart';

class _MemoryDatabase extends FrontendDatabase {
  final values = <String, Map<String, String>>{};
  bool failSave = false;

  @override
  Future<Map<String, String>> readCache(String scope) async =>
      Map.of(values[scope] ?? {});

  @override
  Future<void> writeCache(String scope, Map<String, String> updates) async {
    if (failSave) throw StateError('write failure');
    values.putIfAbsent(scope, () => {}).addAll(updates);
  }
}

class _Messenger extends MessengerService {
  _Messenger(_MemoryDatabase database) : super(frontendDatabase: database);

  final sent = <({String to, String text})>[];
  bool acceptSend = true;

  @override
  Future<List<ChatMessage>> getMessagesPaginated(
    String peerId, {
    int limit = 64,
    int offset = 0,
  }) async => [];

  @override
  bool sendMessage(String to, String text, {int ttl = 0}) {
    sent.add((to: to, text: text));
    return acceptSend;
  }
}

void main() {
  late _MemoryDatabase database;
  late _Messenger service;
  setUp(() {
    database = _MemoryDatabase();
    service = _Messenger(database);
  });
  tearDown(() {
    service.dispose();
  });

  final input = find.widgetWithText(TextField, 'Type a message...');
  TextField field(WidgetTester tester) => tester.widget<TextField>(input);

  Future<void> showChat(
    WidgetTester tester,
    TargetPlatform platform, {
    bool isGroup = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: ChatScreen(
          service: service,
          peerId: isGroup ? 'group' : 'alice',
          peerName: isGroup ? 'Group' : 'Alice',
          isGroup: isGroup,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> enter(
    WidgetTester tester, {
    bool shift = false,
    bool numpad = false,
  }) async {
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(
      numpad ? LogicalKeyboardKey.numpadEnter : LogicalKeyboardKey.enter,
      // Flutter's legacy Windows test key map has no numpad Enter entry.
      // Use Linux's event encoding while retaining the tested widget platform.
      platform: numpad ? 'linux' : null,
    );
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
  }

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    for (final switched in [false, true]) {
      testWidgets('Enter and Shift+Enter on $platform, switched=$switched', (
        tester,
      ) async {
        final defaultSend = !MessageInputSettings.isMobile(platform);
        final sendOnEnter = switched ? !defaultSend : defaultSend;
        if (switched) {
          await service.messageInputSettings.setSendOnEnter(sendOnEnter);
        }
        await showChat(tester, platform);
        expect(field(tester).keyboardType, TextInputType.multiline);
        expect(
          field(tester).textInputAction,
          sendOnEnter ? TextInputAction.send : TextInputAction.newline,
        );

        for (final numpad in [false, true]) {
          await tester.enterText(input, 'firstsecond');
          field(tester).controller!.selection = const TextSelection.collapsed(
            offset: 5,
          );
          await enter(tester, shift: sendOnEnter, numpad: numpad);
          expect(field(tester).controller!.text, 'first\nsecond');
          expect(field(tester).controller!.selection.baseOffset, 6);
          expect(service.sent, isEmpty);
          await enter(tester, shift: !sendOnEnter, numpad: numpad);
          expect(service.sent.single, (to: 'alice', text: 'first\nsecond'));
          expect(field(tester).controller!.text, isEmpty);
          expect(field(tester).focusNode!.hasFocus, isTrue);
          service.sent.clear();
        }
      }, variant: TargetPlatformVariant({platform}));
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('soft keyboard follows the preference on $platform', (
      tester,
    ) async {
      await showChat(tester, platform);
      await tester.enterText(input, 'first\nsecond');
      await tester.testTextInput.receiveAction(TextInputAction.newline);
      await tester.pump();
      expect(service.sent, isEmpty);
      expect(field(tester).controller!.text, 'first\nsecond');
      await service.messageInputSettings.setSendOnEnter(true);
      await tester.pump();
      expect(field(tester).textInputAction, TextInputAction.send);
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(service.sent.single.text, 'first\nsecond');
      expect(field(tester).controller!.text, isEmpty);
      expect(field(tester).focusNode!.hasFocus, isTrue);
    }, variant: TargetPlatformVariant({platform}));
  }

  testWidgets('group chat uses the preference; newline replaces selection', (
    tester,
  ) async {
    await service.messageInputSettings.setSendOnEnter(false);
    await showChat(tester, TargetPlatform.macOS, isGroup: true);
    await tester.enterText(input, 'first replace second');
    field(tester).controller!.selection = const TextSelection(
      baseOffset: 5,
      extentOffset: 14,
    );
    await enter(tester);
    expect(field(tester).controller!.text, 'first\nsecond');
    expect(
      field(tester).controller!.selection,
      const TextSelection.collapsed(offset: 6),
    );
    await enter(tester, shift: true);
    expect(service.sent.single, (to: 'group', text: 'first\nsecond'));
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));

  testWidgets('Enter confirms IME text without sending the draft', (
    tester,
  ) async {
    await showChat(tester, TargetPlatform.macOS);
    await tester.enterText(input, 'draft');
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'draft',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    await enter(tester);
    expect(service.sent, isEmpty);
    expect(field(tester).controller!.text, 'draft');
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));

  testWidgets('held Enter sends once and a failed send retains the draft', (
    tester,
  ) async {
    service.acceptSend = false;
    await showChat(tester, TargetPlatform.windows);
    await tester.enterText(input, 'draft');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(service.sent.single.text, 'draft');
    expect(field(tester).controller!.text, 'draft');
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  for (final platform in [TargetPlatform.android, TargetPlatform.macOS]) {
    testWidgets('settings switch saves immediately on $platform', (
      tester,
    ) async {
      final defaultSend = !MessageInputSettings.isMobile(platform);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: SettingsScreen(service: service),
        ),
      );
      await tester.scrollUntilVisible(
        find.byType(MessageInputSettingsTile),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final toggle = find.byType(SwitchListTile);
      expect(tester.widget<SwitchListTile>(toggle).value, defaultSend);
      database.failSave = true;
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('Failed to save input settings'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).value, defaultSend);
      database.failSave = false;
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, !defaultSend);
      final restored = MessageInputSettings(database);
      await restored.load();
      expect(restored.sendOnEnter(platform), !defaultSend);
      restored.dispose();
      await showChat(tester, platform);
      expect(
        field(tester).textInputAction,
        defaultSend ? TextInputAction.newline : TextInputAction.send,
      );
    }, variant: TargetPlatformVariant({platform}));
  }
}
