import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'update notifications route warm and cold taps without opening a chat',
    () async {
      const channel = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      final chats = <String>[];
      var updateTaps = 0;
      var permitted = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'initialize':
            return true;
          case 'checkPermissions':
            return {'isEnabled': permitted};
          case 'getNotificationAppLaunchDetails':
            return {
              'notificationLaunchedApp': true,
              'notificationResponse': {
                'notificationId': -1000,
                'notificationResponseType': 0,
                'payload': NotificationService.appUpdatePayload,
              },
            };
          case 'show':
            return null;
          default:
            throw StateError('Unexpected notification call: ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      expect(
        await NotificationService.init(
          onNotificationTap: chats.add,
          onUpdateTap: () => updateTaps++,
        ),
        isNull,
      );
      expect(updateTaps, 1);
      expect(chats, isEmpty);

      await NotificationService.showUpdateNotification(
        title: 'Update available',
        body: 'Huginn 1.2.0 is available.',
      );
      final show =
          calls.singleWhere((call) => call.method == 'show').arguments as Map;
      expect(show['payload'], NotificationService.appUpdatePayload);
      expect(show['id'], lessThan(0));
      expect(show['title'], 'Update available');
      final details = show['platformSpecifics'] as Map;
      expect(details['presentBanner'], isTrue);
      expect(details['presentList'], isTrue);

      for (final payload in [
        NotificationService.appUpdatePayload,
        'alice:key',
      ]) {
        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('didReceiveNotificationResponse', {
              'notificationId': -1000,
              'notificationResponseType': 0,
              'payload': payload,
            }),
          ),
          (_) {},
        );
      }
      expect(updateTaps, 2);
      expect(chats, ['alice:key']);
      await NotificationService.init(
        onNotificationTap: chats.add,
        onUpdateTap: () => updateTaps++,
      );
      expect(
        updateTaps,
        2,
        reason: 'Cold-launch payload is consumed only once',
      );
      permitted = false;
      await expectLater(
        NotificationService.showMessageNotification(
          chatId: 'alice:key',
          peerName: 'Alice',
          text: 'Blocked',
        ),
        throwsStateError,
      );
      expect(calls.where((call) => call.method == 'show'), hasLength(1));
      for (final granted in [true, false, true]) {
        permitted = granted;
        await NotificationService.init(
          onNotificationTap: chats.add,
          onUpdateTap: () => updateTaps++,
        );
        expect(NotificationService.notificationsEnabled, granted);
        expect(NotificationService.needsPermission, !granted);
      }
      expect(calls.where((c) => c.method == 'initialize'), hasLength(1));
      expect(updateTaps, 2);
    },
    skip: !Platform.isMacOS,
  );
}
