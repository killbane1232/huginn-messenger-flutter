import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'messenger_service.dart';
import 'notification_service.dart';
import '../models/message_markdown.dart';

class PlatformService {
  static const _androidChannel = MethodChannel(
    'com.example.huginn_messenger/background',
  );
  static const _platformChannel = MethodChannel(
    'com.example.huginn_messenger/platform',
  );
  static bool _initialized = false;

  static Future<bool> hasActivity() async {
    if (!Platform.isAndroid) return true;
    return await _androidChannel.invokeMethod<bool>('hasActivity') ?? false;
  }

  static Future<void> init(MessengerService service) async {
    if (_initialized) return;
    _initialized = true;

    if (Platform.isAndroid) {
      _androidChannel.setMethodCallHandler((call) async {
        if (call.method == "networkChanged") service.wakeConnections();
      });
      await _startAndroidService();
      if (await hasActivity() && !await hasAllFilesAccess()) {
        await requestAllFilesAccess();
      }
      await _setupAndroidDownloads(service);
    }
  }

  static Future<void> dispose() async {
    if (!_initialized) return;
    if (Platform.isAndroid) {
      await _stopAndroidService();
    }
    _initialized = false;
  }

  static Future<void> resume() async {
    if (_initialized && Platform.isAndroid) {
      // Android may have stopped the service while the Flutter engine survived.
      await _startAndroidService();
    }
  }

  static Future<void> _startAndroidService() async {
    await _androidChannel.invokeMethod('startService');
  }

  static Future<void> _stopAndroidService() async {
    try {
      await _androidChannel.invokeMethod('stopService');
    } catch (_) {}
  }

  static Future<void> _setupAndroidDownloads(MessengerService service) async {
    try {
      final dir = await _platformChannel.invokeMethod<String>(
        'getDownloadsDir',
      );
      if (dir != null && dir.isNotEmpty) {
        service.setDownloadsDir(dir);
      }
    } catch (_) {}
  }

  static Future<bool> hasAllFilesAccess() async {
    if (!Platform.isAndroid) return true;
    try {
      final result = await _platformChannel.invokeMethod<bool>(
        'hasAllFilesAccess',
      );
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> requestAllFilesAccess() async {
    if (!Platform.isAndroid) return;
    try {
      await _platformChannel.invokeMethod('requestAllFilesAccess');
    } catch (_) {}
  }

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
      if (Platform.isAndroid) {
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
