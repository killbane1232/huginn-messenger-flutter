import 'frontend_database.dart';

enum AccountTransferResult { failed, restored, reconnect }

enum LoginError { empty, uuid }

final _uuidLogin = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

LoginError? loginError(String? input) {
  final value = input?.trim() ?? '';
  if (value.isEmpty) return LoginError.empty;
  return _uuidLogin.hasMatch(value) ? LoginError.uuid : null;
}

/// Older clients used a temporary UUID until setup. Keep the decision per
/// identity so a transferred account with a legacy UUID need not be renamed.
class AccountSetup {
  AccountSetup(this.database);
  final FrontendDatabase database;
  bool? _complete;

  bool needsLogin(String? login) => !(_complete ?? (loginError(login) == null));

  Future<void> open(
    String scope,
    String? login, {
    bool imported = false,
  }) async {
    final key = 'account-setup:$scope';
    _complete = imported || loginError(login) == null;
    try {
      final saved = await database.readCacheEntry(key, 'complete');
      if (!imported && (saved == '1' || saved == '0')) {
        _complete = saved == '1';
        return;
      }
      if (saved != '1') {
        await database.writeCache(key, {'complete': _complete! ? '1' : '0'});
      }
    } catch (_) {
      // A local preference failure cannot undo an imported account.
    }
  }
}
