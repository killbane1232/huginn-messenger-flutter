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
    editedAt: revision == 0 ? null : DateTime.utc(2026, 1, 2),
    delivery: delivery,
    deliveryUpdatedAt: update,
    sendError: delivery == MessageDelivery.expiredUnconfirmed
        ? 'delivery_unconfirmed'
        : '',
  );

  Finder statusIcon(String label) => find.byWidgetPredicate(
    (widget) => widget is Icon && widget.semanticLabel == label,
    description: 'delivery icon with label $label',
  );

  void expectStatus(WidgetTester tester, String label, IconData icon) {
    expect(find.text(label), findsNothing);
    expect(find.byTooltip(label), findsOneWidget);
    final finder = statusIcon(label);
    final widget = tester.widget<Icon>(finder);
    expect(widget.icon, icon);
    expect(widget.size, lessThanOrEqualTo(14));
    expect(widget.color!.a, inExclusiveRange(0.0, 1.0));
    final time = tester.getRect(find.textContaining(RegExp(r'^\d\d:\d\d$')));
    final status = tester.getRect(finder);
    expect(status.left - time.right, inInclusiveRange(2.0, 6.0));
    expect(status.center.dy, closeTo(time.center.dy, 0.5));
  }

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
        final queued = russian ? 'В очереди' : 'Queued';
        final unconfirmed = russian
            ? 'Срок отправки истёк без подтверждения. Возможно, сообщение уже получено.'
            : 'The queue expired without confirmation. The recipient may already have this message.';
        expectStatus(tester, queued, Icons.schedule_rounded);
        service.updates.add(MessageEvent(registered, edited: true));
        await tester.pumpAndSettle();
        expectStatus(
          tester,
          russian
              ? 'Зарегистрировано в каталоге'
              : 'Registered in the directory',
          Icons.done_rounded,
        );
        service.messages[0] = expired;
        service.updates.add(MessageEvent(expired, edited: true));
        await tester.pumpAndSettle();
        expectStatus(tester, unconfirmed, Icons.help_outline_rounded);
        expect(
          statusIcon(russian ? 'Не отправлено' : 'Not sent'),
          findsNothing,
        );
        expect(find.text(russian ? 'Переотправить' : 'Retry'), findsNothing);
        await tester.tapAt(tester.getCenter(statusIcon(unconfirmed)));
        await tester.pumpAndSettle();
        expect(find.text(unconfirmed), findsOneWidget);
        await tester.tap(find.text(russian ? 'Переотправить' : 'Retry'));
        await tester.pumpAndSettle();
        expect(service.retried, ['sent']);
        expect(statusIcon(unconfirmed), findsNothing);
        expectStatus(tester, queued, Icons.schedule_rounded);
        for (final stale in [registered, expired]) {
          service.updates.add(MessageEvent(stale, edited: true));
        }
        await tester.pumpAndSettle();
        expect(statusIcon(unconfirmed), findsNothing);
        expectStatus(tester, queued, Icons.schedule_rounded);
        service.updates.add(MessageEvent(stored, edited: true));
        await tester.pumpAndSettle();
        expectStatus(
          tester,
          russian ? 'Копия размещена' : 'Copy stored',
          Icons.cloud_done_outlined,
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
    expectStatus(tester, 'Копия размещена', Icons.cloud_done_outlined);
    expect(statusIcon('В очереди'), findsNothing);
    expect(find.text('Outgoing'), findsOneWidget);
  });

  testWidgets('received messages never display local delivery progress', (
    tester,
  ) async {
    service.messages.add(progress(MessageDelivery.placed, 40, from: 'alice'));
    await showChat(tester, TargetPlatform.android);
    expect(find.text('Outgoing'), findsOneWidget);
    expect(find.text('Копия размещена'), findsNothing);
    expect(statusIcon('Копия размещена'), findsNothing);
    expect(find.byTooltip('Копия размещена'), findsNothing);
  });

  testWidgets('a compact edited timestamp explains both icons on tap', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    service.messages.add(progress(MessageDelivery.placed, 40, revision: 1));
    await showChat(tester, TargetPlatform.android);
    final time = find.textContaining(RegExp(r'^\d\d:\d\d$'));
    final edited = statusIcon('Изменено');
    final placed = statusIcon('Копия размещена');
    expect(tester.takeException(), isNull);
    expect(find.textContaining('изменено · '), findsNothing);
    expect(tester.getRect(edited).right, lessThan(tester.getRect(time).left));
    expect(
      tester.getRect(placed).left,
      greaterThan(tester.getRect(time).right),
    );
    for (final icon in [edited, placed]) {
      expect(
        tester.getCenter(icon).dy,
        closeTo(tester.getCenter(time).dy, 0.5),
      );
    }
    const hint = 'Изменено · Копия размещена';
    expect(find.text(hint, findRichText: true), findsNothing);
    await tester.tap(time);
    await tester.pumpAndSettle();
    expect(find.text(hint, findRichText: true), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text(hint, findRichText: true), findsNothing);
    await tester.longPress(time);
    await tester.pumpAndSettle();
    expect(find.text('Ответить'), findsOneWidget);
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
        expectStatus(tester, 'Не отправлено', Icons.error_outline_rounded);
        await tester.tapAt(tester.getCenter(find.text('Unsent message')));
        await tester.pumpAndSettle();
        expect(find.text('Удалить'), findsOneWidget);
        expect(find.text('Не отправлено'), findsOneWidget);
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
      await tester.tapAt(tester.getCenter(statusIcon('Не отправлено')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Переотправить'));
      await tester.pumpAndSettle();
      expect(service.retried, ['failed-id']);
      expect(find.text('Unsent message'), findsOneWidget);
      expect(statusIcon('Не отправлено'), findsNothing);
      service.updates.add(MessageEvent(failed));
      await tester.pumpAndSettle();
      expect(find.text('Unsent message'), findsOneWidget);
      expect(statusIcon('Не отправлено'), findsNothing);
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
      expectStatus(tester, 'Не отправлено', Icons.error_outline_rounded);
      // Dismiss the retry notice and access the last bubble immediately.
      final notice = find.byType(SnackBar);
      expect(notice, findsOneWidget);
      if (action == 'Переотправить') {
        await tester.tap(
          find.descendant(of: notice, matching: find.byIcon(Icons.close)),
        );
      } else {
        await tester.pump(tester.widget<SnackBar>(notice).duration);
      }
      await tester.pumpAndSettle();
      expect(notice, findsNothing);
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
    expectStatus(tester, 'Не отправлено', Icons.error_outline_rounded);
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
