import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';

final keyboard = InlineKeyboardMarkup(
  inlineKeyboard: [
    [InlineKeyboardButton(text: 'Карта', callbackData: 'map:2:9')],
    [
      InlineKeyboardButton(text: 'Вперёд', callbackData: 'move:north'),
      InlineKeyboardButton(text: 'Назад', callbackData: 'move:south'),
    ],
  ],
);

ChatMessage menu({String from = 'bot', String authorKey = ''}) => ChatMessage(
  authorKey: authorKey,
  from: from,
  chatId: 'bot:key',
  msgId: 'menu-id',
  text: 'Пещера',
  timestamp: DateTime(2026, 12, 8),
  replyMarkup: keyboard,
);

class ButtonService extends MessengerService {
  final updates = StreamController<AppEvent>.broadcast();
  final presses = <(String, int, int)>[];
  ChatMessage original = menu();
  bool succeeds = true;

  @override
  String get currentUsername => 'me';
  @override
  String get currentPeerKey => 'me:mine';
  @override
  Stream<AppEvent> get events => updates.stream;
  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage([original]);
  @override
  bool sendCallback(
    String messageId,
    int row,
    int column, {
    int? expectedRevision,
    String expectedRevisionId = '',
  }) {
    presses.add((messageId, row, column));
    return succeeds;
  }

  @override
  bool sendMessage(
    String to,
    String text, {
    int ttl = 0,
    String? replyToMessageId,
  }) => throw StateError('Button sent a visible text message');
  @override
  void dispose() {
    updates.close();
    super.dispose();
  }
}

void main() {
  test('keyboard and hidden reply survive JSON cache round trip', () {
    final restored = ChatMessage.fromJson(menu().toJson());
    expect(
      restored.replyMarkup!.inlineKeyboard[1][1].callbackData,
      'move:south',
    );
    final callback = ChatMessage.fromJson({
      'from': 'me',
      'text': '',
      'hidden': true,
      'reply_parameters': {'message_id': 'menu-id'},
      'callback_query': {
        'id': 'press-id',
        'data': 'move:south',
        'button_text': 'Назад',
      },
    });
    final cached = ChatMessage.fromJson(callback.toJson());
    expect(cached.isHidden, isTrue);
    expect(cached.replyToMessageId, 'menu-id');
    expect(cached.callbackQuery!['data'], 'move:south');
    expect(ChatMessage.fromJson({'text': 'legacy'}).isHidden, isFalse);
  });

  Future<void> showChat(WidgetTester tester, ButtonService service) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ChatScreen(service: service, peerId: 'bot:key', peerName: 'Bot'),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'attached rows send the selected callback and preserve the draft',
    (tester) async {
      final service = ButtonService();
      addTearDown(service.dispose);
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await showChat(tester, service);
      final input = find.widgetWithText(TextField, 'Type a message...');
      await tester.enterText(input, 'draft');
      expect(
        tester.getTopLeft(find.text('Вперёд')).dy,
        tester.getTopLeft(find.text('Назад')).dy,
      );
      expect(
        tester.getTopLeft(find.text('Карта')).dy,
        lessThan(tester.getTopLeft(find.text('Назад')).dy),
      );
      final button = tester.getCenter(find.text('Назад'));
      await tester.tapAt(button);
      await tester.pump(const Duration(milliseconds: 90));
      expect(find.bySemanticsLabel('Command queued'), findsOneWidget);
      await tester.tapAt(button);
      await tester.pump(const Duration(milliseconds: 510));
      await tester.pumpAndSettle();
      expect(service.presses, [('menu-id', 1, 1)]);
      expect(tester.widget<TextField>(input).controller!.text, 'draft');
      service.updates.add(
        MessageEvent(
          ChatMessage(
            from: 'me',
            chatId: 'bot:key',
            text: 'invisible callback',
            timestamp: DateTime.now(),
            hidden: true,
            callbackQuery: {'data': 'move:south'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('invisible callback'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Назад'));
      expect(service.presses.length, 2);
    },
  );

  testWidgets('buttons signed by a namesake are enabled', (tester) async {
    final service = ButtonService()
      ..original = menu(from: 'me', authorKey: 'me:other');
    addTearDown(service.dispose);
    await showChat(tester, service);
    await tester.tap(find.text('Карта'));
    expect(service.presses, [('menu-id', 0, 0)]);
  });

  testWidgets('own buttons are disabled', (tester) async {
    final service = ButtonService()..original = menu(from: 'me');
    addTearDown(service.dispose);
    await showChat(tester, service);
    await tester.tap(find.text('Карта'));
    expect(service.presses, isEmpty);
  });

  testWidgets('failed callback shows an error without adding a reply', (
    tester,
  ) async {
    final service = ButtonService()..succeeds = false;
    addTearDown(service.dispose);
    await showChat(tester, service);
    await tester.tap(find.text('Карта'));
    await tester.pump();
    expect(find.text('Could not send command. Try again.'), findsOneWidget);
    expect(find.text('Пещера'), findsOneWidget);
    service.succeeds = true;
    await tester.tap(find.text('Карта'));
    await tester.pump(const Duration(milliseconds: 510));
    expect(service.presses.length, 2);
  });
}
