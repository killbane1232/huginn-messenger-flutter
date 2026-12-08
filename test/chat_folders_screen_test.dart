import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/models/chat_folder.dart';
import 'package:huginn_messenger/src/services/chat_folder_library.dart';
import 'package:huginn_messenger/src/widgets/chat_folder_navigation.dart';
import 'package:huginn_messenger/src/widgets/chat_folders_screen.dart';

import 'support/memory_chat_folder_store.dart';

class _Messenger extends MessengerService {
  _Messenger(ChatFolderLibrary folders) : super(chatFolders: folders);

  final peerList = [Peer(login: 'Alice'), Peer(login: 'Bob')];
  final groupList = [GroupChat(uid: 'group', name: 'Friends')];
  final hidden = <String>{};

  @override
  List<Peer> get peers => peerList;
  @override
  List<Peer> getPeers() => peers;
  @override
  List<GroupChat> getGroups() => groupList;
  @override
  Set<String> getHiddenChatIds() => Set.of(hidden);
  @override
  String get currentUsername => 'me';
  @override
  String get currentUserId => 'my-id';
}

void main() {
  late MemoryChatFolderStore store;
  late ChatFolderLibrary library;
  late _Messenger service;

  setUp(() async {
    store = MemoryChatFolderStore();
    library = ChatFolderLibrary(store: store);
    await library.open('test-profile');
    service = _Messenger(library);
  });
  tearDown(() => service.dispose());

  Future<void> showHome(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    TargetPlatform platform = TargetPlatform.android,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: HomeScreen(service: service),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder folder(String id) => find.byKey(ValueKey('chat-folder:$id'));
  Finder chat(String id) => find.byKey(ValueKey(id));

  String? selectedFolder(WidgetTester tester) => tester
      .widget<ChatFolderNavigation>(find.byType(ChatFolderNavigation))
      .selectedId;

  Future<void> revealChat(WidgetTester tester, String id) =>
      tester.scrollUntilVisible(
        chat(id),
        80,
        scrollable: find.descendant(
          of: find.byKey(
            PageStorageKey('chat-list:${selectedFolder(tester) ?? 'all'}'),
          ),
          matching: find.byType(Scrollable),
        ),
      );

  Future<void> swipeFolder(WidgetTester tester, {bool next = true}) async {
    final pages = find.byKey(const ValueKey('chat-folder-pages'));
    await tester.timedDrag(
      pages,
      Offset(tester.getSize(pages).width * (next ? -0.7 : 0.7), 0),
      const Duration(milliseconds: 400),
    );
    await tester.pumpAndSettle();
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final size in [const Size(390, 844), const Size(844, 390)]) {
      testWidgets(
        '$platform at $size swipes through folders including empty ones',
        (tester) async {
          await library.saveFolder(name: 'Work', chatIds: ['Alice']);
          await library.saveFolder(name: 'Empty');
          await library.saveFolder(name: 'Social', chatIds: ['group']);
          final ids = library.folders.map((folder) => folder.id).toList();
          await showHome(tester, platform: platform, size: size);

          await swipeFolder(tester, next: false);
          expect(selectedFolder(tester), isNull);
          await swipeFolder(tester);
          expect(selectedFolder(tester), ids[0]);
          expect(chat('Alice'), findsOneWidget);
          expect(chat('Bob'), findsNothing);
          expect(chat('group'), findsNothing);
          await swipeFolder(tester);
          expect(selectedFolder(tester), ids[1]);
          expect(find.text('No chats in this folder'), findsOneWidget);
          await swipeFolder(tester);
          expect(selectedFolder(tester), ids[2]);
          expect(chat('group'), findsOneWidget);
          expect(chat('Alice'), findsNothing);
          await swipeFolder(tester);
          expect(selectedFolder(tester), ids[2]);
          for (final id in [ids[1], ids[0], null]) {
            await swipeFolder(tester, next: false);
            expect(selectedFolder(tester), id);
          }
          expect(chat('Alice'), findsOneWidget);
          await revealChat(tester, 'Bob');
          expect(chat('Bob'), findsOneWidget);
          expect(find.byType(ChatScreen), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'drag follows the finger through selection changes and can reverse',
    (tester) async {
      await library.saveFolder(name: 'Work', chatIds: ['Alice']);
      final id = library.folders.single.id;
      await showHome(tester);
      final pages = find.byKey(const ValueKey('chat-folder-pages'));
      final width = tester.getSize(pages).width;
      final gesture = await tester.startGesture(tester.getCenter(pages));
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump();
      await gesture.moveBy(Offset(-width * 0.65, 0));
      await tester.pump();
      await tester.pump();
      expect(selectedFolder(tester), id);
      expect(
        tester.widget<PageView>(pages).controller!.page,
        inExclusiveRange(0.5, 1),
      );
      await gesture.moveBy(Offset(width * 0.5, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(selectedFolder(tester), isNull);
      expect(chat('Alice'), findsOneWidget);
      await revealChat(tester, 'Bob');
      expect(chat('Bob'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('short horizontal drags and vertical scrolling keep the folder', (
    tester,
  ) async {
    service.peerList.addAll(
      List.generate(30, (index) => Peer(login: 'Peer $index')),
    );
    await library.saveFolder(
      name: 'Work',
      chatIds: service.peerList.map((peer) => peer.key),
    );
    await library.saveFolder(name: 'Empty');
    final id = library.folders.first.id;
    await showHome(tester);
    await tester.tap(folder(id));
    await tester.pumpAndSettle();
    final pages = find.byKey(const ValueKey('chat-folder-pages'));
    await tester.drag(pages, const Offset(-35, 0));
    await tester.pumpAndSettle();
    expect(selectedFolder(tester), id);
    await tester.drag(find.byType(ListView), const Offset(15, -350));
    await tester.pumpAndSettle();
    expect(selectedFolder(tester), id);
    double scrollOffset() => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .pixels;
    final offset = scrollOffset();
    expect(offset, greaterThan(0));
    await swipeFolder(tester);
    await swipeFolder(tester, next: false);
    expect(selectedFolder(tester), id);
    expect(scrollOffset(), closeTo(offset, 0.1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'swiping stays synchronized with taps, folder order and deletion',
    (tester) async {
      await library.saveFolder(name: 'Alice', chatIds: ['Alice']);
      await library.saveFolder(name: 'Bob', chatIds: ['Bob']);
      final alice = library.folders.first.id;
      final bob = library.folders.last.id;
      await showHome(tester);
      await tester.ensureVisible(folder(bob));
      await tester.tap(folder(bob));
      await tester.pumpAndSettle();
      await revealChat(tester, 'Bob');
      expect(chat('Bob'), findsOneWidget);
      await swipeFolder(tester, next: false);
      expect(selectedFolder(tester), alice);
      expect(chat('Alice'), findsOneWidget);
      await library.reorder([bob, alice]);
      await tester.pumpAndSettle();
      expect(selectedFolder(tester), alice);
      expect(chat('Alice'), findsOneWidget);
      await swipeFolder(tester, next: false);
      expect(selectedFolder(tester), bob);
      await revealChat(tester, 'Bob');
      expect(chat('Bob'), findsOneWidget);
      await library.delete(bob);
      await tester.pumpAndSettle();
      expect(selectedFolder(tester), isNull);
      await swipeFolder(tester);
      expect(selectedFolder(tester), alice);
      await library.delete(alice);
      await tester.pumpAndSettle();
      await swipeFolder(tester);
      expect(selectedFolder(tester), isNull);
      expect(chat('Alice'), findsOneWidget);
      await revealChat(tester, 'Bob');
      expect(chat('Bob'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'phone tabs become a left rail on rotation and preserve selection',
    (tester) async {
      await library.saveFolder(name: 'Work', chatIds: ['Alice', 'group']);
      final id = library.folders.single.id;
      await showHome(tester);
      expect(find.byKey(const ValueKey('chat-folder-tabs')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-folder-rail')), findsNothing);
      expect(
        tester.getTopLeft(folder(id)).dy,
        greaterThan(tester.getBottomLeft(find.byType(TextField)).dy),
      );
      await tester.tap(folder(id));
      await tester.pumpAndSettle();
      expect(chat('Alice'), findsOneWidget);
      expect(chat('group'), findsOneWidget);
      expect(chat('Bob'), findsNothing);

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-folder-rail')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-folder-tabs')), findsNothing);
      expect(
        tester.getTopRight(folder(id)).dx,
        lessThan(tester.getTopLeft(find.byType(TextField)).dx),
      );
      expect(chat('Bob'), findsNothing);
      await tester.tap(folder('all'));
      await tester.pumpAndSettle();
      await revealChat(tester, 'Bob');
      expect(chat('Bob'), findsOneWidget);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-folder-tabs')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final platform in [
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets('$platform keeps the rail even in a tall desktop window', (
      tester,
    ) async {
      await library.saveFolder(name: 'Work', chatIds: ['Bob']);
      await showHome(tester, size: const Size(600, 900), platform: platform);
      expect(find.byKey(const ValueKey('chat-folder-rail')), findsOneWidget);
      await tester.tap(folder(library.folders.single.id));
      await tester.pumpAndSettle();
      await revealChat(tester, 'Bob');
      expect(chat('Bob'), findsOneWidget);
      expect(chat('Alice'), findsNothing);
      expect(find.byType(PageView), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(selectedFolder(tester), library.folders.single.id);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('unread counts exclude hidden chats and update after reading', (
    tester,
  ) async {
    await library.saveFolder(name: 'Work', chatIds: ['Alice', 'Bob', 'group']);
    final customId = library.folders.single.id;
    await library.saveFolder(name: 'Unread', type: ChatFolderType.unread);
    final unreadId = library.folders.last.id;
    service.hidden.add('Bob');
    for (final id in ['Alice', 'Bob', 'group']) {
      service.markMessageUnread(
        ChatMessage(
          from: 'other',
          chatId: id,
          text: 'Hello',
          timestamp: DateTime.utc(2026),
        ),
      );
    }
    await showHome(tester, size: const Size(844, 390));
    Finder badge(String id) => find.byKey(ValueKey('folder-unread:$id'));
    expect(
      find.descendant(of: badge(customId), matching: find.text('2')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: badge('all'), matching: find.text('2')),
      findsOneWidget,
    );
    await tester.tap(folder(unreadId));
    await tester.pumpAndSettle();
    expect(chat('Alice'), findsOneWidget);
    expect(chat('group'), findsOneWidget);
    expect(chat('Bob'), findsNothing);
    service.markChatRead('Alice');
    await tester.pumpAndSettle();
    expect(chat('Alice'), findsNothing);
    expect(
      find.descendant(of: badge(unreadId), matching: find.text('1')),
      findsOneWidget,
    );
    service.markChatRead('group');
    await tester.pumpAndSettle();
    expect(find.text('No chats in this folder'), findsOneWidget);
    expect(badge(unreadId), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('create, edit, reorder and delete folders through management', (
    tester,
  ) async {
    await showHome(tester);
    await tester.tap(find.byKey(const ValueKey('manage-chat-folders')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create folder'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('chat-folder-name')),
      'Work',
    );
    await tester.tap(find.byKey(const ValueKey('folder-chat:Alice')));
    await tester.tap(find.byKey(const ValueKey('folder-chat:group')));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final id = library.folders.single.id;
    expect(library.folders.single.chatIds, {'Alice', 'group'});
    await tester.tap(find.text('Work'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('chat-folder-name')),
      'Team',
    );
    await tester.tap(find.byKey(const ValueKey('folder-chat:Alice')));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(library.folders.single.name, 'Team');
    expect(library.folders.single.chatIds, {'group'});

    await library.saveFolder(name: 'Second');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Folder options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move down'));
    await tester.pumpAndSettle();
    expect(library.folders.last.id, id);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.ensureVisible(folder(id));
    await tester.tap(folder(id));
    await tester.pumpAndSettle();
    expect(chat('group'), findsOneWidget);
    expect(chat('Alice'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('manage-chat-folders')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Folder options').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete folder'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(folder(id), findsNothing);
    expect(chat('Alice'), findsOneWidget);
    expect(chat('group'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'context menu assigns one chat to multiple folders and removes membership',
    (tester) async {
      await library.saveFolder(name: 'Work');
      await library.saveFolder(name: 'Friends');
      await showHome(tester);
      await tester.tap(chat('Bob'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add to folders'));
      await tester.pumpAndSettle();
      for (final name in ['Work', 'Friends']) {
        await tester.tap(find.widgetWithText(CheckboxListTile, name));
      }
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(
        library.folders.every((folder) => folder.chatIds.contains('Bob')),
        isTrue,
      );
      await tester.longPress(chat('Bob'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add to folders'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Work'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(library.folders.first.chatIds, isEmpty);
      expect(library.folders.last.chatIds, {'Bob'});
    },
  );

  testWidgets('failed save keeps editor and selection for a successful retry', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: ChatFoldersScreen(service: service)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create folder'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('chat-folder-name')),
      'Work',
    );
    await tester.tap(find.byKey(const ValueKey('folder-chat:Bob')));
    store.failWrites = true;
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(library.folders, isEmpty);
    expect(
      find.text('Could not save chat folders. Please try again.'),
      findsOneWidget,
    );
    store.failWrites = false;
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(library.folders.single.chatIds, {'Bob'});
    expect(find.byType(ChatFoldersScreen), findsOneWidget);
  });

  testWidgets(
    'many folders scroll in portrait and short landscape without overflow',
    (tester) async {
      for (var index = 0; index < 15; index++) {
        await library.saveFolder(name: 'Folder $index');
      }
      final last = library.folders.last.id;
      await showHome(tester, size: const Size(320, 640));
      final tabs = find.descendant(
        of: find.byKey(const ValueKey('chat-folder-tabs')),
        matching: find.byType(SingleChildScrollView),
      );
      await tester.drag(tabs, const Offset(-2400, 0));
      await tester.pumpAndSettle();
      await tester.tap(folder(last));
      await tester.pumpAndSettle();
      expect(find.text('No chats in this folder'), findsOneWidget);
      tester.view.physicalSize = const Size(640, 320);
      await tester.pumpAndSettle();
      final rail = find.descendant(
        of: find.byKey(const ValueKey('chat-folder-rail')),
        matching: find.byType(SingleChildScrollView),
      );
      await tester.drag(rail, const Offset(0, -2000));
      await tester.pumpAndSettle();
      await tester.tap(folder(last));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
