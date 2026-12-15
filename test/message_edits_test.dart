import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';

ChatMessage version(
  int revision, {
  String text = '',
  String revisionId = '',
  String from = 'me',
}) => ChatMessage(
  from: from,
  chatId: 'peer:key',
  msgId: 'm',
  text: text.isEmpty ? 'version $revision' : text,
  timestamp: DateTime(2026, 12, 8),
  revision: revision,
  revisionId: revisionId,
  editedAt: revision > 0 ? DateTime(2026, 12, 8, 1) : null,
);

class EditService extends MessengerService {
  final updates = StreamController<AppEvent>.broadcast();
  final ready = Completer<List<ChatMessage>>();
  final edits = <(String, int, String)>[];
  bool conflict = false;
  @override
  String get currentUsername => 'me';
  @override
  Stream<AppEvent> get events => updates.stream;
  @override
  String? get lastSendError => conflict ? 'Версия уже изменилась' : null;
  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage(await ready.future);
  @override
  ChatMessage? editMessage(ChatMessage original, String text) {
    edits.add((original.msgId, original.revision, text));
    return conflict
        ? null
        : version(original.revision + 1, text: text, revisionId: 'new');
  }

  @override
  void dispose() {
    updates.close();
    super.dispose();
  }
}

void main() {
  Future<void> open(WidgetTester tester, EditService service) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ChatScreen(
          service: service,
          peerId: 'peer:key',
          peerName: 'Peer',
        ),
      ),
    );
    await tester.pump();
  }

  test(
    'versions persist in JSON and order concurrent edits deterministically',
    () {
      final current = ChatMessage.fromJson(
        version(2, revisionId: 'b').toJson(),
      );
      expect(current.revision, 2);
      expect(current.editedAt, isNotNull);
      expect(version(1, revisionId: 'z').isNewerThan(current), isFalse);
      expect(version(2, revisionId: 'a').isNewerThan(current), isFalse);
      expect(version(2, revisionId: 'c').isNewerThan(current), isTrue);
      expect(version(3, revisionId: 'a').isNewerThan(current), isTrue);
    },
  );
  testWidgets('late history and out-of-order edits keep one latest bubble', (
    tester,
  ) async {
    final service = EditService();
    addTearDown(service.dispose);
    await open(tester, service);
    service.updates.add(
      MessageEvent(version(2, revisionId: 'b'), edited: true),
    );
    await tester.pump();
    service.updates.add(
      MessageEvent(
        ChatMessage(
          from: 'peer',
          chatId: 'peer:key',
          msgId: 'older-unloaded',
          text: 'outside loaded page',
          timestamp: DateTime(2020),
          revision: 1,
        ),
        edited: true,
      ),
    );
    await tester.pump();
    service.ready.complete([version(0)]);
    await tester.pumpAndSettle();
    expect(find.text('version 2'), findsOneWidget);
    expect(find.text('outside loaded page'), findsNothing);
    service.updates.add(MessageEvent(version(1), edited: true));
    service.updates.add(MessageEvent(version(0)));
    await tester.pumpAndSettle();
    expect(find.text('version 2'), findsOneWidget);
    expect(find.text('version 1'), findsNothing);
    expect(find.text('version 0'), findsNothing);
    service.updates.add(MessageEvent(version(3), edited: true));
    await tester.pumpAndSettle();
    expect(find.text('version 3'), findsOneWidget);
    expect(find.text('version 2'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'edit menu saves by ID, keeps composer draft and stale edit input',
    (tester) async {
      final service = EditService()..ready.complete([version(0)]);
      addTearDown(service.dispose);
      await open(tester, service);
      await tester.pumpAndSettle();
      final composer = find.widgetWithText(TextField, 'Type a message...');
      await tester.enterText(composer, 'composer draft');
      await tester.longPress(find.text('version 0'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      final input = find.widgetWithText(TextField, 'Message text');
      await tester.enterText(input, 'edited');
      service.conflict = true;
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Версия уже изменилась'), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, 'edited');
      service.conflict = false;
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('edited'), findsOneWidget);
      expect(service.edits.last, ('m', 0, 'edited'));
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'composer draft',
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final (source, label) in [
    ('> ↩ Alice\n> Original quote\n\nAnswer', 'Original quote'),
    ('> ↪ Forwarded from Alice\n\nAnswer', 'Forwarded from Alice'),
  ]) {
    testWidgets('editing keeps the original prefix for $label', (tester) async {
      final service = EditService()..ready.complete([version(0, text: source)]);
      addTearDown(service.dispose);
      await open(tester, service);
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Answer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      final input = find.widgetWithText(TextField, 'Message text');
      expect(tester.widget<TextField>(input).controller!.text, 'Answer');
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(label),
        ),
        findsOneWidget,
      );
      await tester.enterText(input, 'Changed');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(service.edits.single.$3, source.replaceFirst('Answer', 'Changed'));
    });
  }

  for (final ru in [false, true]) {
    testWidgets('keyboard menu and action labels match locale ru=$ru', (
      t,
    ) async {
      final service = EditService()..ready.complete([version(0)]);
      service.appearanceSettings.language = ru ? 'ru' : 'en';
      addTearDown(service.dispose);
      await open(t, service);
      await t.pumpAndSettle();
      expect(
        find.byTooltip(ru ? 'Отправить сообщение' : 'Send message'),
        findsOneWidget,
      );
      Focus.of(t.element(find.text('version 0'))).requestFocus();
      await t.pumpAndSettle();
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.f10);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pumpAndSettle();
      expect(find.text(ru ? 'Редактировать' : 'Edit'), findsOneWidget);
      expect(find.text(ru ? 'Ответить' : 'Reply'), findsOneWidget);
      final forward = find.text(ru ? 'Переслать' : 'Forward');
      expect(forward, findsOneWidget);
      final menuNode = Focus.of(t.element(forward));
      bool selected() =>
          menuNode.hasFocus ||
          menuNode.ancestors.any(
            (node) => node.hasPrimaryFocus && node is! FocusScopeNode,
          );
      for (var i = 0; i < 8 && !selected(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
      }
      expect(selected(), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.text(ru ? 'Переслать в' : 'Forward to'), findsOneWidget);
    });
  }

  testWidgets('incoming messages have no edit action', (tester) async {
    final service = EditService()..ready.complete([version(0, from: 'peer')]);
    addTearDown(service.dispose);
    await open(tester, service);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('version 0'));
    await tester.pumpAndSettle();
    expect(find.text('Edit'), findsNothing);
  });
}
