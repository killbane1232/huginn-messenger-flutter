import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_update_service.dart';

/// Checks on launch/open and every 24 hours while the process is running.
class AppUpdateMonitor extends ChangeNotifier {
  AppUpdateMonitor({AppUpdateService? service})
    : _service = service ?? AppUpdateService(),
      _ownsService = service == null;

  static const interval = Duration(days: 1);
  final AppUpdateService _service;
  final bool _ownsService;
  Timer? _timer;
  Future<void>? _checking;
  bool _started = false;
  bool _disposed = false;
  UpdateCheck? latestCheck;
  int completedChecks = 0;
  bool openSettingsRequested = false;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    unawaited(check());
  }

  Future<void> check() {
    if (_disposed) return Future.value();
    return _checking ??= _runCheck();
  }

  Future<void> _runCheck() async {
    _timer?.cancel();
    try {
      final result = await _service.check();
      if (_disposed) return;
      latestCheck = result;
      completedChecks++;
      notifyListeners();
    } catch (error) {
      // Automatic checks must not interrupt messaging when offline. The manual
      // check in Settings still reports the error and allows an immediate retry.
      debugPrint('Automatic update check failed: $error');
    } finally {
      _checking = null;
      if (!_disposed) {
        _timer = Timer(interval, () => unawaited(check()));
      }
    }
  }

  void requestOpenSettings() {
    if (_disposed) return;
    openSettingsRequested = true;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    if (_ownsService) _service.dispose();
    super.dispose();
  }
}
