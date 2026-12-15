import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class MacOSNotificationService {
  final _plugin = MacOSFlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _notificationsEnabled = false;

  bool get notificationsEnabled => _notificationsEnabled;

  Future<void> refreshPermissions() async {
    try {
      _notificationsEnabled =
          (await _plugin.checkPermissions())?.isEnabled ?? false;
    } catch (_) {
      _notificationsEnabled = false;
      rethrow;
    }
  }

  Future<String?> init({
    required void Function(String chatId) onNotificationTap,
  }) async {
    await _plugin.initialize(
      settings: const DarwinInitializationSettings(
        requestAlertPermission: false,
        requestSoundPermission: false,
        requestBadgePermission: false,
        defaultPresentBadge: false,
      ),
      onDidReceiveNotificationResponse: (response) {
        final chatId = response.payload?.trim();
        if (chatId != null && chatId.isNotEmpty) onNotificationTap(chatId);
      },
    );
    _ready = true;
    await refreshPermissions();
    if (!_notificationsEnabled) {
      _notificationsEnabled =
          await _plugin.requestPermissions(alert: true, sound: true) ?? false;
    }

    final launchDetails = await _plugin.getNotificationAppLaunchDetails();
    if (launchDetails?.didNotificationLaunchApp ?? false) {
      final chatId = launchDetails?.notificationResponse?.payload?.trim();
      if (chatId != null && chatId.isNotEmpty) return chatId;
    }
    return null;
  }

  Future<bool> showMessage({
    required String chatId,
    required String peerName,
    required String text,
  }) => _show(
    id: chatId.hashCode & 0x7fffffff,
    title: peerName,
    body: text,
    payload: chatId,
  );

  Future<bool> showUpdate({
    required int id,
    required String title,
    required String body,
    required String payload,
  }) => _show(id: id, title: title, body: body, payload: payload);

  Future<bool> _show({
    required int id,
    required String title,
    required String body,
    required String payload,
  }) async {
    if (!_ready) return false;
    // Reflect changes made in System Settings without restarting the app.
    await refreshPermissions();
    if (!_notificationsEnabled) return false;

    await _plugin.show(
      id: id,
      title: title,
      body: body,
      payload: payload,
      notificationDetails: DarwinNotificationDetails(
        presentAlert: true,
        presentBanner: true,
        presentList: true,
        presentSound: true,
        presentBadge: false,
        threadIdentifier: payload,
      ),
    );
    return true;
  }

  Future<bool?> openSettings() => _plugin.openAppNotificationSettings();

  Future<void> dismissChat(String chatId) async {
    if (!_ready) return;
    final ids = <int>{chatId.hashCode & 0x7fffffff};
    // Match persisted notifications too, even if their IDs predate this launch.
    for (final notification in await _plugin.getActiveNotifications()) {
      if (notification.payload == chatId && notification.id != null) {
        ids.add(notification.id!);
      }
    }
    for (final id in ids) {
      await _plugin.cancel(id: id);
    }
  }
}
