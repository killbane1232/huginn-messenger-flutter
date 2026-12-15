import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/services/account_login.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/platform_service.dart';
import 'package:huginn_messenger/src/services/rns_settings_store.dart';
import 'package:huginn_messenger/src/widgets/rns_setup_screen.dart';

const destination = 'rns://0123456789abcdef0123456789abcdef';

class _Settings extends RnsSettingsStore {
  _Settings() : super(Directory('test-store'));
  RnsSettings? saved;
  RnsSettings? written;
  bool unreadable = false;
  @override
  Future<RnsSettings?> load() async {
    if (unreadable) throw const FormatException('damaged connection');
    return saved;
  }

  @override
  Future<void> writeConfig(RnsSettings settings) async => written = settings;
  @override
  Future<void> saveConnection(RnsSettings settings) async => saved = settings;
}

class _Database extends FrontendDatabase {
  @override
  Future<Map<String, String>> readCache(String scope) async => {};
}

class _Service extends MessengerService {
  _Service() : super(frontendDatabase: _Database());
  String identity = '550e8400-e29b-41d4-a716-446655440000';
  String? destinationUsed;
  int wakes = 0;
  int recoveries = 0;
  bool failRecovery = false;
  int imports = 0;
  int loginSaves = 0;
  final transfer = Completer<AccountTransferResult>();

  @override
  Future<AccountTransferResult> applyReloginSignature(String signature) async {
    imports++;
    final result = await transfer.future;
    if (result != AccountTransferResult.failed) identity = 'restored';
    return result;
  }

  @override
  void wakeConnections() => wakes++;

  @override
  Future<bool> recoverRnsConnection() async {
    recoveries++;
    if (failRecovery) throw StateError('offline');
    return true;
  }

  @override
  String get currentUsername => identity;
  @override
  Future<bool> init({
    String? username,
    required String muninnAddr,
    String? dbPath,
    String chunkTtl = '1w',
    required String rnsConfig,
    bool? useAutoInterface,
  }) async {
    destinationUsed = muninnAddr;
    return true;
  }

  @override
  Future<void> stopCore() async {}
  @override
  Future<bool> setUsername(String username) async {
    loginSaves++;
    identity = username;
    return true;
  }
}

void main() {
  late _Settings store;
  late _Service service;
  setUp(() {
    store = _Settings();
  });

  Future<void> show(
    WidgetTester tester,
    Size size, {
    String? identity,
    AndroidBackgroundService? backgroundService,
    List<bool>? permissions,
  }) async {
    service = _Service();
    if (identity != null) service.identity = identity;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      HuginnApp(
        service: service,
        backgroundService: backgroundService,
        openSettings: () async => store,
        // Widget tests run without a desktop notification server or D-Bus.
        initializeNotifications:
            ({
              required onNotificationTap,
              required onUpdateTap,
              required requestPermission,
            }) async {
              permissions?.add(requestPermission);
              return null;
            },
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> connect(WidgetTester tester) async {
    final field = find.widgetWithText(TextField, 'Muninn destination');
    await tester.enterText(field, destination);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, 'Connect');
    await tester.scrollUntilVisible(
      button,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  for (final size in [const Size(390, 844), const Size(1120, 800)]) {
    testWidgets('RNS setup precedes login exactly once at $size', (
      tester,
    ) async {
      await show(tester, size);
      expect(find.byType(RnsSetupScreen), findsOneWidget);
      expect(service.destinationUsed, isNull);
      await connect(tester);
      expect(service.destinationUsed, destination);
      expect(store.saved?.address, destination);
      expect(find.byType(FirstLoginScreen), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Login'), 'alice');
      final button = find.widgetWithText(FilledButton, 'Continue');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(service.identity, 'alice');
      expect(find.byType(HomeScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('upgrading an existing identity never asks for another login', (
    tester,
  ) async {
    await show(tester, const Size(390, 844), identity: 'alice');
    expect(find.textContaining('existing account'), findsOneWidget);
    await connect(tester);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(service.identity, 'alice');
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('existing RNS profile starts directly without discovery', (
    tester,
  ) async {
    store.saved = const RnsSettings(destination: destination);
    await show(tester, const Size(390, 844), identity: 'alice');
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(store.written?.address, destination);
    expect(service.destinationUsed, destination);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('damaged settings allow repair and retry', (tester) async {
    store.unreadable = true;
    await show(tester, const Size(390, 844));
    expect(find.byType(RnsSetupScreen), findsOneWidget);
    expect(service.destinationUsed, isNull);
    store.unreadable = false;
    await connect(tester);
    expect(find.byType(FirstLoginScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('first login can revisit the RNS settings without losing input', (
    tester,
  ) async {
    store.saved = const RnsSettings(destination: destination);
    await show(tester, const Size(390, 844));
    final input = find.widgetWithText(TextField, 'Login');
    await tester.enterText(input, 'alice');
    await tester.ensureVisible(find.text('Change connection'));
    await tester.tap(find.text('Change connection'));
    await tester.pumpAndSettle();
    expect(find.byType(RnsSetupScreen), findsOneWidget);
    expect(
      tester
          .widget<RnsSetupScreen>(find.byType(RnsSetupScreen))
          .initial
          ?.address,
      destination,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, 'alice');
    expect(service.loginSaves, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a committed transfer can reconnect later without exposing the key',
    (tester) async {
      store.saved = const RnsSettings(destination: destination);
      await show(tester, const Size(390, 844));
      await tester.ensureVisible(find.text('Apply key'));
      await tester.tap(find.text('Apply key'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Relogin key'),
        'fixture',
      );
      service.transfer.complete(AccountTransferResult.reconnect);
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Apply key'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      service.failRecovery = true;
      await tester.tap(find.text('Reconnect'));
      await tester.pumpAndSettle();
      expect(find.text('Could not reconnect. Try again.'), findsOneWidget);
      service.failRecovery = false;
      await tester.tap(find.text('Reconnect'));
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(service.imports, 1);
      expect(service.recoveries, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final retry in [false, true]) {
    testWidgets(
      'key import stays responsive and never repeats a committed transfer, retry=$retry',
      (tester) async {
        store.saved = const RnsSettings(destination: destination);
        await show(tester, const Size(390, 844));
        if (!Platform.isAndroid) {
          expect(find.text('Scan relogin QR code'), findsNothing);
        }
        await tester.ensureVisible(find.text('Apply key'));
        await tester.tap(find.text('Apply key'));
        await tester.pumpAndSettle();
        final key = find.widgetWithText(TextField, 'Relogin key');
        expect(tester.widget<TextField>(key).obscureText, isTrue);
        await tester.enterText(key, 'fixture');
        final submit = find.text('Apply');
        await tester.tap(submit);
        await tester.tap(submit);
        await tester.pump();
        expect(service.imports, 1);
        expect(find.textContaining('up to two minutes'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        await tester.pump(const Duration(seconds: 45));
        expect(tester.binding.hasScheduledFrame, isTrue);
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('Apply'), findsNothing);
        service.transfer.complete(
          retry
              ? AccountTransferResult.reconnect
              : AccountTransferResult.restored,
        );
        await tester.pumpAndSettle();
        if (retry) {
          expect(
            find.textContaining('Your account was restored'),
            findsOneWidget,
          );
          expect(find.byType(TextField), findsOneWidget);
          await tester.tap(find.text('Reconnect'));
          await tester.pumpAndSettle();
        }
        expect(service.recoveries, retry ? 1 : 0);
        expect(service.imports, 1);
        expect(service.loginSaves, 0);
        expect(service.currentUsername, 'restored');
        expect(find.byType(HomeScreen), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'Android retries service startup without blocking RNS or permissions',
    (tester) async {
      const channel = MethodChannel('com.example.huginn_messenger/background');
      final messenger = tester.binding.defaultBinaryMessenger;
      final permissions = <bool>[];
      final pending = Completer<bool>();
      int starts = 0;
      int stops = 0;
      int activities = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'startService':
            starts++;
            if (starts == 1) {
              throw PlatformException(code: 'SERVICE_START_FAILED');
            }
            if (starts == 2) return pending.future;
            return true;
          case 'hasActivity':
            if (++activities == 1) throw PlatformException(code: 'NO_ACTIVITY');
            return true;
          case 'stopService':
            stops++;
            return true;
          default:
            throw MissingPluginException();
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Future<void> networkChanged() async {
        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('networkChanged'),
          ),
          (_) {},
        );
      }

      Future<void> resume() async {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pump();
      }

      store.saved = const RnsSettings(destination: destination);
      await show(
        tester,
        const Size(390, 844),
        backgroundService: AndroidBackgroundService(isAndroid: true),
        permissions: permissions,
      );
      expect(starts, 1);
      expect(permissions, [false]);
      await networkChanged();
      expect(service.wakes, 1);
      await resume();
      expect(starts, 2);
      expect(service.wakes, 2);
      expect(service.recoveries, 1);
      expect(permissions, [false, true]);
      pending.completeError(PlatformException(code: 'SERVICE_START_FAILED'));
      await tester.pump();
      await resume();
      expect(starts, 3);
      expect(service.wakes, 3);
      expect(service.recoveries, 2);
      expect(permissions, [false, true, true]);
      expect(service.destinationUsed, destination);
      await tester.pumpWidget(const SizedBox());
      expect(stops, 1);
      await networkChanged();
      expect(service.wakes, 3);
    },
  );
}
