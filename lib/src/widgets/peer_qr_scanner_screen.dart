import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../models/peer_link.dart';
import '../services/appearance_settings.dart';

class PeerQrScannerScreen extends StatefulWidget {
  final AppearanceSettings settings;

  const PeerQrScannerScreen({super.key, required this.settings});

  @override
  State<PeerQrScannerScreen> createState() => _PeerQrScannerScreenState();
}

class _PeerQrScannerScreenState extends State<PeerQrScannerScreen>
    with WidgetsBindingObserver {
  late final MobileScannerController? _controller = _supported
      ? MobileScannerController(formats: const [BarcodeFormat.qrCode])
      : null;
  Future<void> _cameraChanges = Future<void>.value();
  bool _resultReturned = false;
  bool _invalidCode = false;
  String _t(String en, String ru) => widget.settings.text(en, ru);

  bool get _supported => switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.macOS => true,
    _ => false,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> _setCameraActive(bool active) {
    _cameraChanges = _cameraChanges.then((_) async {
      final controller = _controller;
      if (!mounted || controller == null) return;
      try {
        if (active && !_resultReturned) {
          if (!controller.value.isStarting) await controller.start();
        } else {
          await controller.stop();
        }
      } on MobileScannerException {
        // Camera setup errors are rendered by MobileScanner's errorBuilder.
      }
    });
    return _cameraChanges;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_resultReturned || _controller?.value.hasCameraPermission != true) {
      return;
    }
    unawaited(_setCameraActive(state == AppLifecycleState.resumed));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_controller?.dispose());
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (!mounted || _resultReturned) return;
    var hasValue = false;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue?.trim();
      if (value == null || value.isEmpty) continue;
      hasValue = true;
      if (barcode.format != BarcodeFormat.qrCode) continue;
      final link = PeerLink.tryParse(value);
      if (link == null) continue;
      _resultReturned = true;
      await _setCameraActive(false);
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
        Navigator.of(context).pop(link);
      }
      return;
    }
    if (hasValue && !_invalidCode) setState(() => _invalidCode = true);
  }

  Widget _notice(String message) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Text(message, textAlign: TextAlign.center),
    ),
  );

  Widget _cameraError(
    BuildContext context,
    MobileScannerException error,
  ) => _notice(switch (error.errorCode) {
    MobileScannerErrorCode.permissionDenied => _t(
      'Camera access is denied. Allow it in your app settings, then reopen the scanner.',
      'Нет доступа к камере. Разрешите его в настройках приложения и откройте сканер снова.',
    ),
    MobileScannerErrorCode.unsupported => _t(
      'No camera is available for scanning. You can paste a peer link into search.',
      'Камера для сканирования недоступна. Можно вставить ссылку на пир в поиск.',
    ),
    _ => _t(
      'Could not open the camera. Close the scanner and try again.',
      'Не удалось открыть камеру. Закройте сканер и попробуйте снова.',
    ),
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_t('Scan QR', 'Сканировать QR'))),
    body: SafeArea(
      top: false,
      child: !_supported
          ? _notice(
              _t(
                'Camera scanning is available on Android, iOS and macOS. You can paste a peer link into search.',
                'Сканирование камерой доступно на Android, iOS и macOS. Можно вставить ссылку на пир в поиск.',
              ),
            )
          : MobileScanner(
              controller: _controller,
              onDetect: _onDetect,
              errorBuilder: _cameraError,
              onDetectError: (_, _) {
                if (mounted && !_resultReturned && !_invalidCode) {
                  setState(() => _invalidCode = true);
                }
              },
              overlayBuilder: (context, constraints) => IgnorePointer(
                child: Stack(
                  children: [
                    Center(
                      child: FractionallySizedBox(
                        widthFactor: 0.7,
                        heightFactor: 0.55,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.white, width: 3),
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                      ),
                    ),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        color: Colors.black87,
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            _invalidCode
                                ? _t(
                                    'This is not a Huginn peer link. Scan a QR code from Share peer.',
                                    'Это не ссылка на пир Huginn. Отсканируйте QR-код из «Поделиться пиром».',
                                  )
                                : _t(
                                    'Point the camera at a Huginn peer QR code',
                                    'Наведите камеру на QR-код пира Huginn',
                                  ),
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    ),
  );
}
