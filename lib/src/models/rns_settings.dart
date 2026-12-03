import 'dart:io';

import 'config.dart';

/// The TCP interface joins Reticulum; the destination identifies Muninn within it.
class RnsSettings {
  const RnsSettings({
    required this.destination,
    required this.host,
    this.port = 4242,
  });

  final String destination;
  final String host;
  final int port;

  String get address => AppConfig.normalizeMuninnAddr(destination);

  String? get validationError {
    if (!address.startsWith('rns://') ||
        !AppConfig.isValidMuninnAddr(address)) {
      return 'Enter rns:// followed by the 32 hexadecimal characters from Muninn.';
    }
    final value = host.trim();
    final ip = InternetAddress.tryParse(value);
    final hostname = RegExp(
      r'^(?=.{1,253}$)[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?$',
    );
    if (value.isEmpty || (ip == null && !hostname.hasMatch(value))) {
      return 'Enter the TCP node hostname or IP address, without a URL or port.';
    }
    if (port < 1 || port > 65535) {
      return 'TCP port must be between 1 and 65535.';
    }
    return null;
  }

  factory RnsSettings.fromJson(Map<String, dynamic> json) => RnsSettings(
    destination: json['destination'] as String,
    host: json['host'] as String,
    port: json['port'] as int,
  );

  Map<String, dynamic> toJson() => {
    'destination': address,
    'host': host.trim(),
    'port': port,
  };

  String toReticulumConfig() {
    final error = validationError;
    if (error != null) throw FormatException(error);
    return '''[reticulum]
  share_instance = No
  enable_transport = No
[interfaces]
  [[Huginn TCP]]
    type = TCPClientInterface
    enabled = Yes
    target_host = ${host.trim()}
    target_port = $port
''';
  }
}
