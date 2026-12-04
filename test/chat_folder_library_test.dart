import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/chat_folder.dart';
import 'package:huginn_messenger/src/services/chat_folder_library.dart';
import 'package:huginn_messenger/src/services/frontend_cache.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late FrontendDatabase database;
  late ChatFolderLibrary library;

  ChatFolderLibrary openLibrary() =>
      ChatFolderLibrary(store: DatabaseChatFolderStore(database));

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('huginn-chat-folders-');
    database = FrontendDatabase(path: '${directory.path}/frontend.sqlite');
    library = openLibrary();
    await library.open('alice');
  });
  tearDown(() async {
    library.dispose();
    await directory.delete(recursive: true);
  });

  test(
    'membership, rename, order and deletion survive restart and cache updates',
    () async {
      await library.saveFolder(name: ' Работа ', chatIds: ['bob', 'group']);
      final workId = library.folders.single.id;
      await library.saveFolder(name: 'Unread', type: ChatFolderType.unread);
      final unreadId = library.folders.last.id;
      await library.saveFolder(name: 'Friends', chatIds: ['bob']);
      final friendsId = library.folders.last.id;
      await library.setChatFolders('carol', {workId, friendsId});
      await library.saveFolder(
        id: workId,
        name: 'Проект',
        chatIds: library.folders.first.chatIds,
      );
      await library.reorder([friendsId, workId, unreadId]);
      // Core snapshots share the database without overwriting user preferences.
      final cache = FrontendCache(database);
      await cache.open('alice');
      cache.unreadChats.add('bob');
      cache.save();
      await cache.flush();
      cache.dispose();

      final restored = openLibrary();
      addTearDown(restored.dispose);
      await restored.open('alice');
      expect(restored.folders.map((folder) => folder.name), [
        'Friends',
        'Проект',
        'Unread',
      ]);
      expect(restored.folders[0].chatIds, {'bob', 'carol'});
      expect(restored.folders[1].chatIds, {'bob', 'carol', 'group'});
      expect(restored.folders.last.type, ChatFolderType.unread);
      await restored.delete(workId);
      await library.open('alice');
      expect(library.folders.map((folder) => folder.id), [friendsId, unreadId]);
      expect((await database.readCache('alice'))['unread_chats'], '["bob"]');
      expect(await database.load(), hasLength(11));
    },
  );

  test(
    'folders are isolated between profiles and restored on switching back',
    () async {
      await library.saveFolder(name: 'Private', chatIds: ['secret']);
      await library.open('bob');
      expect(library.folders, isEmpty);
      await library.saveFolder(name: 'Other');
      await library.open('alice');
      expect(library.folders.single.name, 'Private');
      expect(library.folders.single.chatIds, {'secret'});
    },
  );

  test(
    'failed transaction keeps visible and persisted folders, then retries',
    () async {
      await library.saveFolder(name: 'Original', chatIds: ['bob']);
      final id = library.folders.single.id;
      final sqlite = sqlite3.open('${directory.path}/frontend.sqlite');
      sqlite.execute(
        "CREATE TRIGGER fail_folders BEFORE INSERT ON frontend_cache WHEN NEW.key = 'chat_folders' BEGIN SELECT RAISE(ABORT, 'write failure'); END",
      );
      await expectLater(library.delete(id), throwsA(isA<SqliteException>()));
      expect(library.folders.single.id, id);
      await library.open('alice');
      expect(library.folders.single.id, id);
      sqlite.execute('DROP TRIGGER fail_folders');
      sqlite.close();
      await library.delete(id);
      await library.open('alice');
      expect(library.folders, isEmpty);
    },
  );

  test(
    'rapid edits serialize without losing memberships or creating duplicate names',
    () async {
      await Future.wait([
        library.saveFolder(name: 'One'),
        library.saveFolder(name: 'Two'),
      ]);
      final ids = library.folders.map((folder) => folder.id).toSet();
      await Future.wait([
        library.setChatFolders('alice', ids),
        library.setChatFolders('bob', ids),
      ]);
      await expectLater(
        library.saveFolder(name: ' one '),
        throwsA(isA<ChatFolderException>()),
      );
      await expectLater(
        library.saveFolder(name: ' '),
        throwsA(isA<ChatFolderException>()),
      );
      await library.open('alice');
      expect(library.folders, hasLength(2));
      expect(
        library.folders.every(
          (folder) => folder.chatIds.containsAll(['alice', 'bob']),
        ),
        isTrue,
      );
    },
  );

  test('malformed storage is not replaced by an empty collection', () async {
    await database.writeCache('alice', {'chat_folders': 'invalid'});
    await library.open('alice');
    expect(library.ready, isFalse);
    expect(library.loadError, isA<FormatException>());
    await expectLater(
      library.saveFolder(name: 'New'),
      throwsA(isA<ChatFolderException>()),
    );
    expect((await database.readCache('alice'))['chat_folders'], 'invalid');
    await database.writeCache('alice', {
      'chat_folders': '{"version":1,"folders":[]}',
    });
    await library.retry();
    expect(library.ready, isTrue);
    expect(library.loadError, isNull);
  });
}
