import 'package:flutter/material.dart';

import '../services/account_login.dart';
import '../services/appearance_settings.dart';
import '../services/messenger_service.dart';

extension AccountLabels on AppearanceSettings {
  String? accountLoginError(String input) => switch (loginError(input)) {
    LoginError.empty => text('Enter a login', 'Введите логин'),
    LoginError.uuid => text(
      'Login cannot be a UUID',
      'Логин не может быть UUID',
    ),
    null => null,
  };

  String get accountReconnect => text(
    'Your account was restored. Reconnect to load your chats.',
    'Аккаунт восстановлен. Подключитесь снова, чтобы загрузить чаты.',
  );
}

Future<AccountTransferResult?> showAccountTransfer(
  BuildContext context,
  MessengerService service, {
  String? scannedKey,
}) => showDialog<AccountTransferResult>(
  context: context,
  barrierDismissible: false,
  builder: (_) =>
      _AccountTransferDialog(service: service, scannedKey: scannedKey),
);

class _AccountTransferDialog extends StatefulWidget {
  const _AccountTransferDialog({required this.service, this.scannedKey});
  final MessengerService service;
  final String? scannedKey;

  @override
  State<_AccountTransferDialog> createState() => _AccountTransferDialogState();
}

class _AccountTransferDialogState extends State<_AccountTransferDialog> {
  late final _key = TextEditingController(text: widget.scannedKey);
  bool _busy = false;
  bool _imported = false;
  String? _error;

  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (!_imported && _key.text.trim().isEmpty) {
      setState(() => _error = _t('Enter the key', 'Введите ключ'));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    final service = widget.service;
    var result = AccountTransferResult.failed;
    try {
      if (_imported) {
        if (service.isReady || await service.recoverRnsConnection()) {
          result = AccountTransferResult.restored;
        }
      } else {
        result = await service.applyReloginSignature(_key.text.trim());
      }
    } catch (_) {
      // Never expose a key, a native response or the peer address.
    }
    if (!mounted) return;
    if (result == AccountTransferResult.restored) {
      _key.clear();
      Navigator.of(context).pop(result);
      return;
    }
    setState(() {
      _busy = false;
      if (result == AccountTransferResult.reconnect) {
        _key.clear();
        _imported = true;
      } else {
        _error = _imported
            ? _t(
                'Could not reconnect. Try again.',
                'Не удалось подключиться. Повторите попытку.',
              )
            : _t(
                'Could not restore the account. Check the key and keep both devices online.',
                'Не удалось восстановить аккаунт. Проверьте ключ и подключение обоих устройств.',
              );
      }
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    // The core can commit before the response returns. Dismissing a pending
    // request would leave the user unsure which account is active.
    canPop: !_busy && !_imported,
    child: AlertDialog(
      scrollable: true,
      title: Text(_t('Restore account', 'Восстановить аккаунт')),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_busy) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 16),
              Semantics(
                liveRegion: true,
                child: Text(
                  _imported
                      ? _t('Reconnecting…', 'Подключение…')
                      : _t(
                          'Restoring your account… Keep both devices online. Waiting for the other device can take up to two minutes.',
                          'Восстанавливаем аккаунт… Оставьте оба устройства в сети. Ожидание ответа может занять до двух минут.',
                        ),
                ),
              ),
            ] else if (_imported)
              Text(widget.service.appearanceSettings.accountReconnect)
            else ...[
              Text(
                _t(
                  'Use the key from Settings → Profile on your other device. This replaces the active account on this device.',
                  'Используйте ключ из раздела «Настройки → Профиль» на другом устройстве. Активный аккаунт на этом устройстве сменится.',
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _key,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                enableIMEPersonalizedLearning: false,
                keyboardType: TextInputType.visiblePassword,
                decoration: InputDecoration(
                  labelText: _t('Relogin key', 'Ключ для входа'),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => _submit(),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: _busy
          ? null
          : [
              TextButton(
                onPressed: () => Navigator.pop(
                  context,
                  _imported ? AccountTransferResult.reconnect : null,
                ),
                child: Text(
                  _imported ? _t('Close', 'Закрыть') : _t('Cancel', 'Отмена'),
                ),
              ),
              FilledButton(
                onPressed: _submit,
                child: Text(
                  _imported
                      ? _t('Reconnect', 'Подключиться')
                      : _t('Apply', 'Применить'),
                ),
              ),
            ],
    ),
  );
}
