import 'dart:io';

/// Only endpoint fields are imported. Directory-provided config is never run.
class RnsPublicNode {
  const RnsPublicNode({
    required this.name,
    required this.host,
    required this.port,
  });
  final String name;
  final String host;
  final int port;
  String get key => '$host:$port';

  static RnsPublicNode? fromDirectory(Map<String, dynamic> row) {
    if (row['status'] != 'online' ||
        row['network'] != 'clearnet' ||
        !['tcp', 'backbone'].contains(row['type']) ||
        row['transportEnabled'] == false ||
        (row['networkId'] != null && row['networkId'] != '')) {
      return null;
    }
    final host =
        (row['host'] ?? row['address'])
            ?.toString()
            .trim()
            .toLowerCase()
            .replaceFirst(RegExp(r'\.$'), '') ??
        '';
    final port = int.tryParse('${row['port']}');
    final name = row['name']?.toString() ?? host;
    final config = row['config']?.toString() ?? '';
    if (!validHost(host) || port == null || port < 1 || port > 65535) {
      return null;
    }
    // RMAP explicitly excludes non-reference implementations. Do not retry it
    // via an alias or the directory's discovered-transport entry.
    if (host == 'rmap.world' ||
        host.endsWith('.rmap.world') ||
        name.toLowerCase().contains('rmap') ||
        row['transportId'] == '682e34edf6dd0daa867831ebc9b4e204') {
      return null;
    }
    if (RegExp(
      r'^\s*(network_name|passphrase|ifac_netname|ifac_netkey)\s*=\s*\S',
      multiLine: true,
      caseSensitive: false,
    ).hasMatch(config)) {
      return null;
    }
    final ip = InternetAddress.tryParse(host);
    if (ip != null && !isPublicAddress(ip)) return null;
    final cleanName = name.replaceAll(RegExp(r'[\x00-\x1f]'), '');
    return RnsPublicNode(
      name: cleanName.substring(0, cleanName.length.clamp(0, 100)),
      host: host,
      port: port,
    );
  }

  static bool validHost(String host) {
    if (host.isEmpty || host.length > 253 || host.contains('%')) return false;
    if (InternetAddress.tryParse(host) != null) return true;
    if (!RegExp(
      r'^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$',
      caseSensitive: false,
    ).hasMatch(host)) {
      return false;
    }
    return !['.onion', '.i2p', '.local', '.localhost'].any(host.endsWith) &&
        host != 'localhost';
  }

  static bool isPublicAddress(InternetAddress address) {
    final b = address.rawAddress;
    if (address.type == InternetAddressType.IPv6) {
      // Global unicast only; excludes loopback, LAN, multicast, Yggdrasil,
      // IPv4-mapped addresses and the documentation prefix.
      return (b[0] & 0xe0) == 0x20 &&
          !(b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8);
    }
    if (b[0] == 0 || b[0] == 10 || b[0] == 127 || b[0] >= 224) return false;
    if (b[0] == 100 && b[1] >= 64 && b[1] <= 127) return false;
    if (b[0] == 169 && b[1] == 254) return false;
    if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return false;
    if (b[0] == 192 &&
        (b[1] == 168 || b[1] == 0 || (b[1] == 88 && b[2] == 99))) {
      return false;
    }
    if (b[0] == 198 &&
        (b[1] == 18 || b[1] == 19 || (b[1] == 51 && b[2] == 100))) {
      return false;
    }
    if (b[0] == 203 && b[1] == 0 && b[2] == 113) return false;
    return true;
  }
}

class RnsNodeProbe {
  const RnsNodeProbe(this.node, this.address, this.latency, {this.released});

  /// Completes when the preliminary probe socket has been closed.
  final Future<void>? released;
  final RnsPublicNode node;

  /// Pin the address validated by the probe rather than resolving again in Go.
  final InternetAddress address;
  final Duration latency;
}
