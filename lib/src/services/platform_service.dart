import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'notification_service.dart';
import '../models/message_markdown.dart';

/// The network callback is owned by this Flutter engine. The foreground
/// service can stop independently, even while the callback remains installed.
class AndroidBackgroundService {
  AndroidBackgroundService({bool? isAndroid})
    : _isAndroid = isAndroid ?? Platform.isAndroid;

  final bool _isAndroid;
  bool _listening = false;
  static const _timeout = Duration(seconds: 8);
  static const _androidChannel = MethodChannel(
    'com.example.huginn_messenger/background',
  );

  Future<bool> hasActivity() async {
    if (!_isAndroid) return true;
    try {
      return await _androidChannel
              .invokeMethod<bool>('hasActivity')
              .timeout(_timeout) ??
          false;
    } catch (_) {
      // Initialize without a permission prompt until an Activity is available.
      return false;
    }
  }

  Future<void> ensureStarted(void Function() onNetworkChanged) async {
    if (!_isAndroid) return;
    try {
      if (!_listening) {
        _androidChannel.setMethodCallHandler((call) async {
          if (call.method == 'networkChanged') onNetworkChanged();
        });
        _listening = true;
      }
      // MessengerRuntime checks BackgroundService.running on each request.
      // Retry on every resume, including after a denied background start.
      await _androidChannel
          .invokeMethod<bool>('startService')
          .timeout(_timeout);
    } catch (_) {
      // Foreground messaging and network callbacks remain available.
    }
  }

  Future<void> dispose() async {
    if (!_listening) return;
    _androidChannel.setMethodCallHandler(null);
    _listening = false;
    try {
      await _androidChannel.invokeMethod('stopService');
    } catch (_) {}
  }
}

class PlatformService {
  static const _platformChannel = MethodChannel(
    'com.example.huginn_messenger/platform',
  );

  static Future<void> openNotificationSettings() async {
    if (Platform.isMacOS) {
      await NotificationService.openMacOSSettings();
      return;
    }
    if (!Platform.isAndroid) return;
    try {
      await _platformChannel.invokeMethod('openNotificationSettings');
    } catch (_) {}
  }

  static Future<void> showMainWindow() async {
    if (!Platform.isMacOS && !Platform.isLinux) return;
    try {
      await _platformChannel.invokeMethod('showWindow');
    } catch (_) {}
  }

  static Future<bool> openFile(String path) async {
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        final result = await _platformChannel.invokeMethod<bool>('openFile', {
          'path': path,
        });
        return result ?? false;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [
          path,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [path], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [
          path,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  static bool get supportsFileExport => Platform.isAndroid || Platform.isIOS;

  /// Cancelled document pickers return null and leave the original in place.
  static Future<bool> exportFile(String path, String name) async {
    final destination = await _platformChannel.invokeMethod<String>(
      'exportFile',
      {'path': path, 'name': name},
    );
    return destination != null && destination.isNotEmpty;
  }

  static Future<String> saveQrCodeToDownloads(Uint8List png) async {
    final name = 'huginn-peer-${DateTime.now().microsecondsSinceEpoch}.png';
    if (Platform.isAndroid) {
      final location = await _platformChannel.invokeMethod<String>(
        'saveQrCodeToDownloads',
        {'name': name, 'bytes': png},
      );
      if (location == null || location.isEmpty) {
        throw StateError('Could not save the QR code');
      }
      return location;
    }
    final downloads = await getDownloadsDirectory();
    if (downloads == null) throw StateError('Downloads folder is unavailable');
    final folder = Directory('${downloads.path}/Huginn');
    await folder.create(recursive: true);
    final file = File('${folder.path}/$name');
    await file.writeAsBytes(png, flush: true);
    return file.path;
  }

  static Future<bool> openUrl(String url) async {
    if (!MessageMarkdown.isSafeLink(url)) return false;
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        return await _platformChannel.invokeMethod<bool>('openUrl', {
              'url': url,
            }) ??
            false;
      }
      final command = Platform.isMacOS
          ? 'open'
          : Platform.isWindows
          ? 'explorer.exe'
          : 'xdg-open';
      final result = await Process.run(command, [url]);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Opens an OS installer; false means Android needs install-source permission.
  static Future<bool> installUpdate(String path) async {
    if (Platform.isAndroid || Platform.isMacOS) {
      final opened = await _platformChannel.invokeMethod<bool>(
        'installUpdate',
        {'path': path},
      );
      if (opened == null) throw StateError('The installer did not respond.');
      return opened;
    }
    if (Platform.isLinux) {
      final result = await Process.run('xdg-open', [path]);
      if (result.exitCode != 0) {
        throw StateError(
          'Could not open the package installer. Install the downloaded package '
          'with your package manager: $path. ${result.stderr}',
        );
      }
      return true;
    }
    throw UnsupportedError('No package installer for this platform.');
  }

  /// Opens macOS settings; only the user can approve a blocked package there.
  static Future<void> openUpdateSecuritySettings() async {
    if (!Platform.isMacOS) {
      throw UnsupportedError('Update security settings require macOS.');
    }
    final opened = await _platformChannel.invokeMethod<bool>(
      'openUpdateSecuritySettings',
    );
    if (opened != true) throw StateError('Could not open security settings.');
  }
}
