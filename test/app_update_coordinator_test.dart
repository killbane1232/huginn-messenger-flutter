import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/app_update_monitor.dart';
import 'package:huginn_messenger/src/services/app_update_service.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/widgets/app_update_coordinator.dart';
import 'package:huginn_messenger/src/widgets/app_updates_section.dart';

class _Reminders extends FrontendDatabase {
  final values = <String, String>{};

  @override
  Future<String?> readCacheEntry(String scope, String key) async => values[key];

  @override
  Future<void> writeCache(String scope, Map<String, String> data) async =>
      values.addAll(data);
}

UpdateCheck _available(String version, {bool withChecksum = true}) =>
    UpdateCheck(
      currentVersion: '1.0.0',
      release: AppRelease(
        version: version,
        asset: UpdateAsset(
          name: 'update.apk',
          url: Uri.parse('https://github.com/update'),
          size: 1048576,
          digest: withChecksum ? 'sha256:${"a" * 64}' : null,
        ),
      ),
    );

class _Updates extends AppUpdateService {
  _Updates() : super(platform: UpdatePlatform.android);
  int checks = 0;
  Object? failure;
  Completer<UpdateCheck>? pending;
  UpdateCheck result = _available('1.2.0');

  @override
  Future<String> currentVersion() async => '1.0.0';

  @override
  Future<UpdateCheck> check() async {
    checks++;
    if (failure != null) throw failure!;
    return pending?.future ?? result;
  }
}

void main() {
  late _Updates updates;
  late AppUpdateMonitor monitor;
  late GlobalKey<NavigatorState> navigator;
  late List<UpdateCheck> notifications;
  late int opens;
  late bool notificationFailure;

  setUp(() {
    updates = _Updates();
    monitor = AppUpdateMonitor(service: updates);
    navigator = GlobalKey<NavigatorState>();
    notifications = [];
    opens = 0;
    notificationFailure = false;
  });
  tearDown(() {
    monitor.dispose();
    updates.dispose();
  });

  Future<void> show(
    WidgetTester tester, {
    bool ready = true,
    bool notificationsReady = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (_, child) => AppUpdateCoordinator(
          monitor: monitor,
          navigatorKey: navigator,
          canPresent: ready,
          notificationsReady: notificationsReady,
          text: (en, ru) => en,
          showNotification: (check) async {
            if (notificationFailure) throw StateError('permission denied');
            notifications.add(check);
          },
          onOpenUpdates: (check) async {
            opens++;
            await navigator.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  appBar: AppBar(title: const Text('Update settings')),
                  body: AppUpdatesSection(
                    service: updates,
                    initialCheck: check,
                    checkOnOpen: true,
                  ),
                ),
              ),
            );
          },
          child: child!,
        ),
        home: const Scaffold(body: Text('Messages')),
      ),
    );
    await tester.pumpAndSettle();
  }

  void testUpdates(
    String description,
    Future<void> Function(WidgetTester) body,
  ) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox());
        monitor.dispose();
        monitor = AppUpdateMonitor(service: updates);
      }
    });
  }

  testUpdates('launch and daily checks are deduplicated and stop on dispose', (
    tester,
  ) async {
    updates.pending = Completer<UpdateCheck>();
    monitor.start();
    monitor.start();
    final otherCheck = monitor.check();
    expect(updates.checks, 1);
    updates.pending!.complete(updates.result);
    await tester.pump();
    await otherCheck;
    updates.pending = null;
    await tester.pump(const Duration(hours: 23));
    expect(updates.checks, 1);
    await tester.pump(const Duration(hours: 1));
    expect(updates.checks, 2);
    expect(monitor.completedChecks, 2);
    monitor.dispose();
    monitor = AppUpdateMonitor(service: updates);
    await tester.pump(const Duration(days: 2));
    expect(updates.checks, 2);
  });

  testUpdates(
    'Later silences this version across three reopens and a restart',
    (tester) async {
      final database = _Reminders();
      var now = DateTime.utc(2026, 12, 1);
      AppUpdateMonitor createMonitor() => AppUpdateMonitor(
        service: updates,
        database: database,
        now: () => now,
      );
      monitor.dispose();
      monitor = createMonitor();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await show(tester);
      expect(updates.checks, 1);
      expect(notifications, hasLength(1));
      expect(find.text('Update available'), findsOneWidget);
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(updates.checks, 1);
      expect(find.byType(AlertDialog), findsNothing);
      for (var i = 0; i < 3; i++) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(notifications, hasLength(1));
      }
      expect(updates.checks, 4);
      await tester.pumpWidget(const SizedBox());
      monitor.dispose();
      monitor = createMonitor();
      await show(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(notifications, hasLength(1));

      updates.result = _available('1.3.0');
      await monitor.check();
      await tester.pumpAndSettle();
      expect(notifications, hasLength(2));
      expect(find.textContaining('Huginn 1.3.0'), findsOneWidget);
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      now = now.add(const Duration(hours: 23));
      await monitor.check();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      now = now.add(const Duration(hours: 1));
      await monitor.check();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(notifications, hasLength(3));
    },
  );

  testUpdates(
    'Later also suppresses a queued notification but allows manual settings',
    (tester) async {
      await show(tester, notificationsReady: false);
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      await show(tester);
      expect(notifications, isEmpty);
      monitor.requestOpenSettings();
      await tester.pumpAndSettle();
      expect(find.text('Update settings'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(opens, 1);
    },
  );

  testUpdates(
    'a release without a suitable package and checksum never prompts',
    (tester) async {
      updates.result = _available('1.2.0', withChecksum: false);
      await show(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(notifications, isEmpty);
      updates.result = const UpdateCheck(
        currentVersion: '1.0.0',
        release: AppRelease(version: '1.2.0'),
      );
      await monitor.check();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(notifications, isEmpty);
      updates.result = _available('1.2.0');
      await monitor.check();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(notifications, hasLength(1));
    },
  );

  testUpdates('background checks notify immediately and defer the popup', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    updates.pending = Completer<UpdateCheck>();
    await show(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    updates.pending!.complete(updates.result);
    await tester.pump();
    expect(notifications, hasLength(1));
    expect(find.byType(AlertDialog), findsNothing);
    updates.pending = Completer<UpdateCheck>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    updates.pending!.complete(updates.result);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testUpdates('notification readiness and app readiness are independent', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(tester, ready: false, notificationsReady: false);
    expect(updates.checks, 1);
    expect(notifications, isEmpty);
    expect(find.byType(AlertDialog), findsNothing);
    await show(tester, ready: false);
    expect(notifications, hasLength(1));
    expect(find.byType(AlertDialog), findsNothing);
    await show(tester);
    expect(updates.checks, 1);
    expect(notifications, hasLength(1));
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testUpdates('notification tap replaces the popup with installable settings', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(tester);
    monitor.requestOpenSettings();
    await tester.pumpAndSettle();
    expect(opens, 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Update settings'), findsOneWidget);
    expect(find.text('Version 1.2.0 is available (1.0 MB).'), findsOneWidget);
    expect(updates.checks, 1);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Messages'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testUpdates('popup action opens settings; a daily check also alerts', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(tester);
    await tester.tap(find.text('Open updates'));
    await tester.pumpAndSettle();
    expect(opens, 1);
    expect(find.text('Update settings'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(days: 1));
    await tester.pumpAndSettle();
    expect(updates.checks, 2);
    expect(notifications, hasLength(2));
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testUpdates('cold-launch tap waits for readiness and skips the popup', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    monitor.requestOpenSettings();
    await show(tester, ready: false);
    expect(opens, 0);
    await show(tester);
    expect(opens, 1);
    expect(find.text('Update settings'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testUpdates(
    'offline and up-to-date checks stay quiet; failures can recover',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      updates.failure = StateError('offline');
      await show(tester);
      expect(notifications, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      updates.failure = null;
      updates.result = const UpdateCheck(
        currentVersion: '1.2.0',
        release: AppRelease(version: '1.2.0'),
      );
      await tester.pump(const Duration(days: 1));
      await tester.pumpAndSettle();
      expect(updates.checks, 2);
      expect(notifications, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      updates.result = _available('1.3.0');
      notificationFailure = true;
      await tester.pump(const Duration(days: 1));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testUpdates('disposing while a check runs cancels late alerts and timers', (
    tester,
  ) async {
    updates.pending = Completer<UpdateCheck>();
    await show(tester);
    await tester.pumpWidget(const SizedBox());
    monitor.dispose();
    monitor = AppUpdateMonitor(service: updates);
    updates.pending!.complete(updates.result);
    await tester.pump(const Duration(days: 2));
    expect(notifications, isEmpty);
    expect(updates.checks, 1);
    expect(tester.takeException(), isNull);
  });
}
