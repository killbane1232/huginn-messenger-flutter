import 'dart:io';

import 'config.dart';

enum RnsInterfaceMode {
  auto,
  tcp,
  autoAndTcp,
  publicNode,
  autoAndPublic;

  bool get usesAuto =>
      this == auto || this == autoAndTcp || this == autoAndPublic;
  bool get usesPublic => this == publicNode || this == autoAndPublic;
  bool get usesTcp => this != auto;
  String get label => localizedLabel((en, ru) => en);
  String localizedLabel(String Function(String, String) t) => switch (this) {
    auto => t(
      'AutoInterface (local network)',
      'AutoInterface (локальная сеть)',
    ),
    tcp => t('TCP node', 'Узел TCP'),
    autoAndTcp => 'AutoInterface + TCP',
    publicNode => t('Internet (automatic node)', 'Интернет (автовыбор узла)'),
    autoAndPublic => t(
      'AutoInterface + Internet (automatic)',
      'AutoInterface + интернет (авто)',
    ),
  };
}

/// Interfaces join Reticulum; the destination identifies Muninn within it.
class RnsSettings {
  const RnsSettings({
    required this.destination,
    this.host = '',
    this.mode = RnsInterfaceMode.auto,
    this.port = 4242,
    this.nodeName = '',
    this.nodeLatencyMs,
  });

  final String nodeName;
  final int? nodeLatencyMs;
  final RnsInterfaceMode mode;
  bool get usesPublic => mode.usesPublic;
  final String destination;
  bool get usesAuto => mode.usesAuto;
  bool get usesTcp => mode.usesTcp;
  final String host;
  final int port;

  String get address => AppConfig.normalizeMuninnAddr(destination);

  String? get validationError => localizedValidationError((en, ru) => en);
  String? localizedValidationError(String Function(String, String) t) {
    if (!address.startsWith('rns://') ||
        !AppConfig.isValidMuninnAddr(address)) {
      return t(
        'Enter rns:// followed by the 32 hexadecimal characters from Muninn.',
        'После rns:// введите 32 шестнадцатеричных символа адреса Muninn.',
      );
    }
    if (!usesTcp || usesPublic && host.isEmpty) return null;
    final value = host.trim();
    final ip = InternetAddress.tryParse(value);
    final hostname = RegExp(
      r'^(?=.{1,253}$)[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?$',
    );
    if (value.isEmpty || (ip == null && !hostname.hasMatch(value))) {
      return t(
        'Enter the TCP node hostname or IP address, without a URL or port.',
        'Введите имя или IP-адрес TCP-узла без схемы URL и порта.',
      );
    }
    if (port < 1 || port > 65535) {
      return t(
        'TCP port must be between 1 and 65535.',
        'Задайте порт TCP от 1 до 65535.',
      );
    }
    return null;
  }

  factory RnsSettings.fromJson(Map<String, dynamic> json) => RnsSettings(
    destination: json['destination'] as String,
    host: json['host'] as String? ?? '',
    port: json['port'] as int? ?? 4242,
    nodeName: json['node_name'] as String? ?? '',
    nodeLatencyMs: json['node_latency_ms'] as int?,
    // Existing installs used TCP only. Preserve that working connection.
    mode: json['mode'] == null
        ? RnsInterfaceMode.tcp
        : RnsInterfaceMode.values.byName(json['mode'] as String),
  );

  Map<String, dynamic> toJson() => {
    'node_name': nodeName,
    'node_latency_ms': nodeLatencyMs,
    'mode': mode.name,
    'destination': address,
    'host': host.trim(),
    'port': port,
  };

  RnsSettings withNode({
    required String host,
    required int port,
    required String name,
    required int latencyMs,
  }) => RnsSettings(
    destination: address,
    mode: mode,
    host: host,
    port: port,
    nodeName: name,
    nodeLatencyMs: latencyMs,
  );

  String toReticulumConfig() {
    if (usesTcp && host.isEmpty) {
      throw const FormatException('Select a public node before starting RNS');
    }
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
