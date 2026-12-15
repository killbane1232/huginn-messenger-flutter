import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';

class _Messenger extends MessengerService {
  @override
  String get currentUsername => 'me';
  final updates = StreamController<AppEvent>.broadcast();
  List<ChatMessage> messages = [];
  Completer<List<ChatMessage>>? initial;
  Completer<List<ChatMessage>>? older;
  final cursors = <String?>[];
  final confirmed = <String>[];
  @override
  Future<void> acknowledgeReadMessages(
    String chatId,
    Iterable<ChatMessage> messages,
  ) async {
    confirmed.addAll(messages.map((m) => m.msgId));
  }

  @override
  Stream<AppEvent> get events => updates.stream;

  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async {
    cursors.add(before);
    if (before != null) {
      return HistoryPage(await older?.future ?? <ChatMessage>[]);
    }
    final page = await initial?.future ?? List.of(messages);
    return HistoryPage(
      page,
      nextCursor: page.length == limit ? 'opaque-token' : null,
    );
  }

  @override
  void dispose() {
    updates.close();
    super.dispose();
  }
}

ChatMessage _message(int index) => ChatMessage(
  msgId: 'message-$index',
  chatId: 'alice',
  from: 'alice',
  // Uneven row heights expose jumps based on an estimated maxScrollExtent.
  text: 'Message $index${'\nExtra line' * (index % 7)}',
  timestamp: DateTime(2026, 11, 25, 12, index),
);

void main() {
  late _Messenger service;
  setUp(() => service = _Messenger());
  tearDown(() => service.dispose());

  Widget chat() => ChatScreen(
    key: const PageStorageKey('alice'),
    service: service,
    peerId: 'alice',
    peerName: 'Alice',
  );

  Future<void> showChat(
    WidgetTester tester, {
    TargetPlatform platform = TargetPlatform.android,
    Widget? home,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: home ?? chat(),
      ),
    );
    // A pending history request intentionally keeps the loading spinner active.
    if (service.initial == null) await tester.pumpAndSettle();
  }

  Finder message(int index) => find.text(_message(index).text);

  Finder getInput() => find.widgetWithText(TextField, 'Type a message...');

  ScrollPosition position(WidgetTester tester) =>
      tester.widget<ListView>(find.byType(ListView)).controller!.position;

  void expectLatestVisible(WidgetTester tester, int index) {
    expect(message(index).hitTestable(), findsOneWidget);
    final viewport = tester.getRect(find.byType(ListView));
    expect(tester.getBottomRight(message(index)).dy, lessThan(viewport.bottom));
  }

  testWidgets(
    'initial read failure preserves unread and preview until retry succeeds',
    (tester) async {
      final message = _message(3);
      service.markMessageUnread(message);
      service.rememberMessagePreview('alice', message);
      service.initial = Completer<List<ChatMessage>>();
      await showChat(tester);
      expect(service.activeChat.chatId, isNull);
      service.initial!.completeError(StateError('private database details'));
      await tester.pumpAndSettle();
      expect(find.text('Could not load messages'), findsOneWidget);
      expect(find.textContaining('private database'), findsNothing);
      expect(service.activeChat.chatId, isNull);
      expect(service.hasUnreadMessages('alice'), isTrue);
      expect(service.messagePreviews['alice'], same(message));
      expect(service.confirmed, isEmpty);
      service.initial = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(service.cursors, [null, null]);
      expect(find.text('Retry'), findsNothing);
      expect(service.activeChat.chatId, 'alice');
      expect(service.hasUnreadMessages('alice'), isFalse);
    },
  );

  testWidgets(
    'retry reuses the same cursor after a live insertion and failed older read',
    (tester) async {
      service.messages = List.generate(64, (index) => _message(index + 64));
      service.older = Completer<List<ChatMessage>>();
      await showChat(tester);
      for (
        var attempt = 0;
        attempt < 6 && service.cursors.length == 1;
        attempt++
      ) {
        position(tester).jumpTo(position(tester).maxScrollExtent);
        await tester.pump();
      }
      expect(service.cursors, [null, 'opaque-token']);
      service.older!.completeError(const HistoryReadException());
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
      service.updates.add(MessageEvent(_message(128)));
      await tester.pumpAndSettle();
      expect(message(128).hitTestable(), findsNothing);
      expect(find.byKey(const ValueKey('jump-to-new')), findsOneWidget);
      service.older = Completer<List<ChatMessage>>()
        ..complete([_message(63), _message(64)]);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(service.cursors, [null, 'opaque-token', 'opaque-token']);
      expect(find.text('Retry'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('jump-to-new')));
      await tester.pumpAndSettle();
      expectLatestVisible(tester, 128);
      expect(
        tester.widget<ListView>(find.byType(ListView)).semanticChildCount,
        66,
      );
    },
  );

  testWidgets('first history frame shows the latest variable-height message', (
    tester,
  ) async {
    service.initial = Completer<List<ChatMessage>>();
    await showChat(tester);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    service.initial!.complete(List.generate(64, _message));
    await tester.pump();
    await tester.pump();
    expectLatestVisible(tester, 63);
    await tester.pumpAndSettle();
    expectLatestVisible(tester, 63);
    expect(service.confirmed, List.generate(64, (i) => 'message-$i'));
    expect(service.cursors, [null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reopening a conversation always returns to the latest message', (
    tester,
  ) async {
    service.messages = List.generate(64, _message);
    await showChat(
      tester,
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(
                context,
              ).push(MaterialPageRoute<void>(builder: (_) => chat())),
              child: const Text('Open chat'),
            ),
          ),
        ),
      ),
    );
    for (var visit = 0; visit < 2; visit++) {
      await tester.tap(find.text('Open chat'));
      await tester.pumpAndSettle();
      expectLatestVisible(tester, 63);
      await tester.drag(find.byType(ListView), const Offset(0, 600));
      await tester.pumpAndSettle();
      expect(message(63).hitTestable(), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    expect(service.cursors, [null, null]);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final count in [3, 64]) {
      testWidgets('$platform keeps $count messages at the composer on resize', (
        tester,
      ) async {
        service.messages = List.generate(count, _message);
        await showChat(tester, platform: platform);
        final latest = message(count - 1);
        expectLatestVisible(tester, count - 1);
        final gap =
            tester.getTopLeft(getInput()).dy - tester.getBottomRight(latest).dy;
        await tester.tap(getInput());

        void expectAnchored() {
          expectLatestVisible(tester, count - 1);
          expect(
            tester.getTopLeft(getInput()).dy - tester.getBottomRight(latest).dy,
            closeTo(gap, 0.01),
          );
          expect(tester.takeException(), isNull);
        }

        // Check each keyboard animation step, not just the settled position.
        for (final inset in [100.0, 200.0, 300.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: inset);
          await tester.pump();
          expectAnchored();
        }
        await tester.enterText(getInput(), 'One\nTwo\nThree');
        await tester.pumpAndSettle();
        expectAnchored();
        for (final inset in [200.0, 100.0, 0.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: inset);
          await tester.pump();
          expectAnchored();
        }
        expect(service.cursors, [null]);
      });
    }
  }

  testWidgets(
    'opening the keyboard while reading history does not jump to end',
    (tester) async {
      service.messages = List.generate(64, _message);
      await showChat(tester);
      await tester.drag(find.byType(ListView), const Offset(0, 600));
      await tester.pumpAndSettle();
      expect(message(63).hitTestable(), findsNothing);
      final oldOffset = position(tester).pixels;
      await tester.tap(getInput());
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(position(tester).pixels, closeTo(oldOffset, 0.01));
      expect(message(63).hitTestable(), findsNothing);
      expect(service.cursors, [null]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('new messages reach the end with the keyboard open', (
    tester,
  ) async {
    service.messages = List.generate(64, _message);
    await showChat(tester);
    await tester.tap(getInput());
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    service.updates.add(MessageEvent(_message(64)));
    await tester.pumpAndSettle();
    expectLatestVisible(tester, 64);

    await tester.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(message(64).hitTestable(), findsNothing);
    final anchor = List.generate(
      64,
      message,
    ).firstWhere((f) => f.hitTestable().evaluate().isNotEmpty);
    final top = tester.getTopLeft(anchor);
    service.markMessageUnread(_message(65));
    service.updates.add(MessageEvent(_message(65)));
    service.updates.add(MessageEvent(_message(65)));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(anchor), top);
    expect(service.activeChat.chatId, isNull);
    expect(service.hasUnreadMessages('alice'), isTrue);
    expect(service.confirmed, isNot(contains('message-65')));
    await tester.tap(find.text('New messages (1)'));
    await tester.pumpAndSettle();
    expectLatestVisible(tester, 65);
    expect(service.activeChat.chatId, 'alice');
    expect(service.hasUnreadMessages('alice'), isFalse);
    expect(service.confirmed.where((id) => id == 'message-65'), hasLength(1));
    expect(service.cursors, [null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'empty and multiline reply fit a small screen above the keyboard',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 568);
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(1.5)),
            child: child!,
          ),
          home: ChatScreen(
            service: service,
            peerId: 'alice',
            peerName: 'Team',
            isGroup: true,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      service.chatDraft('alice').reply = _message(10);
      await t.enterText(getInput(), 'one\ntwo\nthree\nfour\nfive');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byIcon(Icons.send).hitTestable(), findsOneWidget);
    },
  );

  testWidgets('loading older messages preserves the visible history position', (
    tester,
  ) async {
    service.messages = List.generate(64, (index) => _message(index + 64));
    service.older = Completer<List<ChatMessage>>();
    await showChat(tester);
    await tester.dragUntilVisible(
      message(64),
      find.byType(ListView),
      const Offset(0, 400),
      maxIteration: 100,
    );
    await tester.pump();
    expect(service.cursors, [null, 'opaque-token']);
    final anchor = message(65);
    expect(anchor.hitTestable(), findsOneWidget);
    final before = tester.getTopLeft(anchor);
    service.older!.complete(List.generate(64, _message));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(anchor).dy, closeTo(before.dy, 0.01));
    expect(message(127).hitTestable(), findsNothing);
    expect(service.cursors, [null, 'opaque-token']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a multiline reply and failed history stay reachable with keyboard',
    (t) async {
      service.initial = Completer<List<ChatMessage>>();
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 568);
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(1.5)),
            child: child!,
          ),
          home: chat(),
        ),
      );
      service.initial!.completeError(StateError('offline'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      service.chatDraft('alice').reply = _message(30);
      await t.enterText(getInput(), 'one\ntwo\nthree\nfour\nfive');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byIcon(Icons.send).hitTestable(), findsOneWidget);
      expect(find.text('Retry').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'sending while reading history reveals queued incoming messages and the reply',
    (t) async {
      service.messages = List.generate(64, _message);
      await showChat(t);
      await t.drag(find.byType(ListView), const Offset(0, 600));
      await t.pumpAndSettle();
      service.updates.add(MessageEvent(_message(64)));
      await t.pumpAndSettle();
      expect(find.text('New messages (1)'), findsOneWidget);
      service.updates.add(
        MessageEvent(
          ChatMessage(
            msgId: 'own',
            from: 'me',
            chatId: 'alice',
            text: 'My new reply',
            timestamp: DateTime(2026, 12),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('My new reply').hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('jump-to-new')), findsNothing);
      expect(service.confirmed, contains('message-64'));
      expect(service.activeChat.chatId, 'alice');
    },
  );
}
