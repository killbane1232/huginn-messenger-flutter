import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/notification_service.dart';
import 'package:huginn_messenger/src/services/rns_settings_store.dart';

class _Settings extends RnsSettingsStore {
  _Settings() : super(Directory('test'));
  @override
  Future<RnsSettings?> load() async =>
      const RnsSettings(destination: 'rns://0123456789abcdef0123456789abcdef');
  @override
  Future<void> writeConfig(RnsSettings settings) async {}
}

class _Database extends FrontendDatabase {
  @override
  Future<Map<String, String>> readCache(String scope) async => {};
}

class _Inbox extends MessengerService {
  _Inbox() : super(frontendDatabase: _Database());
  final permissionsWhenRead = <bool>[];
  @override
  Future<bool> initFromStore(
    RnsSettingsStore store,
    RnsSettings settings, {
    String? dbPath,
  }) async => true;
  @override
  bool get isReady => true;
  @override
  bool get needsLoginSetup => true;
  @override
  List<ChatMessage> pendingNotifications() {
    permissionsWhenRead.add(NotificationService.notificationsEnabled);
    return [];
  }
}

void main() {
  testWidgets(
    'returning from System Settings refreshes permission before reading the inbox and showing a warning',
    (tester) async {
      const channel = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      var allowed = false;
      var requests = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'initialize':
            return true;
          case 'checkPermissions':
            return {'isEnabled': allowed};
          case 'requestPermissions':
            requests++;
            return false;
          case 'getNotificationAppLaunchDetails':
            return null;
          default:
            throw StateError('Unexpected notification call: ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final service = _Inbox();
      await tester.pumpWidget(
        HuginnApp(service: service, openSettings: () async => _Settings()),
      );
      await tester.pumpAndSettle();
      final warning = find.textContaining('disabled in macOS settings');
      expect(warning, findsOneWidget);
      expect(service.permissionsWhenRead, [false]);

      for (final granted in [true, false, true]) {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        allowed = granted;
        service.permissionsWhenRead.clear();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        service.onNotificationWake?.call();
        await tester.pumpAndSettle();
        expect(service.permissionsWhenRead, [granted]);
        expect(warning, granted ? findsNothing : findsOneWidget);
      }
      expect(requests, 1);
      await tester.pumpWidget(const SizedBox());
    },
    skip: !Platform.isMacOS,
  );
}
