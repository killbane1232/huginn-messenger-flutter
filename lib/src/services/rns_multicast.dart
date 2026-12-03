import 'dart:io';
import 'package:flutter/services.dart';

/// Android filters Wi-Fi multicast unless the active RNS core holds this lock.
class RnsMulticast {
  static const _channel = MethodChannel(
    'com.example.huginn_messenger/platform',
  );

  static Future<void> setEnabled(bool enabled) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod<bool>('setRnsMulticastEnabled', {
      'enabled': enabled,
    });
  }
}
