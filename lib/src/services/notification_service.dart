import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/services.dart';
import 'macos_notification_service.dart';

class NotificationService {
  static const appUpdatePayload = 'huginn://settings/updates';
  // Message IDs are nonnegative string hashes; updates use a separate stable ID.
  static const _updateNotificationId = -1000;
  static const _notificationIcon = 'ic_notification';
  static const _fallbackNotificationIcon = 'ic_launcher_background';
  static const _messagesChannel = AndroidNotificationChannel(
    'huginn_messages',
    'Messages',
    description: 'New message notifications',
    importance: Importance.high,
  );
  static const _updatesChannel = AndroidNotificationChannel(
    'huginn_updates',
    'App updates',
    description: 'New Huginn versions',
    importance: Importance.high,
  );

  static FlutterLocalNotificationsPlugin? _androidPlugin;
  static MacOSNotificationService? _macOSNotifications;
  static LinuxFlutterLocalNotificationsPlugin? _linuxPlugin;
  static bool _initialized = false;
  static Future<String?>? _initialization;
  static bool _notificationsEnabled = false;
  static String _activeNotificationIcon = _notificationIcon;

  static bool supportsMessages(TargetPlatform platform) =>
      platform == TargetPlatform.android ||
      platform == TargetPlatform.macOS ||
      platform == TargetPlatform.linux;

  static bool get notificationsEnabled =>
      _initialized &&
      supportsMessages(defaultTargetPlatform) &&
      (_macOSNotifications?.notificationsEnabled ?? _notificationsEnabled);

  static bool get needsPermission =>
      _initialized &&
      (Platform.isAndroid || Platform.isMacOS) &&
      !notificationsEnabled;

  static Future<String?> init({
    required void Function(String chatId) onNotificationTap,
    required void Function() onUpdateTap,
    bool requestPermission = true,
  }) async {
    final pending = _initialization;
    if (pending != null) {
      await pending;
      return null;
    }
    if (_initialized) {
      if (Platform.isAndroid && requestPermission) {
        await _refreshAndroidPermission();
      } else if (Platform.isMacOS) {
        await _macOSNotifications!.refreshPermissions();
      }
      return null;
    }
    final initialization = _initialize(
      onNotificationTap: onNotificationTap,
      onUpdateTap: onUpdateTap,
      requestPermission: requestPermission,
    );
    _initialization = initialization;
    try {
      return await initialization;
    } finally {
      _initialization = null;
    }
  }

  static Future<String?> _initialize({
    required void Function(String) onNotificationTap,
    required void Function() onUpdateTap,
    required bool requestPermission,
  }) async {
    void routeTap(String payload) {
      if (payload == appUpdatePayload) {
        onUpdateTap();
      } else {
        onNotificationTap(payload);
      }
    }

    String? launchPayload;
    try {
      if (Platform.isAndroid) {
        launchPayload = await _initAndroid(routeTap, requestPermission);
      } else if (Platform.isMacOS) {
        _macOSNotifications = MacOSNotificationService();
        launchPayload = await _macOSNotifications!.init(
          onNotificationTap: routeTap,
        );
      } else if (Platform.isLinux) {
        _linuxPlugin = LinuxFlutterLocalNotificationsPlugin();
        final ready = await _linuxPlugin!.initialize(
          settings: const LinuxInitializationSettings(
            defaultActionName: 'Open Huginn',
          ),
          onDidReceiveNotificationResponse: (response) {
            final payload = response.payload?.trim();
            if (payload != null && payload.isNotEmpty) routeTap(payload);
          },
        );
        if (ready != true) throw StateError('Linux notifications unavailable');
        _notificationsEnabled = true;
      }
    } catch (_) {
      _initialized = false;
      _macOSNotifications = null;
      _linuxPlugin = null;
      rethrow;
    }
    _initialized = true;
    if (launchPayload == appUpdatePayload) {
      onUpdateTap();
      return null;
    }
    return launchPayload;
  }

  static Future<void> openMacOSSettings() async {
    await _macOSNotifications?.openSettings();
  }

  static Future<String?> _initAndroid(
    void Function(String chatId) onNotificationTap,
    bool requestPermission,
  ) async {
    _androidPlugin = FlutterLocalNotificationsPlugin();
    try {
      await _initializeAndroidPlugin(_notificationIcon, onNotificationTap);
    } on PlatformException catch (error) {
      if (error.code != 'invalid_icon') rethrow;
      _activeNotificationIcon = _fallbackNotificationIcon;
      await _initializeAndroidPlugin(
        _fallbackNotificationIcon,
        onNotificationTap,
      );
    }

    final android = _androidPlugin!
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      await android.createNotificationChannel(_messagesChannel);
      await android.createNotificationChannel(_updatesChannel);
      var enabled = await android.areNotificationsEnabled() ?? false;
      if (!enabled && requestPermission) {
        enabled = await android.requestNotificationsPermission() ?? false;
      }

      final channels = await android.getNotificationChannels() ?? [];
      final messageChannels = channels.where(
        (channel) => channel.id == _messagesChannel.id,
      );
      final channelEnabled =
          messageChannels.isEmpty ||
          messageChannels.first.importance != Importance.none;
      _notificationsEnabled = enabled && channelEnabled;
    }

    final launchDetails = await _androidPlugin!
        .getNotificationAppLaunchDetails();
    if (launchDetails?.didNotificationLaunchApp ?? false) {
      final chatId = launchDetails?.notificationResponse?.payload?.trim();
      if (chatId != null && chatId.isNotEmpty) return chatId;
    }
    return null;
  }

  static Future<void> _refreshAndroidPermission() async {
    final android = _androidPlugin
        ?.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android == null) return;
    var enabled = await android.areNotificationsEnabled() ?? false;
    if (!enabled) {
      enabled = await android.requestNotificationsPermission() ?? false;
    }
    final channels = await android.getNotificationChannels() ?? [];
    _notificationsEnabled =
        enabled &&
        !channels.any(
          (c) => c.id == 'huginn_messages' && c.importance == Importance.none,
        );
  }

  static Future<void> _initializeAndroidPlugin(
    String icon,
    void Function(String chatId) onNotificationTap,
  ) async {
    final settings = InitializationSettings(
      android: AndroidInitializationSettings(icon),
    );
    await _androidPlugin!.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (response) {
        final chatId = response.payload?.trim();
        if (chatId != null && chatId.isNotEmpty) {
          onNotificationTap(chatId);
        }
      },
    );
  }

  static Future<void> showMessageNotification({
    required String chatId,
    required String peerName,
    required String text,
  }) async {
    if (!notificationsEnabled) throw StateError('Notifications unavailable');
    if (Platform.isAndroid) {
      await _showAndroid(chatId, peerName, text);
    } else if (Platform.isMacOS) {
      final shown = await _macOSNotifications!.showMessage(
        chatId: chatId,
        peerName: peerName,
        text: text,
      );
      if (!shown) {
        // A revocation racing dispatch must leave the message in the inbox.
        throw StateError('Notification permission revoked');
      }
    } else if (Platform.isLinux) {
      if (_linuxPlugin == null) {
        throw StateError('Linux notifications are not initialized');
      }
      await _linuxPlugin!.show(
        id: chatId.hashCode & 0x7fffffff,
        title: peerName,
        body: text,
        payload: chatId,
      );
    } else {
      throw UnsupportedError('Notifications unavailable on this platform');
    }
  }

  static Future<void> showUpdateNotification({
    required String title,
    required String body,
  }) async {
    if (!_initialized) throw StateError('Notifications are not initialized');
    if (Platform.isAndroid) {
      await _androidPlugin!.show(
        id: _updateNotificationId,
        title: title,
        body: body,
        payload: appUpdatePayload,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _updatesChannel.id,
            _updatesChannel.name,
            channelDescription: _updatesChannel.description,
            importance: Importance.high,
            priority: Priority.high,
            icon: _activeNotificationIcon,
          ),
        ),
      );
    } else if (Platform.isMacOS) {
      await _macOSNotifications!.showUpdate(
        id: _updateNotificationId,
        title: title,
        body: body,
        payload: appUpdatePayload,
      );
    } else if (Platform.isLinux) {
      await _linuxPlugin!.show(
        id: _updateNotificationId,
        title: title,
        body: body,
        payload: appUpdatePayload,
        notificationDetails: const LinuxNotificationDetails(
          defaultActionName: 'Open updates',
        ),
      );
    }
  }

  static Future<void> _showAndroid(
    String chatId,
    String peerName,
    String text,
  ) async {
    if (_androidPlugin == null) {
      throw StateError('Android notifications are not initialized');
    }
    final androidDetails = AndroidNotificationDetails(
      'huginn_messages',
      'Messages',
      channelDescription: 'New message notifications',
      importance: Importance.high,
      priority: Priority.high,
      icon: _activeNotificationIcon,
    );
    await _androidPlugin!.show(
      id: chatId.hashCode,
      title: peerName,
      body: text,
      notificationDetails: NotificationDetails(android: androidDetails),
      payload: chatId,
    );
  }

  static Future<void> dismissChatNotifications(String chatId) async {
    if (Platform.isAndroid) {
      await _androidPlugin?.cancel(id: chatId.hashCode);
    } else if (Platform.isMacOS) {
      await _macOSNotifications?.dismissChat(chatId);
    } else if (Platform.isLinux) {
      await _linuxPlugin?.cancel(id: chatId.hashCode & 0x7fffffff);
    }
  }
}
