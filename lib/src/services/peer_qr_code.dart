import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:qr_flutter/qr_flutter.dart';

import '../models/peer_link.dart';

class PeerQrCode {
  /// Integer-sized modules and a four-module white quiet zone keep the exported
  /// image readable, regardless of the app theme or display scaling.
  static Future<Uint8List> png(PeerLink link) async {
    final code = QrCode.fromData(
      data: link.url,
      errorCorrectLevel: QrErrorCorrectLevel.M,
    );
    const moduleSize = 12.0;
    const margin = 4 * moduleSize;
    final codeSize = code.moduleCount * moduleSize;
    final size = (codeSize + 2 * margin).toInt();
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
    canvas.translate(margin, margin);
    QrPainter.withQr(
      qr: code,
      gapless: true,
    ).paint(canvas, ui.Size.square(codeSize));
    final picture = recorder.endRecording();
    final image = await picture.toImage(size, size);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('Could not encode the QR code');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
      picture.dispose();
    }
  }
}
