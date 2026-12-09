import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/peer_link.dart';
import '../services/appearance_settings.dart';
import '../services/peer_qr_code.dart';
import '../services/platform_service.dart';

class SharePeerDialog extends StatefulWidget {
  final PeerLink link;
  final AppearanceSettings settings;

  const SharePeerDialog({
    super.key,
    required this.link,
    required this.settings,
  });

  @override
  State<SharePeerDialog> createState() => _SharePeerDialogState();
}

class _SharePeerDialogState extends State<SharePeerDialog> {
  bool _showQr = false;
  bool _saving = false;
  String? _notice;
  String _t(String en, String ru) => widget.settings.text(en, ru);

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.link.url));
      if (mounted) {
        setState(() => _notice = _t('Link copied', 'Ссылка скопирована'));
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _notice = _t(
            'Could not copy the link',
            'Не удалось скопировать ссылку',
          ),
        );
      }
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _notice = null;
    });
    try {
      final png = await PeerQrCode.png(widget.link);
      await PlatformService.saveQrCodeToDownloads(png);
      if (mounted) {
        setState(
          () => _notice = _t(
            'QR code saved to Downloads/Huginn',
            'QR-код сохранён в Загрузки/Huginn',
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _notice = _t(
            'Could not save the QR code. Check access to Downloads and try again.',
            'Не удалось сохранить QR-код. Проверьте доступ к загрузкам и попробуйте снова.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_t('Share peer', 'Поделиться пиром')),
    content: SizedBox(
      width: 360,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _t(
                'Send this link in a Huginn chat to let others message you.',
                'Отправьте эту ссылку в чате Huginn, чтобы вам могли написать.',
              ),
            ),
            const SizedBox(height: 12),
            SelectableText(widget.link.url),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _copy,
              icon: const Icon(Icons.copy),
              label: Text(_t('Copy link', 'Скопировать ссылку')),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(_t('Show QR code?', 'Показать QR-код?')),
              value: _showQr,
              onChanged: (value) => setState(() => _showQr = value),
            ),
            if (_showQr) ...[
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: QrImageView(
                    data: widget.link.url,
                    padding: const EdgeInsets.all(24),
                    backgroundColor: Colors.white,
                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                    semanticsLabel: _t(
                      'Peer link QR code',
                      'QR-код ссылки на пир',
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.download),
                label: Text(
                  _saving
                      ? _t('Saving…', 'Сохранение…')
                      : _t('Save to Downloads', 'Сохранить в загрузки'),
                ),
              ),
            ],
            if (_notice != null) ...[
              const SizedBox(height: 12),
              Text(_notice!, semanticsLabel: _notice),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(_t('Close', 'Закрыть')),
      ),
    ],
  );
}
