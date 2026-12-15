import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/chat_message.dart';
import 'package:huginn_messenger/src/models/group_chat.dart';
import 'package:huginn_messenger/src/models/peer.dart';
import 'package:huginn_messenger/src/services/frontend_cache.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:sqlite3/sqlite3.dart';

class RecordingDatabase extends FrontendDatabase {
  RecordingDatabase({required super.path});
  final writes = <List<String>>[];
  @override
  Future<void> writeCache(String scope, Map<String, String> values) {
    writes.add(values.keys.toList());
    return super.writeCache(scope, values);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late String path;
  late FrontendDatabase db;
  late FrontendCache cache;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('huginn-frontend-cache-');
    path = '${directory.path}/frontend.sqlite';
    db = FrontendDatabase(path: path);
    cache = FrontendCache(db);
    await cache.open('first-profile');
  });
  test('legacy invitation previews lose their raw payload on reopen', () async {
    await db.writeCache('old', {
      'preview:peer': jsonEncode({
        'text': '__group_invite__:sensitive',
        'msg_id': 'invite',
        'chat_id': 'peer',
      }),
      'previews': jsonEncode({
        'other': {
          'text': '__group_invite__:sensitive',
          'msg_id': 'old',
          'chat_id': 'other',
        },
      }),
    });
    await cache.open('old');
    await cache.flush();
    expect(cache.previews['peer']!.groupInvitation!.status, 'legacy');
    expect(cache.previews['other']!.text, isEmpty);
    expect(
      (await db.readCache('old')).values.join(),
      isNot(contains('sensitive')),
    );
  });
  tearDown(() async {
    cache.dispose();
    await cache.flush();
    await directory.delete(recursive: true);
  });

  test(
    'UI snapshots survive restart with keys, text, paths and local state',
    () async {
      cache.peers = [
        Peer(
          login: 'alice',
          customName: 'Алиса',
          signatureKey: 'public-signature',
          encryptionKey: 'public-encryption',
          online: true,
        ),
      ];
      cache.groups = [GroupChat(uid: 'group', name: 'Друзья')];
      final message = ChatMessage(
        from: 'alice',
        chatId: 'alice:public-signature',
        text: '  рисунок\n  ☆  ',
        timestamp: DateTime.utc(2026, 11, 29),
        msgId: 'last',
        files: [
          FileMeta(
            fileId: 'file',
            filename: 'picture.png',
            filePath: '/downloads/picture.png',
          ),
        ],
      );
      cache.previews[message.chatId] = message;
      cache.filePaths['file'] = '/downloads/picture.png';
      cache.hiddenChats.add('hidden');
      cache.unreadChats.addAll([message.chatId, 'group']);
      cache.deletedMessages.add('deleted');
      cache.notifiedMessages.add('notified');
      cache.save();
      await cache.flush();
      final restored = FrontendCache(FrontendDatabase(path: path));
      await restored.open('first-profile');
      expect(restored.peers.single.key, 'alice:public-signature');
      expect(restored.peers.single.displayName, 'Алиса');
      expect(restored.peers.single.encryptionKey, 'public-encryption');
      expect(restored.peers.single.online, isFalse);
      expect(restored.groups.single.name, 'Друзья');
      expect(restored.previews[message.chatId]!.toJson(), message.toJson());
      expect(restored.filePaths, cache.filePaths);
      expect(restored.hiddenChats, {'hidden'});
      expect(restored.unreadChats, {message.chatId, 'group'});
      expect(restored.deletedMessages, {'deleted'});
      expect(restored.notifiedMessages, ['notified']);
      restored.dispose();
    },
  );

  test(
    'account and database scopes cannot leak UI state to another profile',
    () async {
      final first = FrontendCache.scopeFor(
        '/tmp/one/huginn.db',
        'user',
        'alice',
      );
      final second = FrontendCache.scopeFor(
        '/tmp/two/huginn.db',
        'user',
        'alice',
      );
      final third = FrontendCache.scopeFor('/tmp/one/huginn.db', 'user', 'bob');
      expect({first, second, third}, hasLength(3));
      await cache.open(first);
      cache.hiddenChats.add('private-chat');
      cache.unreadChats.add('unread-first');
      cache.save();
      // Changing scope while a write is pending must still write to the old one.
      cache.reset(second);
      expect(cache.unreadChats, isEmpty);
      cache.hiddenChats.add('other-chat');
      cache.unreadChats.add('unread-second');
      cache.save();
      await cache.flush();
      await cache.open(first);
      expect(cache.hiddenChats, {'private-chat'});
      expect(cache.unreadChats, {'unread-first'});
      await cache.open(second);
      expect(cache.hiddenChats, {'other-chat'});
      expect(cache.unreadChats, {'unread-second'});
      await cache.open(third);
      expect(cache.hiddenChats, isEmpty);
      expect(cache.previews, isEmpty);
      expect(cache.unreadChats, isEmpty);
    },
  );

  test('endpoint migration preserves legacy data and newer edits', () async {
    final old = FrontendCache.scopeFor('huginn.db', 'uuid', 'alice');
    final current = FrontendCache.scopeFor('huginn.db', 'rns', 'alice');
    await db.writeCache(old, {'chat_folders': '[]', 'unread_chats': '["bob"]'});
    await db.migrateCache(old, current);
    expect(await db.readCache(current), await db.readCache(old));
    await db.writeCache(current, {'unread_chats': '[]'});
    await db.migrateCache(old, current);
    await cache.open(current);
    expect(cache.unreadChats, isEmpty);
    await cache.open(old);
    expect(cache.unreadChats, {'bob'});
  });

  test('one endpoint cannot seed two accounts with the same login', () async {
    String scope(String key) =>
        FrontendCache.scopeFor('huginn.db', key, 'alice');
    final endpoint = scope('rns-endpoint');
    final a = scope('alice:key-1');
    final b = scope('alice:key-2');
    await db.writeCache(endpoint, {
      'chat_folders': 'private',
      'file_paths': '{"doc":"old"}',
    });
    await db.migrateCache(endpoint, a);
    await db.migrateCache(endpoint, b);
    expect(await db.readCache(b), isEmpty);
    await cache.open(b);
    expect(cache.filePaths, isEmpty);
    cache.filePaths['doc'] = 'new';
    cache.save();
    await cache.flush();
    await db.migrateCache(endpoint, a);
    await cache.open(a);
    expect(cache.filePaths, {'doc': 'old'});
    expect((await db.readCache(a))['chat_folders'], 'private');
    await cache.open(b);
    expect(cache.filePaths, {'doc': 'new'});
  });

  test(
    'older snapshots default to read and clearing unread survives restart',
    () async {
      await db.writeCache('older-profile', {'hidden_chats': '[]'});
      await cache.open('older-profile');
      expect(cache.unreadChats, isEmpty);
      cache.unreadChats.addAll(['alice', 'group']);
      cache.save();
      await cache.flush();
      await cache.open('older-profile');
      expect(cache.unreadChats, {'alice', 'group'});
      cache.unreadChats.remove('alice');
      cache.save();
      await cache.flush();
      await cache.open('older-profile');
      expect(cache.unreadChats, {'group'});
    },
  );

  ChatMessage message(String id) => ChatMessage(
    msgId: id,
    from: 'sender',
    chatId: id,
    text: 'row $id',
    timestamp: DateTime.utc(2026),
  );

  test(
    'legacy preview maps split atomically and removed messages stay removed after restart',
    () async {
      await db.writeCache('old', {
        'previews': jsonEncode({'a': message('a'), 'b': message('b')}),
      });
      await cache.open('old');
      expect(cache.previews.keys, unorderedEquals(['a', 'b']));
      await cache.flush();
      final rows = await db.readCache('old');
      expect(rows['previews'], '{}');
      expect(rows['preview:a'], isNotNull);
      cache.previews.remove('a');
      cache.savePreview('a');
      await cache.flush();
      expect((await db.readCache('old')).containsKey('preview:a'), isFalse);
      await cache.open('old');
      expect(cache.previews.keys, ['b']);
    },
  );

  for (final count in [100, 1000]) {
    test(
      '$count previews use one batch, editing a single preview writes one row',
      () async {
        final recorder = RecordingDatabase(path: path);
        final records = FrontendCache(recorder);
        await records.open('many');
        for (var i = 0; i < count; i++) {
          final id = 'chat$i';
          records.previews[id] = message(id);
          records.savePreview(id);
        }
        await records.flush();
        expect(recorder.writes.single, hasLength(count));
        recorder.writes.clear();
        records.savePreview('chat0');
        await records.flush();
        expect(recorder.writes, isEmpty);
        records.previews['chat0'] = message('edited');
        records.savePreview('chat0');
        await records.flush();
        expect(recorder.writes, [
          ['preview:chat0'],
        ]);
        await records.open('many');
        expect(records.previews, hasLength(count));
        expect(records.previews['chat0']!.text, 'row edited');
        records.dispose();
      },
    );
  }

  test(
    'rapid updates persist the latest complete snapshot and deletion',
    () async {
      for (var i = 0; i < 40; i++) {
        cache.filePaths['file'] = '/downloads/$i';
        cache.hiddenChats.add('chat-$i');
        cache.save();
      }
      cache.hiddenChats.remove('chat-0');
      cache.save();
      await cache.flush();
      final restored = FrontendCache(db);
      await restored.open('first-profile');
      expect(restored.filePaths['file'], '/downloads/39');
      expect(restored.hiddenChats, hasLength(39));
      expect(restored.hiddenChats, isNot(contains('chat-0')));
      restored.dispose();
    },
  );

  test(
    'failed cache transaction preserves previous snapshot and retries all changes',
    () async {
      cache.hiddenChats.add('original');
      cache.save();
      await cache.flush();
      final sqlite = sqlite3.open(path);
      sqlite.execute(
        "CREATE TRIGGER fail_cache BEFORE INSERT ON frontend_cache BEGIN SELECT RAISE(ABORT, 'write failure'); END",
      );
      cache.hiddenChats.add('new');
      cache.filePaths['file'] = '/downloads/new';
      cache.save();
      await expectLater(cache.flush(), throwsA(isA<SqliteException>()));
      expect(cache.lastError, isA<SqliteException>());
      final previous = FrontendCache(db);
      await previous.open('first-profile');
      expect(previous.hiddenChats, {'original'});
      expect(previous.filePaths, isEmpty);
      sqlite.execute('DROP TRIGGER fail_cache');
      sqlite.close();
      cache.unreadChats.add('after-failure');
      cache.saveUnread();
      await cache.flush();
      expect(cache.lastError, isNull);
      await previous.open('first-profile');
      expect(previous.hiddenChats, {'original', 'new'});
      expect(previous.filePaths['file'], '/downloads/new');
      expect(previous.unreadChats, {'after-failure'});
      expect(await db.load(), hasLength(11));
      previous.dispose();
    },
  );
}
