import 'dart:convert';

/// An app-only address identifying a login and its public signing key.
/// Device IDs and relogin credentials must never be used here.
class PeerLink {
  final String peerKey;
  final String login;

  const PeerLink._(this.peerKey, this.login);

  static PeerLink? fromPeerKey(String? key) {
    if (key == null || key.length > 1024) return null;
    final separator = key.indexOf(':');
    if (separator <= 0) return null;
    final login = key.substring(0, separator);
    if (login.trim() != login || RegExp(r'[\x00-\x1f\x7f]').hasMatch(login)) {
      return null;
    }
    final signature = key.substring(separator + 1);
    try {
      final bytes = base64.decode(signature);
      if (bytes.length != 32 || base64.encode(bytes) != signature) return null;
    } on FormatException {
      return null;
    }
    return PeerLink._(key, login);
  }

  static PeerLink? tryParse(String value) {
    if (value.length > 4096) return null;
    try {
      final uri = Uri.tryParse(value);
      if (uri == null ||
          uri.scheme != 'huginn' ||
          uri.host != 'peer' ||
          uri.userInfo.isNotEmpty ||
          uri.hasPort ||
          uri.hasQuery ||
          uri.hasFragment ||
          uri.pathSegments.length != 1) {
        return null;
      }
      return fromPeerKey(uri.pathSegments.single);
    } on FormatException {
      return null;
    }
  }

  String get url => 'huginn://peer/${Uri.encodeComponent(peerKey)}';
  String get signatureKey => peerKey.substring(login.length + 1);
}
