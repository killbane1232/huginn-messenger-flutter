import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/rns_settings.dart';

class RnsSettingsStore {
  RnsSettingsStore(this.directory);
  final Directory directory;

  static Future<RnsSettingsStore> open() async => RnsSettingsStore(
    Directory('${(await getApplicationSupportDirectory()).path}/rns'),
  );

  String get configPath => '${directory.path}/config';
  File get _settings => File('${directory.path}/connection.json');

  Future<RnsSettings?> load() async {
    if (!await _settings.exists()) return null;
    final settings = RnsSettings.fromJson(
      jsonDecode(await _settings.readAsString()) as Map<String, dynamic>,
    );
    if (settings.validationError != null) {
      throw const FormatException('Invalid saved RNS connection');
    }
    return settings;
  }

  /// Call only after shutting down the old native core.
  Future<void> save(RnsSettings settings) async {
    await writeConfig(settings);
    await saveConnection(settings);
  }

  /// A candidate can be tried without replacing the last working connection.
  Future<void> writeConfig(RnsSettings settings) async {
    final config = settings.toReticulumConfig();
    await directory.create(recursive: true);
    await _replace(File(configPath), config);
  }

  Future<void> saveConnection(RnsSettings settings) async {
    await directory.create(recursive: true);
    await _replace(_settings, jsonEncode(settings.toJson()));
  }

  Future<void> clearConnection() async {
    if (await _settings.exists()) await _settings.delete();
  }

  Future<void> _replace(File file, String text) async {
    final pending = File('${file.path}.tmp');
    await pending.writeAsString(text, flush: true);
    await pending.rename(file.path);
  }
}
