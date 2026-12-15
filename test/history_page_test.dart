import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';

import 'support/offline_rns.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final failure = throwsA(isA<HistoryReadException>());

  test(
    'an empty page is different from an error, broken row or stuck cursor',
    () {
      expect(HistoryPage.decode('{"messages":[]}').messages, isEmpty);
      expect(
        HistoryPage.decode('{"messages":[],"next_cursor":""}').nextCursor,
        isNull,
      );
      for (final value in [
        '',
        'null',
        '[]',
        '{}',
        '{"error":"private DB path","messages":[]}',
        '{"messages":[{}]}',
        '{"messages":[{"msg_id":"1","timestamp":"bad"}]}',
        '{"messages":[],"next_cursor":"more"}',
        '{"messages":[{"msg_id":"1","timestamp":"2026-01-02"}],"next_cursor":"same"}',
      ]) {
        expect(() => HistoryPage.decode(value, before: 'same'), failure);
      }
      expect(
        () => HistoryPage.decodeList('{"error":"private DB path"}'),
        failure,
      );
      expect(HistoryPage.decodeList('[]'), isEmpty);
    },
  );

  test('the page retains a stable time and id order and its opaque cursor', () {
    final page = HistoryPage.decode(
      jsonEncode({
        'messages': [
          for (final id in ['c', 'b', 'a'])
            {
              'msg_id': id,
              'timestamp': '2026-01-01T00:00:00Z',
              if (id == 'b') 'hidden': true,
            },
        ],
        'next_cursor': 'opaque:token',
      }),
    );
    expect(page.messages.map((m) => m.msgId), ['a', 'c']);
    expect(page.nextCursor, 'opaque:token');
    final sorted = page.messages.reversed.toList()
      ..sort(ChatMessage.compareHistory);
    expect(sorted.map((m) => m.msgId), ['a', 'c']);
  });

  test('an unavailable core never returns an invented empty chat', () async {
    final service = MessengerService();
    addTearDown(service.dispose);
    await expectLater(service.getHistoryPage('a'), failure);
    await expectLater(service.getChatPreviews(['a']), failure);
    await expectLater(service.getMessagesPaginated('a'), failure);
    await expectLater(service.getMessages('a'), failure);
    expect(service.messagePreviews, isEmpty);
  });

  test(
    'native keyset history excludes new arrivals from older pages',
    () async {
      final dir = await Directory.systemTemp.createTemp('history-');
      final service = MessengerService(
        frontendDatabase: FrontendDatabase(path: '${dir.path}/frontend.sqlite'),
      );
      addTearDown(() async {
        service.dispose();
        await service.flushFrontendCache();
        await dir.delete(recursive: true);
      });
      final fixture = await OfflineRns.create(dir);
      expect(
        await fixture.start(service, '${dir.path}/core.db', username: 'alice'),
        isTrue,
      );
      const chat = savedMessagesChatId;
      expect((await service.getHistoryPage(chat)).messages, isEmpty);
      for (var i = 0; i < 5; i++) {
        expect(service.sendMessage(chat, 'message $i'), isTrue);
      }
      final original = await service.getMessages(chat);
      final first = await service.getHistoryPage(chat, limit: 2);
      expect(first.messages, hasLength(2));
      expect(first.nextCursor, isNotNull);
      expect(service.sendMessage(chat, 'new arrival'), isTrue);
      await expectLater(
        service.getHistoryPage(chat, before: 'broken'),
        failure,
      );
      final second = await service.getHistoryPage(
        chat,
        limit: 2,
        before: first.nextCursor,
      );
      final last = await service.getHistoryPage(
        chat,
        limit: 2,
        before: second.nextCursor,
      );
      expect(second.messages, hasLength(2));
      expect(last.messages, hasLength(1));
      expect(last.nextCursor, isNull);
      expect(
        [
          ...last.messages,
          ...second.messages,
          ...first.messages,
        ].map((m) => m.msgId),
        original.map((m) => m.msgId),
      );
      expect((await service.getHistoryPage(chat)).messages, hasLength(6));
      final group = await service.createGroup('active group');
      expect(service.sendMessage(group!.uid, 'group message'), isTrue);
      final previews = await service.getChatPreviews([
        chat,
        group.uid,
        ...List.generate(1000, (i) => 'empty-$i'),
      ]);
      expect(previews.keys, unorderedEquals([chat, group.uid]));
      expect(previews[chat]!.text, 'new arrival');
      expect(previews[group.uid]!.text, 'group message');
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
  );
}
