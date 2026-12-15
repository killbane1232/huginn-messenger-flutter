import 'dart:io';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/services/rns_settings_store.dart';

/// Real core and storage, isolated from other devices and public transport.
/// A closed loopback port keeps the fixture offline across core restarts.
class OfflineRns {
  OfflineRns._(this.settings, this.store);

  final RnsSettings settings;
  final RnsSettingsStore store;

  static Future<OfflineRns> create(Directory root) async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final settings = RnsSettings(
      destination: 'rns://0123456789abcdef0123456789abcdef',
      mode: RnsInterfaceMode.tcp,
      host: '127.0.0.1',
      port: socket.port,
    );
    await socket.close();
    final store = RnsSettingsStore(Directory('${root.path}/rns'));
    await store.save(settings);
    return OfflineRns._(settings, store);
  }

  Future<bool> start(
    MessengerService service,
    String dbPath, {
    String? username,
  }) => service.init(
    username: username,
    dbPath: dbPath,
    muninnAddr: settings.address,
    rnsConfig: store.configPath,
  );
}
