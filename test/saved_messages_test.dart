import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';

class _Messenger extends MessengerService {
  final updates = StreamController<AppEvent>.broadcast();
  final history = <String, List<ChatMessage>>{};
  final sent = <({String to, String text})>[];

  @override
  String get currentUsername => 'me';
  @override
  List<Peer> get peers => [];
  @override
  List<Peer> getPeers() => [];
  @override
  List<Peer> searchPeers(String query) => [];
  @override
  List<GroupChat> getGroups() => [];
  @override
  Stream<AppEvent> get events => updates.stream;
  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage(history[peerId] ?? []);
  @override
  bool sendMessage(
    String to,
    String text, {
    int ttl = 0,
    String? replyToMessageId,
  }) {
    sent.add((to: to, text: text));
    return true;
  }

  @override
  void dispose() {
    updates.close();
    super.dispose();
  }
}

void main() {
  late _Messenger service;
  setUp(() => service = _Messenger());
  tearDown(() => service.dispose());

  testWidgets('built-in chat opens without peers and saves to reserved ID', (
    tester,
  ) async {
    await tester.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
    await tester.pumpAndSettle();
    expect(find.text('Saved Messages'), findsOneWidget);
    expect(find.byIcon(Icons.bookmark), findsOneWidget);
    await tester.longPress(find.byKey(const ValueKey(savedMessagesChatId)));
    await tester.pumpAndSettle();
    expect(find.text('Add to folders'), findsOneWidget);
    expect(find.text('Delete chat'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey(savedMessagesChatId)));
    await tester.pumpAndSettle();
    final chat = tester.widget<ChatScreen>(find.byType(ChatScreen));
    expect(chat.peerId, savedMessagesChatId);
    await tester.enterText(find.byType(TextField), 'Remember this');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    expect(service.sent.single, (
      to: savedMessagesChatId,
      text: 'Remember this',
    ));
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );
  });

  testWidgets('Russian saved chat is searchable and updates its preview', (
    tester,
  ) async {
    service.appearanceSettings.language = 'ru';
    await tester.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'избр');
    await tester.pumpAndSettle();
    expect(find.text('Избранное'), findsOneWidget);
    final note = ChatMessage(
      from: 'me',
      chatId: savedMessagesChatId,
      text: 'Synced note',
      timestamp: DateTime(2026, 12, 8),
      msgId: 'replicated-note',
    );
    service.markMessageUnread(note);
    service.updates.add(MessageEvent(note));
    await tester.pumpAndSettle();
    expect(find.text('Synced note'), findsOneWidget);
    expect(service.hasUnreadMessages(savedMessagesChatId), isFalse);
    await tester.enterText(find.byType(TextField), 'someone else');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey(savedMessagesChatId)), findsNothing);
  });

  testWidgets('forwarding offers Saved Messages even without contacts', (
    tester,
  ) async {
    service.history['alice'] = [
      ChatMessage(
        from: 'alice',
        chatId: 'alice',
        text: 'Keep this',
        timestamp: DateTime(2026, 12, 8),
        msgId: 'source',
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ChatScreen(service: service, peerId: 'alice', peerName: 'Alice'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Keep this'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forward'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved Messages'));
    await tester.pumpAndSettle();
    expect(service.sent.single.to, savedMessagesChatId);
    expect(
      FormattedMessageText.parse(service.sent.single.text).body,
      'Keep this',
    );
    expect(
      FormattedMessageText.parse(service.sent.single.text).forwardedFrom,
      'alice',
    );
  });
}
