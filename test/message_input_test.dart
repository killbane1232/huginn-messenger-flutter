import 'dart:async';

import 'package:flutter/gestures.dart';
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
  final updates = StreamController<AppEvent>.broadcast();
  final sentFiles = <String>[];
  final replyIds = <String?>[];
  bool acceptSend = true;

  @override
  String get currentUsername => 'me';

  @override
  Stream<AppEvent> get events => updates.stream;

  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage([]);

  @override
  bool sendMessage(
    String to,
    String text, {
    int ttl = 0,
    String? replyToMessageId,
  }) {
    sent.add((to: to, text: text));
    replyIds.add(replyToMessageId);
    if (acceptSend) {
      updates.add(
        MessageEvent(
          ChatMessage(
            from: 'me',
            chatId: to,
            msgId: 'message-${sent.length}',
            text: text,
            timestamp: DateTime(2026, 12, 4, 12, sent.length),
          ),
        ),
      );
    }
    return acceptSend;
  }

  @override
  Future<SendResult> sendAttachment(
    String to,
    String text,
    String filePath, {
    int ttl = 0,
    String? replyToMessageId,
  }) async {
    sentFiles.add(filePath);
    return sendMessage(to, text, ttl: ttl, replyToMessageId: replyToMessageId)
        ? const SendResult.queued()
        : const SendResult.rejected('Failure');
  }

  @override
  void dispose() {
    updates.close();
    super.dispose();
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
    await tester.pumpAndSettle();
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

        await tester.tap(input);
        await tester.pump();
        for (final numpad in [false, true]) {
          // Keep typing into the existing input connection: enterText would
          // refocus the field and hide focus loss after the previous send.
          tester.testTextInput.enterText('firstsecond');
          await tester.pump();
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
          expect(field(tester).focusNode!.hasPrimaryFocus, isTrue);
          expect(tester.testTextInput.isVisible, isTrue);
          service.sent.clear();
        }
      }, variant: TargetPlatformVariant({platform}));
    }

    testWidgets('send button keeps focus for the next message on $platform', (
      tester,
    ) async {
      await service.messageInputSettings.setSendOnEnter(true);
      await showChat(tester, platform);
      await tester.enterText(input, 'first');
      final sendButton = find.widgetWithIcon(FilledButton, Icons.send);
      final pointer = await tester.startGesture(
        tester.getCenter(sendButton),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(field(tester).focusNode!.hasPrimaryFocus, isTrue);
      await pointer.up();
      await tester.pumpAndSettle();
      expect(field(tester).focusNode!.hasPrimaryFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      tester.testTextInput.enterText('second');
      await enter(tester);
      expect(service.sent.map((message) => message.text), ['first', 'second']);
      expect(field(tester).controller!.text, isEmpty);
      expect(field(tester).focusNode!.hasPrimaryFocus, isTrue);
    }, variant: TargetPlatformVariant({platform}));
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
      for (final text in ['first\nsecond', 'next message']) {
        tester.testTextInput.enterText(text);
        await tester.testTextInput.receiveAction(TextInputAction.send);
        await tester.pumpAndSettle();
        expect(service.sent.last.text, text);
        expect(field(tester).controller!.text, isEmpty);
        expect(field(tester).focusNode!.hasPrimaryFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
      }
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
    expect(field(tester).focusNode!.hasPrimaryFocus, isTrue);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('Enter after an attachment keeps the input connection', (
    tester,
  ) async {
    const channel = MethodChannel('miguelruivo.flutter.plugins.filepicker');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => [
        {'name': 'report.txt', 'path': '/tmp/report.txt', 'size': 10},
      ],
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await showChat(tester, TargetPlatform.macOS);
    await tester.tap(find.byTooltip('Attach file'));
    await tester.pumpAndSettle();
    expect(find.byType(InputChip), findsOneWidget);
    await tester.enterText(input, 'caption');
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    await enter(tester);
    expect(service.sentFiles, ['/tmp/report.txt']);
    expect(find.byType(InputChip), findsNothing);
    expect(field(tester).focusNode!.hasPrimaryFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(editable),
    );
    tester.testTextInput.enterText('next message');
    await enter(tester);
    expect(service.sent.map((message) => message.text), [
      'caption',
      'next message',
    ]);
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));

  testWidgets('keyboard activation of Send returns focus to the composer', (
    tester,
  ) async {
    await showChat(tester, TargetPlatform.windows);
    await tester.enterText(input, 'first');
    Focus.of(tester.element(find.byIcon(Icons.send))).requestFocus();
    await tester.pump();
    expect(field(tester).focusNode!.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(service.sent.single.text, 'first');
    expect(field(tester).focusNode!.hasPrimaryFocus, isTrue);
    tester.testTextInput.enterText('second');
    await enter(tester);
    expect(service.sent.map((message) => message.text), ['first', 'second']);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  for (final withFile in [false, true]) {
    testWidgets('Reply sends the message ID (attachment=$withFile)', (
      tester,
    ) async {
      const channel = MethodChannel('miguelruivo.flutter.plugins.filepicker');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => [
          {'name': 'reply.txt', 'path': '/tmp/reply.txt', 'size': 1},
        ],
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await showChat(tester, TargetPlatform.macOS);
      service.updates.add(
        MessageEvent(
          ChatMessage(
            from: 'alice',
            chatId: 'alice',
            msgId: 'original',
            text: 'Question',
            timestamp: DateTime(2026, 12, 8),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Question'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();
      if (withFile) {
        await tester.tap(find.byTooltip('Attach file'));
        await tester.pumpAndSettle();
      }
      await tester.enterText(input, 'Answer');
      service.acceptSend = false;
      await enter(tester);
      expect(service.replyIds, ['original']);
      expect(field(tester).controller!.text, 'Answer');
      service.acceptSend = true;
      await enter(tester);
      expect(service.replyIds, ['original', 'original']);
      expect(FormattedMessageText.parse(service.sent.last.text).body, 'Answer');
      await tester.enterText(input, 'Next');
      await enter(tester);
      expect(service.replyIds.last, isNull);
    }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));
  }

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
      await tester.tap(find.byKey(const ValueKey('settings-general')));
      await tester.pumpAndSettle();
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
