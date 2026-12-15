import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';

ChatMessage invitation([String status = 'pending']) => ChatMessage.fromJson({
  'msg_id': 'inv-1',
  'chat_id': 'Sam:key',
  'from': 'Sam',
  'text': 'Design',
  'group_invitation': {'name': 'Design', 'status': status, 'uid': 'room'},
});

class _Service extends MessengerService {
  var attempts = 0;
  bool fail = false;
  bool throwing = false;
  ChatMessage? pending;
  final answers = <bool>[];
  @override
  List<Peer> getPeers() => [Peer(login: 'Sam', signatureKey: 'key')];
  @override
  List<Peer> get peers => getPeers();
  @override
  List<Peer> searchPeers(String query) => getPeers();
  @override
  bool inviteToGroup(String groupUid, String userId) {
    attempts++;
    if (throwing) throw StateError('sensitive backend details');
    return !fail;
  }

  @override
  List<ChatMessage> getGroupInvitations() => [?pending];
  @override
  ChatMessage respondGroupInvitation(String messageId, {required bool accept}) {
    expect(messageId, 'inv-1');
    answers.add(accept);
    if (fail) throw StateError('invitation_storage');
    pending = null;
    return invitation(accept ? 'accepted' : 'declined');
  }

  @override
  Future<HistoryPage> getHistoryPage(
    String peerId, {
    int limit = 64,
    String? before,
  }) async => HistoryPage([?pending]);
}

void main() {
  late _Service service;
  setUp(() => service = _Service());
  tearDown(() => service.dispose());
  Future<void> start(WidgetTester t, {bool group = false}) async {
    await t.pumpWidget(
      MaterialApp(
        home: ChatScreen(
          service: service,
          peerId: group ? 'room' : 'Sam:key',
          peerName: group ? 'Design' : 'Sam',
          isGroup: group,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  test(
    'safe metadata survives caching and late pages cannot reopen a decision',
    () {
      final cached = ChatMessage.fromJson(invitation().toJson());
      expect(cached.groupInvitation!.status, 'pending');
      expect(invitation('accepted').shouldReplace(cached), isTrue);
      expect(cached.shouldReplace(invitation('declined')), isFalse);
      expect(
        ChatMessage.fromJson({'text': '__group_invite__:secret'}).preview,
        isNot(contains('secret')),
      );
    },
  );

  for (final throwing in [false, true]) {
    testWidgets(
      'failed invite returns to filtered contacts (throws=$throwing)',
      (t) async {
        service.fail = true;
        service.throwing = throwing;
        await start(t, group: true);
        await t.tap(find.byTooltip('Invite to group'));
        await t.pumpAndSettle();
        final input = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await t.enterText(input, 'Sam');
        await t.pumpAndSettle();
        await t.tap(find.text('Sam').last);
        await t.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(t.widget<TextField>(input).controller!.text, 'Sam');
        expect(
          find.text('Could not send invitation. Try again.'),
          findsOneWidget,
        );
        service.throwing = service.fail = false;
        await t.tap(find.text('Sam').last);
        await t.pumpAndSettle();
        expect(service.attempts, 2);
        expect(find.byType(AlertDialog), findsNothing);
      },
    );
  }

  for (final accept in [true, false]) {
    testWidgets(
      'user chooses whether to join, retry after storage error (accept=$accept)',
      (t) async {
        service.pending = invitation();
        service.fail = true;
        await start(t);
        expect(service.answers, isEmpty);
        final action = find.text(accept ? 'Accept' : 'Decline');
        await t.tap(action);
        await t.pumpAndSettle();
        expect(
          find.text('Could not save your choice. Try again.'),
          findsOneWidget,
        );
        service.fail = false;
        await t.tap(action);
        await t.pumpAndSettle();
        expect(service.answers, [accept, accept]);
        expect(
          find.text(accept ? 'Joined Design' : 'Invitation to Design declined'),
          findsOneWidget,
        );
        expect(find.text('Accept'), findsNothing);
        expect(find.text('Decline'), findsNothing);
      },
    );
  }

  testWidgets(
    'pending invitations remain accessible outside the contact list',
    (t) async {
      service.appearanceSettings.language = 'ru';
      service.pending = invitation();
      await t.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Приглашения в группы'));
      await t.pumpAndSettle();
      await t.tap(find.text('Отклонить'));
      await t.pumpAndSettle();
      expect(service.answers, [false]);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byTooltip('Приглашения в группы'), findsNothing);
    },
  );
  for (final ru in [false, true]) {
    testWidgets('invite on 320px with keyboard and scale 1.5 ru=$ru', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 568);
      addTearDown(t.view.reset);
      service.appearanceSettings.language = ru ? 'ru' : 'en';
      service.fail = true;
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
            peerId: 'room',
            peerName: 'Design',
            isGroup: true,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byIcon(Icons.person_add));
      await t.pumpAndSettle();
      final input = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      await t.enterText(input, 'Sam');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final peer = find.widgetWithText(ListTile, 'Sam');
      await t.ensureVisible(peer);
      await t.pumpAndSettle();
      await t.tap(peer);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(service.attempts, 1);
      expect(t.widget<TextField>(input).controller!.text, 'Sam');
      service.fail = false;
      final results = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(CustomScrollView),
      );
      await t.dragUntilVisible(
        peer,
        results,
        const Offset(0, -65),
        maxIteration: 10,
      );
      await t.ensureVisible(peer);
      await t.pumpAndSettle();
      await t.tap(peer);
      await t.pumpAndSettle();
      expect(service.attempts, 2);
      expect(find.byType(AlertDialog), findsNothing);
    });
  }
}
