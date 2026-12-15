import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';

class _Messenger extends MessengerService {
  final updates = StreamController<AppEvent>.broadcast();
  final messages = <ChatMessage>[];
  final deleted = <String>[];
  final retried = <String>[];
  bool retrySucceeds = true;
  bool deleteSucceeds = true;

  @override
  String get currentUsername => 'me';

  @override
  Stream<AppEvent> get events => updates.stream;

  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage(List.of(messages));

  @override
  bool sendMessage(
    String to,
    String text, {
    int ttl = 0,
    String? replyToMessageId,
  }) {
    final message = _failedMessage(text: text);
    messages.add(message);
    updates.add(MessageEvent(message));
    return true;
  }

  @override
  bool deleteFailedMessage(String chatId, String msgId) {
    deleted.add(msgId);
    if (!deleteSucceeds) return false;
    messages.removeWhere((message) => message.msgId == msgId);
    updates.add(MessageDeletedEvent(chatId, msgId));
    return true;
  }

  @override
  ChatMessage? retryMessage(String msgId) {
    retried.add(msgId);
    if (!retrySucceeds) return null;
    final index = messages.indexWhere((message) => message.msgId == msgId);
    final previous = messages[index];
    final sent = ChatMessage(
      from: previous.from,
      chatId: previous.chatId,
      text: previous.text,
      timestamp: previous.timestamp,
      msgId: previous.msgId,
      delivery: previous.deliveryUnconfirmed ? MessageDelivery.queued : null,
      deliveryUpdatedAt: previous.deliveryUnconfirmed
          ? previous.deliveryUpdatedAt + 1
          : 0,
      files: previous.files,
    );
    messages[index] = sent;
    updates.add(MessageEvent(sent));
    return sent;
  }

  @override
  void dispose() {
    updates.close();
    super.dispose();
  }
}

ChatMessage _failedMessage({
  String text = 'Unsent message',
  bool file = false,
}) => ChatMessage(
  from: 'me',
  chatId: 'alice',
  msgId: 'failed-id',
  text: text,
  timestamp: DateTime(2026, 11, 27, 12),
  sendError: 'recipient not found',
  files: file
      ? [
          FileMeta(
            fileId: 'file',
            filename: 'report.pdf',
            filePath: '/report.pdf',
          ),
        ]
      : [],
);

void main() {
  late _Messenger service;
  setUp(() {
    service = _Messenger();
    service.appearanceSettings.language = 'ru';
  });
  tearDown(() => service.dispose());

  Future<void> showChat(WidgetTester tester, TargetPlatform platform) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: ChatScreen(service: service, peerId: 'alice', peerName: 'Alice'),
      ),
    );
    await tester.pumpAndSettle();
  }

  ChatMessage progress(
    MessageDelivery delivery,
    int update, {
    int revision = 0,
    String id = 'sent',
    String from = 'me',
  }) => ChatMessage(
    chatId: 'alice',
    from: from,
    msgId: id,
    text: 'Outgoing',
    timestamp: DateTime.utc(2026),
    revision: revision,
    delivery: delivery,
    deliveryUpdatedAt: update,
    sendError: delivery == MessageDelivery.expiredUnconfirmed
        ? 'delivery_unconfirmed'
        : '',
  );

  test('delivery clock orders retries within one message revision only', () {
    final expired = progress(MessageDelivery.expiredUnconfirmed, 30);
    final queued = progress(MessageDelivery.queued, 31);
    final edited = progress(MessageDelivery.queued, 1, revision: 1);
    expect(expired.shouldReplace(queued), isFalse);
    expect(queued.shouldReplace(expired), isTrue);
    expect(edited.shouldReplace(queued), isTrue);
    expect(expired.shouldReplace(edited), isFalse);
    expect(ChatMessage.fromJson(expired.toJson()).toJson(), expired.toJson());
    expect(
      ChatMessage.fromJson({'delivery_status': 'future-state'}).delivery,
      isNull,
    );
    expect(
      ChatMessage.fromJson({
        'send_error': 'delivery_unconfirmed',
      }).deliveryUnconfirmed,
      isTrue,
    );
    service.rememberMessagePreview('alice', queued);
    service.rememberMessagePreview('alice', expired);
    expect(service.messagePreviews['alice']!.delivery, MessageDelivery.queued);
  });

  for (final russian in [false, true]) {
    testWidgets(
      'outgoing delivery updates and manual retry share one bubble, ru=$russian',
      (tester) async {
        service.appearanceSettings.language = russian ? 'ru' : 'en';
        final sent = progress(MessageDelivery.queued, 10);
        final registered = progress(MessageDelivery.registered, 20);
        final expired = progress(MessageDelivery.expiredUnconfirmed, 30);
        final stored = progress(MessageDelivery.placed, 40);
        service.messages.add(sent);
        await showChat(tester, TargetPlatform.android);
        final queued = find.text(russian ? 'В очереди' : 'Queued');
        final unconfirmed = find.textContaining(
          russian
              ? 'Возможно, сообщение уже получено'
              : 'recipient may already have this message',
        );
        expect(queued, findsOneWidget);
        service.updates.add(MessageEvent(registered, edited: true));
        await tester.pumpAndSettle();
        expect(
          find.text(
            russian
                ? 'Зарегистрировано в каталоге'
                : 'Registered in the directory',
          ),
          findsOneWidget,
        );
        service.messages[0] = expired;
        service.updates.add(MessageEvent(expired, edited: true));
        await tester.pumpAndSettle();
        expect(unconfirmed, findsOneWidget);
        expect(find.text('Не отправлено'), findsNothing);
        expect(find.text('Not sent'), findsNothing);
        await tester.tap(find.text(russian ? 'Переотправить' : 'Retry'));
        await tester.pumpAndSettle();
        expect(service.retried, ['sent']);
        expect(unconfirmed, findsNothing);
        expect(queued, findsOneWidget);
        for (final stale in [registered, expired]) {
          service.updates.add(MessageEvent(stale, edited: true));
        }
        await tester.pumpAndSettle();
        expect(unconfirmed, findsNothing);
        expect(queued, findsOneWidget);
        service.updates.add(MessageEvent(stored, edited: true));
        await tester.pumpAndSettle();
        expect(
          find.text(russian ? 'Копия размещена' : 'Copy stored'),
          findsOneWidget,
        );
        expect(find.text('Outgoing'), findsOneWidget);
      },
    );
  }

  testWidgets('an early placement update wins over its delayed enqueue event', (
    tester,
  ) async {
    await showChat(tester, TargetPlatform.android);
    service.updates.add(
      MessageEvent(progress(MessageDelivery.placed, 2), edited: true),
    );
    service.updates.add(MessageEvent(progress(MessageDelivery.queued, 1)));
    await tester.pumpAndSettle();
    expect(find.text('Копия размещена'), findsOneWidget);
    expect(find.text('В очереди'), findsNothing);
    expect(find.text('Outgoing'), findsOneWidget);
  });

  testWidgets('received messages never display local delivery progress', (
    tester,
  ) async {
    service.messages.add(progress(MessageDelivery.placed, 40, from: 'alice'));
    await showChat(tester, TargetPlatform.android);
    expect(find.text('Outgoing'), findsOneWidget);
    expect(find.text('Копия размещена'), findsNothing);
  });

  test('stored failure preserves status and attachments in JSON', () {
    final original = _failedMessage(file: true);
    final restored = ChatMessage.fromJson(original.toJson());
    expect(restored.sendFailed, isTrue);
    expect(restored.sendError, 'recipient not found');
    expect(restored.files.single.filePath, '/report.pdf');
    expect(ChatMessage.fromJson({'text': 'old message'}).sendFailed, isFalse);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.macOS]) {
    testWidgets(
      'tap opens failure actions and delete removes it on $platform',
      (tester) async {
        final failed = _failedMessage();
        service.messages.add(failed);
        await showChat(tester, platform);
        expect(find.text('Не отправлено'), findsOneWidget);
        await tester.tapAt(tester.getCenter(find.text('Unsent message')));
        await tester.pumpAndSettle();
        expect(find.text('Удалить'), findsOneWidget);
        expect(find.text('Переотправить'), findsOneWidget);
        expect(find.text('Ответить'), findsNothing);
        await tester.tap(find.text('Удалить'));
        await tester.pumpAndSettle();
        expect(service.deleted, ['failed-id']);
        expect(find.text('Unsent message'), findsNothing);
        service.updates.add(MessageEvent(failed));
        await tester.pumpAndSettle();
        expect(find.text('Unsent message'), findsNothing);
        expect(find.text('Сообщений пока нет'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'successful retry updates the same bubble and ignores stale failure',
    (tester) async {
      final failed = _failedMessage();
      service.messages.add(failed);
      await showChat(tester, TargetPlatform.macOS);
      await tester.tapAt(tester.getCenter(find.text('Не отправлено')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Переотправить'));
      await tester.pumpAndSettle();
      expect(service.retried, ['failed-id']);
      expect(find.text('Unsent message'), findsOneWidget);
      expect(find.text('Не отправлено'), findsNothing);
      service.updates.add(MessageEvent(failed));
      await tester.pumpAndSettle();
      expect(find.text('Unsent message'), findsOneWidget);
      expect(find.text('Не отправлено'), findsNothing);
    },
  );

  testWidgets('failed retry and failed deletion retain the message', (
    tester,
  ) async {
    service.messages.add(_failedMessage());
    service.retrySucceeds = false;
    service.deleteSucceeds = false;
    await showChat(tester, TargetPlatform.android);
    for (final action in ['Переотправить', 'Удалить']) {
      await tester.tapAt(tester.getCenter(find.text('Unsent message')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(find.text('Unsent message'), findsOneWidget);
      expect(find.text('Не отправлено'), findsOneWidget);
    }
  });

  testWidgets('stored send clears composer and appears as a failed message', (
    tester,
  ) async {
    await showChat(tester, TargetPlatform.android);
    final input = find.widgetWithText(TextField, 'Введите сообщение…');
    await tester.enterText(input, 'Keep my text');
    await tester.tap(find.widgetWithIcon(FilledButton, Icons.send));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(find.text('Keep my text'), findsOneWidget);
    expect(find.text('Не отправлено'), findsOneWidget);
    expect(find.text('recipient not found'), findsNothing);
  });

  testWidgets('tapping a failed attachment opens the failure menu', (
    tester,
  ) async {
    service.messages.add(_failedMessage(text: '', file: true));
    await showChat(tester, TargetPlatform.macOS);
    await tester.tapAt(tester.getCenter(find.text('report.pdf')));
    await tester.pumpAndSettle();
    expect(find.text('Удалить'), findsOneWidget);
    expect(find.text('Переотправить'), findsOneWidget);
  });
}
