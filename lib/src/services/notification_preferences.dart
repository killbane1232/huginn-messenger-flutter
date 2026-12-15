import 'frontend_database.dart';

/// Lock-screen privacy is a device preference shared by all accounts.
class NotificationPreferences {
  NotificationPreferences(this.database);

  final FrontendDatabase database;
  static const _scope = 'device_settings';
  static const _key = 'notification_previews';
  Future<bool>? _loading;
  bool _showPreviews = false;
  bool get showPreviews => _showPreviews;

  Future<bool> load() => _loading ??= _load();

  Future<bool> _load() async {
    try {
      final values = await database.readCache(_scope);
      _showPreviews = switch (values[_key]) {
        null || 'true' => true,
        _ => false,
      };
      return true;
    } catch (_) {
      // While the saved choice is unknown only show a generic notification.
      _loading = null;
      return false;
    }
  }

  Future<void> setShowPreviews(bool enabled) async {
    if (!await load()) throw StateError('Notification settings unavailable');
    final previous = _showPreviews;
    if (!enabled) _showPreviews = false;
    try {
      await database.writeCache(_scope, {_key: enabled.toString()});
      _showPreviews = enabled;
    } catch (_) {
      _showPreviews = previous;
      rethrow;
    }
  }
}
