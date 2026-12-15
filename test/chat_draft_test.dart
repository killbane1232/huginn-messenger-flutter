import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/services/chat_draft.dart';

class _Messenger extends MessengerService {
  String key = 'alice:first';
  @override
  String get currentPeerKey => key;
  @override
  String get currentUsername => 'alice';

  final sent = <({String target, String path, String? reply})>[];
  final unavailable = <String>{};
  final results = <String, SendResult>{};
  Completer<bool>? checking;
  Completer<SendResult>? preparing;
  bool accepted = false;

  @override
  Future<bool> canReadDraftFile(DraftFile file) async {
    if (checking != null) return checking!.future;
    return !unavailable.contains(file.path);
  }

  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage([
    ChatMessage(
      from: 'bob',
      authorKey: 'bob:other',
      chatId: peerId,
      msgId: 'quoted-$peerId',
      text: 'Question',
      timestamp: DateTime(2026),
    ),
  ]);

  @override
  bool sendMessage(
    String to,
    String text, {
    int ttl = 0,
    String? replyToMessageId,
  }) => accepted;

  @override
  Future<SendResult> sendAttachment(
    String to,
    String text,
    String filePath, {
    int ttl = 0,
    String? replyToMessageId,
  }) async {
    sent.add((target: to, path: filePath, reply: replyToMessageId));
    if (preparing != null) return preparing!.future;
    return results[filePath] ?? const SendResult.queued();
  }
}

void main() {
  late _Messenger service;
  setUp(() => service = _Messenger());
  tearDown(() => service.dispose());

  const picker = MethodChannel('miguelruivo.flutter.plugins.filepicker');
  const mac = TargetPlatformVariant({TargetPlatform.macOS});
  final input = find.widgetWithText(TextField, 'Type a message...');
  final send = find.byIcon(Icons.send);
  String body(WidgetTester t) => t.widget<TextField>(input).controller!.text;

  Future<void> show(WidgetTester t, [String id = 'team']) async {
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: ChatScreen(
          service: service,
          peerId: id,
          peerName: 'Group',
          isGroup: true,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
  }

  Future<void> select(WidgetTester t, List<String> names) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      picker,
      (_) async => [
        for (final name in names)
          {'name': name, 'path': '/tmp/$name', 'size': 7},
      ],
    );
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
    await t.tap(find.byTooltip('Attach file'));
    await t.pumpAndSettle();
  }

  Future<void> reply(WidgetTester t) async {
    await t.longPress(find.text('Question'));
    await t.pumpAndSettle();
    await t.tap(find.text('Reply'));
    await t.pumpAndSettle();
  }

  testWidgets(
    'a reply and files return to the same full account and chat only',
    (t) async {
      await show(t);
      await reply(t);
      await t.enterText(input, 'draft\nline two');
      await select(t, ['a.txt', 'b.txt']);
      await close(t);
      await show(t, 'other');
      expect(body(t), '');
      expect(find.byType(InputChip), findsNothing);
      expect(find.byTooltip('Cancel reply'), findsNothing);
      await t.enterText(input, 'other');
      await show(t);
      expect(body(t), 'draft\nline two');
      expect(find.byType(InputChip), findsNWidgets(2));
      expect(find.byTooltip('Cancel reply'), findsOneWidget);
      service.key = 'alice:second';
      service.drafts.accountChanged();
      await t.pumpAndSettle();
      expect(body(t), '');
      expect(find.byType(InputChip), findsNothing);
      expect(find.byTooltip('Cancel reply'), findsNothing);
      await t.enterText(input, 'second account');
      service.key = 'alice:first';
      service.drafts.accountChanged();
      await t.pumpAndSettle();
      expect(body(t), 'draft\nline two');
      await t.tap(send);
      await t.pumpAndSettle();
      expect(service.sent.map((entry) => entry.path), [
        '/tmp/a.txt',
        '/tmp/b.txt',
      ]);
      expect(
        service.sent.map((entry) => entry.reply),
        everyElement('quoted-team'),
      );
      await close(t);
      await show(t);
      expect(body(t), '');
      expect(find.byType(InputChip), findsNothing);
      expect(find.byTooltip('Cancel reply'), findsNothing);
      await show(t, 'other');
      expect(body(t), 'other');
    },
    variant: mac,
  );

  testWidgets(
    'missing files can be rechecked or removed without sending a caption alone',
    (t) async {
      await show(t);
      await t.enterText(input, 'caption');
      await select(t, ['expired.pdf', 'moved.png']);
      await close(t);
      service.unavailable.addAll(['/tmp/expired.pdf', '/tmp/moved.png']);
      await show(t);
      expect(find.text('expired.pdf · Unavailable'), findsOneWidget);
      expect(find.text('moved.png · Unavailable'), findsOneWidget);
      await t.tap(send);
      expect(service.sent, isEmpty);
      service.unavailable.remove('/tmp/expired.pdf');
      await t.tap(find.text('expired.pdf · Unavailable'));
      await t.pumpAndSettle();
      expect(find.text('expired.pdf'), findsOneWidget);
      await t.tap(
        find.descendant(
          of: find.widgetWithText(InputChip, 'moved.png · Unavailable'),
          matching: find.byIcon(Icons.close),
        ),
      );
      await t.pumpAndSettle();
      expect(body(t), 'caption');
      expect(find.byType(InputChip), findsOneWidget);
      await t.tap(send);
      await t.pumpAndSettle();
      expect(service.sent.single.path, '/tmp/expired.pdf');
    },
    variant: mac,
  );

  testWidgets('returning to a mounted route also rechecks the selected file', (
    t,
  ) async {
    await show(t);
    await select(t, ['a.pdf']);
    final navigator = Navigator.of(t.element(input));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('Another route')),
        ),
      ),
    );
    await t.pumpAndSettle();
    service.unavailable.add('/tmp/a.pdf');
    navigator.pop();
    await t.pumpAndSettle();
    expect(find.text('a.pdf · Unavailable'), findsOneWidget);
  }, variant: mac);

  testWidgets(
    'partial retry excludes both queued and already saved failed messages',
    (t) async {
      service.results['/tmp/b'] = SendResult.fromResponse(
        '{"status":"failed","message_id":"persisted","send_error":"offline"}',
      );
      service.results['/tmp/c'] = const SendResult.rejected('disk full');
      await show(t);
      await reply(t);
      await t.enterText(input, 'retry caption');
      await select(t, ['a', 'b', 'c']);
      await t.tap(send);
      await t.pumpAndSettle();
      await close(t);
      await show(t);
      expect(body(t), 'retry caption');
      expect(find.byType(InputChip), findsOneWidget);
      expect(find.text('c'), findsOneWidget);
      service.results.clear();
      await t.tap(send);
      await t.pumpAndSettle();
      expect(service.sent.map((entry) => entry.path), [
        '/tmp/a',
        '/tmp/b',
        '/tmp/c',
        '/tmp/c',
      ]);
      expect(service.sent.last.reply, 'quoted-team');
      expect(body(t), '');
    },
    variant: mac,
  );

  testWidgets(
    'return during a send settles the old selection and preserves new typing',
    (t) async {
      service.preparing = Completer<SendResult>();
      await show(t);
      await t.enterText(input, 'first caption');
      await select(t, ['a', 'b']);
      await t.tap(send);
      await t.pump();
      await close(t);
      await show(t);
      await t.tap(send);
      await t.enterText(input, 'new draft');
      expect(service.sent, hasLength(1));
      service.preparing!.complete(const SendResult.queued());
      await t.pumpAndSettle();
      expect(body(t), 'new draft');
      expect(find.byType(InputChip), findsOneWidget);
      expect(find.text('b'), findsOneWidget);
      service.preparing = null;
      await t.tap(send);
      await t.pumpAndSettle();
      expect(service.sent.map((entry) => entry.path), ['/tmp/a', '/tmp/b']);
    },
    variant: mac,
  );

  testWidgets(
    'discard waits for confirmation and stale availability checks cannot resurrect a draft',
    (t) async {
      await show(t);
      await reply(t);
      await t.enterText(input, 'caption');
      await select(t, ['a']);
      await close(t);
      service.checking = Completer<bool>();
      await show(t);
      final discard = find.byTooltip('Discard draft');
      await t.tap(discard);
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(body(t), 'caption');
      await t.tap(discard);
      await t.pumpAndSettle();
      await t.tap(find.text('Discard'));
      await t.pumpAndSettle();
      await close(t);
      service.checking!.complete(false);
      await show(t);
      expect(body(t), '');
      expect(find.byType(InputChip), findsNothing);
      expect(find.byTooltip('Cancel reply'), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: mac,
  );

  testWidgets(
    'text rejected before storage returns, accepted text is cleared',
    (t) async {
      await show(t);
      await t.enterText(input, 'text only');
      await t.tap(send);
      await t.pumpAndSettle();
      await close(t);
      await show(t);
      expect(body(t), 'text only');
      service.accepted = true;
      await t.tap(send);
      await t.pumpAndSettle();
      await close(t);
      await show(t);
      expect(body(t), '');
    },
  );

  test('real local path becomes unavailable when removed', () async {
    final root = await Directory.systemTemp.createTemp('huginn-draft-');
    addTearDown(() => root.delete(recursive: true));
    final file = await File(
      '${root.path}/temporary.txt',
    ).writeAsString('sample');
    final entry = DraftFile(path: file.path, name: 'temporary.txt');
    expect(await entry.canRead(), isTrue);
    await file.delete();
    expect(await entry.canRead(), isFalse);
  });
}
