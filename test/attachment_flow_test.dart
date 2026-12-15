import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/models/file_storage.dart';

class _Messenger extends MessengerService {
  @override
  String get currentUsername => 'alice';
  @override
  String get currentUserId => 'my-id';
  @override
  String get currentPeerKey => 'alice:mine';
  @override
  final peers = [
    Peer(login: 'alice', signatureKey: 'other', customName: 'Coworker'),
    Peer(login: 'sam', signatureKey: 'one', customName: 'Sam'),
    Peer(login: 'sam', signatureKey: 'two', customName: 'Sam'),
  ];
  @override
  List<Peer> getPeers() => peers;
  @override
  List<GroupChat> getGroups() => [];

  final sent = <({String to, String path})>[];
  final retried = <String>[];
  final resumed = <String>[];
  final cancelled = <String>[];
  final unavailable = <String>{};
  final results = <String, SendResult>{};
  Completer<SendResult>? pending;
  DownloadStatus status = DownloadStatus.cancelled;

  ChatMessage sample(String chat) => ChatMessage(
    from: 'alice',
    chatId: chat,
    authorKey: 'alice:other',
    text: 'Send files',
    timestamp: DateTime(2026),
    msgId: 'source',
    files: [
      for (final id in ['a', 'b']) FileMeta(fileId: id, filename: '$id.txt'),
    ],
  );

  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage([sample(peerId)]);

  @override
  Future<String?> localFilePath(FileMeta file, {StoredFile? stored}) async =>
      unavailable.contains(file.fileId) ? null : '/tmp/${file.filename}';

  @override
  Future<StoredFile> storedFile(String id) async => StoredFile.fromJson({
    'file_id': id,
    'filename': '$id.txt',
    'status': status.name,
    'chunk_count': 1,
    'chunk_bytes': 42,
    'received_chunks': 1,
    'total_chunks': 3,
    'can_retry': !status.active && status != DownloadStatus.original,
  });

  @override
  Future<void> retryFileDownload(String fileId) async {
    resumed.add(fileId);
    status = DownloadStatus.downloading;
  }

  @override
  Future<void> cancelFileDownload(String fileId) async {
    cancelled.add(fileId);
    status = DownloadStatus.cancelled;
  }

  @override
  Future<SendResult> sendAttachment(
    String to,
    String text,
    String filePath, {
    int ttl = 0,
    String? replyToMessageId,
  }) async {
    sent.add((to: to, path: filePath));
    if (pending != null) return pending!.future;
    return results[filePath] ?? const SendResult.queued();
  }

  @override
  Future<SendResult> retryAttachment(String messageId) async {
    retried.add(messageId);
    return const SendResult.queued();
  }
}

void main() {
  late _Messenger service;
  setUp(() => service = _Messenger());
  tearDown(() => service.dispose());
  Future<void> showChat(WidgetTester tester, {bool group = true}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ChatScreen(
          service: service,
          peerId: group ? 'team' : 'alice:other',
          peerName: group ? 'Team' : 'Coworker',
          isGroup: group,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> forward(WidgetTester tester) async {
    await tester.longPress(find.text('Send files'));
    await tester.pumpAndSettle();
    expect(find.text('Редактировать'), findsNothing);
    await tester.tap(find.text('Forward'));
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, String id) async {
    final row = find.byKey(ValueKey('forward-$id'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  test('send responses preserve failed message IDs across core versions', () {
    final failed = SendResult.fromResponse(
      '{"status":"failed","message_id":"42","send_error":"offline","message":{}}',
    );
    expect(failed.status, SendStatus.savedForRetry);
    expect(failed.messageId, '42');
    expect(failed.error, 'offline');
    expect(SendResult.fromResponse('{"status":"ok"}').queued, isTrue);
    expect(SendResult.fromResponse('{"error":"rejected"}').saved, isFalse);
    expect(SendResult.fromResponse('bad response').saved, isFalse);
  });

  test(
    'signed incoming attachments mark both group and private chats unread',
    () {
      for (final chat in ['team', 'alice:other']) {
        final message = service.sample(chat);
        service.markMessageUnread(message);
        expect(service.hasUnreadMessages(chat), isTrue);
        expect(service.isOwnMessage(message), isFalse);
        expect(
          service.isOwnMessage(
            ChatMessage.fromJson({
              ...message.toJson(),
              'author_key': 'alice:mine',
            }),
          ),
          isTrue,
        );
        expect(service.isOwnIdentity('alice', chatId: chat), isFalse);
      }
      service.peers.clear();
      expect(service.isOwnIdentity('alice', chatId: 'team'), isTrue);
      expect(service.isOwnIdentity('alice', chatId: 'alice:other'), isFalse);
    },
  );

  testWidgets(
    'a failed second forward reports a partial result and retries only that file',
    (tester) async {
      service.results['/tmp/b.txt'] = const SendResult.rejected('No space');
      await showChat(tester);
      await forward(tester);
      await select(tester, savedMessagesChatId);
      expect(find.textContaining('1/2 queued'), findsOneWidget);
      expect(find.text('No space'), findsOneWidget);
      expect(find.textContaining('Message forwarded'), findsNothing);
      service.results.clear();
      await tester.tap(find.text('Retry unsent'));
      await tester.pumpAndSettle();
      expect(service.sent.map((entry) => entry.path), [
        '/tmp/a.txt',
        '/tmp/b.txt',
        '/tmp/b.txt',
      ]);
      expect(find.textContaining('Message forwarded'), findsOneWidget);
    },
  );

  testWidgets(
    'saved failures retry in place, unavailable files are checked again',
    (tester) async {
      final result = SendResult.fromResponse(
        '{"status":"ok","message_id":"failed","message":{"send_error":"Unknown recipient"}}',
      );
      expect(result.status, SendStatus.savedForRetry);
      expect(result.messageId, 'failed');
      service.results['/tmp/a.txt'] = result;
      service.unavailable.add('b');
      await showChat(tester, group: false);
      await forward(tester);
      await select(tester, 'alice:other');
      expect(find.textContaining('0/2 queued'), findsOneWidget);
      expect(find.text('Saved in chat, not queued'), findsOneWidget);
      expect(find.text('File unavailable'), findsOneWidget);
      service.unavailable.clear();
      await tester.tap(find.text('Retry unsent'));
      await tester.pumpAndSettle();
      expect(service.sent.map((e) => e.path), ['/tmp/a.txt', '/tmp/b.txt']);
      expect(service.retried, ['failed']);
    },
  );

  testWidgets(
    'search disambiguates namesakes and still asks to confirm the full key',
    (tester) async {
      await showChat(tester);
      for (final confirm in [false, true]) {
        await forward(tester);
        expect(find.text('sam · one'), findsOneWidget);
        expect(find.text('sam · two'), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, 'TWO');
        await tester.pumpAndSettle();
        expect(find.text('sam · one'), findsNothing);
        await select(tester, 'sam:two');
        expect(find.text('Confirm recipient'), findsOneWidget);
        expect(find.text('Sam\nsam:two'), findsOneWidget);
        expect(service.sent, isEmpty);
        await tester.tap(find.text(confirm ? 'Forward' : 'Cancel'));
        await tester.pumpAndSettle();
      }
      expect(service.sent.map((entry) => entry.to), ['sam:two', 'sam:two']);
    },
  );

  testWidgets(
    'download details distinguish cancellation, progress, failure and deletion',
    (tester) async {
      service.unavailable.add('a');
      await showChat(tester);
      await tester.tap(find.byTooltip('File details').first);
      await tester.pumpAndSettle();
      expect(find.text('Download cancelled'), findsOneWidget);
      await tester.tap(find.text('Download again'));
      await tester.pumpAndSettle();
      expect(service.resumed, ['a']);
      expect(find.text('1 / 3 parts'), findsOneWidget);
      service.status = DownloadStatus.verifying;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.text('Verifying file…'), findsOneWidget);
      await tester.tap(find.text('Cancel download'));
      await tester.pumpAndSettle();
      expect(service.cancelled, ['a']);
      for (final entry in {
        DownloadStatus.deleted: 'Downloaded copy deleted',
        DownloadStatus.failed: 'Download failed',
        DownloadStatus.expired: 'Download expired',
        DownloadStatus.original: 'File unavailable',
      }.entries) {
        service.status = entry.key;
        await tester.tap(find.byTooltip('Refresh'));
        await tester.pumpAndSettle();
        expect(find.text(entry.value), findsOneWidget);
        expect(
          find.text('Download again'),
          entry.key == DownloadStatus.original ? findsNothing : findsOneWidget,
        );
      }
    },
  );

  const picker = MethodChannel('miguelruivo.flutter.plugins.filepicker');
  const files = [
    {'name': 'first.txt', 'path': '/tmp/first', 'size': 10},
    {'name': 'second.txt', 'path': '/tmp/second', 'size': 11},
  ];
  void pick(
    WidgetTester tester,
    Future<Object?> Function(MethodCall) callback,
  ) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(picker, callback);
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
  }

  testWidgets(
    'preparation keeps typing responsive and only removes accepted files on stop',
    (tester) async {
      pick(tester, (_) async => files);
      service.pending = Completer<SendResult>();
      await showChat(tester);
      await tester.tap(find.byTooltip('Attach file'));
      await tester.pumpAndSettle();
      expect(find.byType(InputChip), findsNWidgets(2));
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(find.textContaining('Preparing 1/2 · first.txt'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.send));
      await tester.enterText(find.byType(TextField), 'keep typing');
      await tester.tap(find.byTooltip('Stop after this file'));
      await tester.pump();
      expect(find.text('Stopping after this file…'), findsOneWidget);
      service.pending!.complete(const SendResult.queued());
      await tester.pumpAndSettle();
      expect(find.text('keep typing'), findsOneWidget);
      expect(find.byType(InputChip), findsOneWidget);
      expect(service.sent.single.path, '/tmp/first');
      service.pending = null;
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      expect(service.sent.last.path, '/tmp/second');
      expect(find.byType(InputChip), findsNothing);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  testWidgets(
    'picker skips missing paths explicitly and handles errors, cancellation and closed chat',
    (tester) async {
      await showChat(tester);
      final attach = find.byTooltip('Attach file');
      pick(tester, (_) async => null);
      await tester.tap(attach);
      await tester.pumpAndSettle();
      expect(find.byType(InputChip), findsNothing);
      pick(tester, (_) async => throw PlatformException(code: 'pick'));
      await tester.tap(attach);
      await tester.pumpAndSettle();
      expect(find.text('Could not select files. Try again.'), findsOneWidget);
      pick(
        tester,
        (_) async => [
          files.first,
          {'name': 'bad', 'size': 1, 'path': null},
        ],
      );
      await tester.tap(attach);
      await tester.pumpAndSettle();
      expect(find.textContaining('have no local path'), findsOneWidget);
      expect(find.byType(InputChip), findsOneWidget);
      final pending = Completer<Object?>();
      pick(tester, (_) => pending.future);
      await tester.tap(attach);
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      pending.complete(files);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );
}
