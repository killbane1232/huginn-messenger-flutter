import 'dart:io';

import 'config.dart';

enum RnsInterfaceMode {
  auto,
  tcp,
  autoAndTcp;

  bool get usesAuto => this != tcp;
  bool get usesTcp => this != auto;
  String get label => switch (this) {
    auto => 'AutoInterface (local network)',
    tcp => 'TCP node',
    autoAndTcp => 'AutoInterface + TCP',
  };
}

/// Interfaces join Reticulum; the destination identifies Muninn within it.
class RnsSettings {
  const RnsSettings({
    required this.destination,
    this.host = '',
    this.mode = RnsInterfaceMode.auto,
    this.port = 4242,
  });

  final RnsInterfaceMode mode;
  final String destination;
  bool get usesAuto => mode.usesAuto;
  bool get usesTcp => mode.usesTcp;
  final String host;
  final int port;

  String get address => AppConfig.normalizeMuninnAddr(destination);

  String? get validationError {
    if (!address.startsWith('rns://') ||
        !AppConfig.isValidMuninnAddr(address)) {
      return 'Enter rns:// followed by the 32 hexadecimal characters from Muninn.';
    }
    if (!usesTcp) return null;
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
    host: json['host'] as String? ?? '',
    port: json['port'] as int? ?? 4242,
    // Existing installs used TCP only. Preserve that working connection.
    mode: json['mode'] == null
        ? RnsInterfaceMode.tcp
        : RnsInterfaceMode.values.byName(json['mode'] as String),
  );

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'destination': address,
    'host': host.trim(),
    'port': port,
  };

  String toReticulumConfig() {
    final error = validationError;
    if (error != null) throw FormatException(error);
    final interfaces = StringBuffer();
    if (usesAuto) {
      interfaces.write('''  [[Huginn Auto]]
    type = AutoInterface
    enabled = Yes
    group_id = reticulum
    discovery_scope = link
    watch_interfaces = Yes
''');
    }
    if (usesTcp) {
      interfaces.write('''  [[Huginn TCP]]
    type = TCPClientInterface
    enabled = Yes
    target_host = ${host.trim()}
    target_port = $port
''');
    }
    return '''[reticulum]
  share_instance = No
  enable_transport = No
[interfaces]
$interfaces''';
  }
}
