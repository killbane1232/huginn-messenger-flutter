import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/models/message_markdown.dart';
import 'package:huginn_messenger/src/models/peer_link.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/platform_service.dart';
import 'package:huginn_messenger/src/widgets/share_peer_dialog.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:qr_flutter/qr_flutter.dart';

final _signature = base64.encode(List.generate(32, (i) => 255 - i));
final _alice = PeerLink.fromPeerKey('alice:$_signature')!;

class _MemoryDatabase extends FrontendDatabase {
  @override
  Future<Map<String, String>> readCache(String scope) async => {};
  @override
  Future<void> writeCache(String scope, Map<String, String> data) async {}
}

class _Service extends MessengerService {
  _Service() : super(frontendDatabase: _MemoryDatabase());
  String? peerKey = 'bob:$_signature';
  String message = _alice.url;
  String sourceChat = 'source';
  List<Peer> localPeers = [];
  String? invitedPeer;

  @override
  bool inviteToGroup(String groupUid, String userId) {
    invitedPeer = userId;
    return true;
  }

  @override
  List<Peer> getPeers() => localPeers;
  @override
  List<Peer> get peers => localPeers;

  @override
  String? get currentPeerKey => peerKey;
  @override
  AppConfig get config => AppConfig(username: 'bob');
  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage(
    peerId != sourceChat || before != null
        ? []
        : [
            ChatMessage(
              msgId: 'message',
              chatId: sourceChat,
              from: 'sender',
              text: message,
              timestamp: DateTime(2026, 12, 9),
            ),
          ],
  );
}

class _Downloads extends PathProviderPlatform {
  String? path;
  _Downloads(this.path);
  @override
  Future<String?> getDownloadsPath() async => path;
}

void main() {
  test(
    'peer links preserve Unicode, reserved characters and signing identity',
    () {
      final link = PeerLink.fromPeerKey('Алиса /?#+%:$_signature')!;
      expect(PeerLink.tryParse(link.url)?.peerKey, link.peerKey);
      expect(PeerLink.tryParse(link.url)?.login, 'Алиса /?#+%');
      // App links must never be passed to an external URL launcher.
      expect(MessageMarkdown.isSafeLink(link.url), isFalse);
      expect(PeerLink.fromPeerKey('device-id'), isNull);
      expect(PeerLink.fromPeerKey('alice:not-a-public-key'), isNull);
      for (final url in [
        'huginn://peer/',
        'huginn://peer/alice',
        '${link.url}/extra',
        '${link.url}?key=another',
        '${link.url}#fragment',
        link.url.replaceFirst('peer/', 'peer:80/'),
        link.url.replaceFirst('peer/', 'user@peer/'),
        link.url.replaceFirst('peer/', 'other/'),
        link.url.replaceFirst('huginn:', 'https:'),
        'huginn://peer/%ZZ',
      ]) {
        expect(PeerLink.tryParse(url), isNull, reason: url);
      }
    },
  );

  test(
    'plain and Markdown peer links handle punctuation and code correctly',
    () {
      final nodes = MessageMarkdown.parseInline(
        '(${_alice.url}). [Alice](${_alice.url}) `${_alice.url}` '
        'huginn://peer/broken',
      );
      expect(
        nodes.where((n) => n.kind == MessageInlineKind.link).map((n) => n.url),
        [_alice.url, _alice.url],
      );
      expect(
        nodes.where((n) => n.kind == MessageInlineKind.code),
        hasLength(1),
      );
    },
  );

  late _Service service;
  setUp(() => service = _Service());
  tearDown(() => service.dispose());

  test(
    'search uses local peers offline and only accepts a full link for unknown peers',
    () {
      final local = Peer(
        login: 'Алиса_local',
        signatureKey: _signature,
        online: true,
      );
      service.localPeers = [local];
      expect(service.searchPeers(' АЛИСА_ '), [local]);
      expect(service.searchPeers('%'), isEmpty);
      expect(service.searchPeers('alice'), isEmpty);
      expect(service.searchPeers('huginn://peer/alice'), isEmpty);
      final shared = service.searchPeers(_alice.url).single;
      expect(shared.key, _alice.peerKey);
      expect(service.localPeers, [local]);
      final localLink = PeerLink.fromPeerKey(local.key)!;
      expect(service.searchPeers(localLink.url).single, same(local));
    },
  );

  for (final self in [false, true]) {
    testWidgets('pasted ${self ? 'own' : 'unknown'} peer link opens its chat', (
      tester,
    ) async {
      if (self) service.peerKey = _alice.peerKey;
      await tester.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'alice');
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey(_alice.peerKey)), findsNothing);
      await tester.enterText(find.byType(TextField), _alice.url);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(_alice.peerKey)));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ChatScreen>(find.byType(ChatScreen)).peerId,
        self ? savedMessagesChatId : _alice.peerKey,
      );
    });
  }

  Future<void> showSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: SettingsScreen(service: service)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-profile')));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'group invitations accept a shared identity without name discovery',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ChatScreen(
            service: service,
            peerId: 'group',
            peerName: 'Group',
            isGroup: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Invite to group'));
      await tester.pumpAndSettle();
      final search = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(search, 'alice');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'alice'), findsNothing);
      await tester.enterText(search, _alice.url);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'alice'));
      await tester.pumpAndSettle();
      expect(service.invitedPeer, _alice.peerKey);
    },
  );

  testWidgets(
    'profile copies its current identity and shows the same QR link',
    (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await showSettings(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'Username'),
        'unsaved name',
      );
      await tester.tap(find.text('Share peer'));
      await tester.pumpAndSettle();
      expect(find.byType(QrImageView), findsNothing);
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();
      expect(PeerLink.tryParse(copied!)?.peerKey, service.currentPeerKey);
      expect(PeerLink.tryParse(copied!)?.login, 'bob');
      await tester.tap(find.text('Show QR code?'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SharePeerDialog>(find.byType(SharePeerDialog)).link.url,
        copied,
      );
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text('Save to Downloads'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('unavailable identity never falls back to a login-only link', (
    tester,
  ) async {
    service.peerKey = null;
    await showSettings(tester);
    await tester.tap(find.text('Share peer'));
    await tester.pumpAndSettle();
    expect(find.byType(SharePeerDialog), findsNothing);
    expect(
      find.textContaining('Your peer link is unavailable'),
      findsOneWidget,
    );
  });

  for (final source in ['direct', 'group', savedMessagesChatId]) {
    testWidgets(
      'link in $source opens the exact unknown peer and back restores source',
      (tester) async {
        service.sourceChat = source;
        service.message = source == 'group'
            ? '[Alice](${_alice.url})'
            : _alice.url;
        await tester.pumpWidget(
          MaterialApp(
            home: ChatScreen(
              service: service,
              peerId: source,
              peerName: 'Original chat',
              isGroup: source == 'group',
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(source == 'group' ? 'Alice' : _alice.url));
        await tester.pumpAndSettle();
        final chat = tester.widget<ChatScreen>(find.byType(ChatScreen));
        expect(chat.peerId, _alice.peerKey);
        expect(chat.peerName, 'alice');
        expect(chat.isGroup, isFalse);
        expect(service.activeChat.chatId, _alice.peerKey);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(
          tester.widget<ChatScreen>(find.byType(ChatScreen)).peerId,
          source,
        );
        expect(service.activeChat.chatId, source);
      },
    );
  }

  for (final self in [true, false]) {
    testWidgets(
      self
          ? 'own link opens Saved Messages'
          : 'current peer link does not stack a duplicate chat',
      (tester) async {
        service.peerKey = self ? _alice.peerKey : service.peerKey;
        service.sourceChat = self ? 'source' : _alice.peerKey;
        await tester.pumpWidget(
          MaterialApp(
            home: ChatScreen(
              service: service,
              peerId: service.sourceChat,
              peerName: 'Original chat',
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(_alice.url));
        await tester.pumpAndSettle();
        expect(
          tester.widget<ChatScreen>(find.byType(ChatScreen)).peerId,
          self ? savedMessagesChatId : _alice.peerKey,
        );
        if (!self) {
          expect(find.byType(ChatScreen, skipOffstage: false), findsOneWidget);
        }
      },
    );
  }

  testWidgets(
    'QR save button writes a PNG with the exact link and white quiet zone; failure can be retried',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('peer-qr-test-'),
      ))!;
      final original = PathProviderPlatform.instance;
      final downloads = _Downloads(null);
      PathProviderPlatform.instance = downloads;
      addTearDown(() async {
        PathProviderPlatform.instance = original;
        await directory.delete(recursive: true);
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: SharePeerDialog(
              link: _alice,
              settings: service.appearanceSettings,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Show QR code?'));
      await tester.pumpAndSettle();
      Future<void> save() async {
        final button = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Save to Downloads'),
        );
        await tester.runAsync(() async {
          await (button.onPressed as dynamic)();
        });
        await tester.pumpAndSettle();
      }

      await save();
      expect(find.textContaining('Could not save the QR code'), findsOneWidget);
      downloads.path = directory.path;
      await save();
      expect(find.text('QR code saved to Downloads/Huginn'), findsOneWidget);
      await tester.runAsync(() async {
        final files = await Directory(
          '${directory.path}/Huginn',
        ).list().toList();
        expect(files, hasLength(1));
        final bytes = await File(files.single.path).readAsBytes();
        expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
        final codec = await ui.instantiateImageCodec(bytes);
        final image = (await codec.getNextFrame()).image;
        final rgba = (await image.toByteData())!;
        final expected = QrImage(
          QrCode.fromData(
            data: _alice.url,
            errorCorrectLevel: QrErrorCorrectLevel.M,
          ),
        );
        final module = image.width ~/ (expected.moduleCount + 8);
        int pixel(int x, int y) => rgba.getUint32((y * image.width + x) * 4);
        expect(image.width, image.height);
        expect(pixel(0, 0), 0xffffffff);
        expect(pixel(image.width - 1, image.height - 1), 0xffffffff);
        for (var y = 0; y < expected.moduleCount; y++) {
          for (var x = 0; x < expected.moduleCount; x++) {
            expect(
              pixel(
                (x + 4) * module + module ~/ 2,
                (y + 4) * module + module ~/ 2,
              ),
              expected.isDark(y, x) ? 0x000000ff : 0xffffffff,
            );
          }
        }
        image.dispose();
        codec.dispose();
        await PlatformService.saveQrCodeToDownloads(bytes);
        expect(await Directory('${directory.path}/Huginn').list().length, 2);
      });
      expect(tester.takeException(), isNull);
    },
  );
}
