import 'package:flutter/foundation.dart';

import 'frontend_database.dart';

/// Device-local input preferences, independent of the current account/transport.
class MessageInputSettings extends ChangeNotifier {
  MessageInputSettings(this.database);

  final FrontendDatabase database;
  static const _scope = 'device_settings';
  static const _key = 'send_on_enter';
  bool? _sendOnEnter;
  Future<void>? _loading;
  bool _disposed = false;

  static bool isMobile(TargetPlatform platform) =>
      platform == TargetPlatform.android || platform == TargetPlatform.iOS;

  bool sendOnEnter(TargetPlatform platform) =>
      _sendOnEnter ?? !isMobile(platform);

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final values = await database.readCache(_scope);
      _sendOnEnter = switch (values[_key]) {
        'true' => true,
        'false' => false,
        _ => null,
      };
      if (!_disposed) notifyListeners();
    } catch (_) {
      _loading = null;
      rethrow;
    }
  }

  Future<void> setSendOnEnter(bool value) async {
    await load();
    await database.writeCache(_scope, {_key: value.toString()});
    _sendOnEnter = value;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
