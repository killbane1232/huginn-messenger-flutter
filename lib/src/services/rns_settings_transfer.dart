import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../models/rns_settings.dart';

/// Portable connection settings, using the same JSON as connection.json.
class RnsSettingsTransfer {
  static RnsSettings decode(String text) {
    final json = jsonDecode(text);
    if (json is! Map<String, dynamic>) {
      throw const FormatException(
        'Choose a JSON file with RNS connection settings.',
      );
    }
    final RnsSettings settings;
    try {
      settings = RnsSettings.fromJson(json);
    } on TypeError {
      throw const FormatException(
        'The RNS configuration contains invalid fields.',
      );
    } on ArgumentError {
      throw const FormatException('The RNS connection mode is not supported.');
    }
    final error = settings.validationError;
    if (error != null) throw FormatException(error);
    return settings;
  }

  static Future<RnsSettings?> importSettings() async {
    final result = await FilePicker.pickFiles(
      dialogTitle: 'Import RNS config',
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    if (result == null) return null;
    final file = result.files.single;
    final bytes = file.bytes;
    final String text;
    if (bytes != null) {
      text = utf8.decode(bytes);
    } else if (file.path != null) {
      text = await File(file.path!).readAsString();
    } else {
      throw const FormatException('The selected file could not be read.');
    }
    return decode(text);
  }

  static Future<bool> exportSettings(RnsSettings settings) async {
    final error = settings.validationError;
    if (error != null) throw FormatException(error);
    final text =
        '${const JsonEncoder.withIndent('  ').convert(settings.toJson())}\n';
    final path = await FilePicker.saveFile(
      dialogTitle: 'Export RNS config',
      fileName: 'huginn-rns-connection.json',
      type: FileType.custom,
      allowedExtensions: ['json'],
      // file_picker writes these bytes on both desktop and mobile platforms.
      bytes: Uint8List.fromList(utf8.encode(text)),
    );
    return path != null;
  }
}
