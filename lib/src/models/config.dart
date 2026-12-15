class AppConfig {
  String username;
  String muninnAddr;

  /// Delivery TTL for message chunks. The core sets file retention separately.
  String chunkTtl;
  String dbPath;
  String rnsConfig;

  AppConfig({
    this.username = '',
    this.muninnAddr = '',
    this.chunkTtl = '1w',
    this.dbPath = 'huginn.db',
    this.rnsConfig = '',
  });

  static final _destination = RegExp(
    r'^rns://[0-9a-f]{32}$',
    caseSensitive: false,
  );

  static bool isValidMuninnAddr(String value) =>
      _destination.hasMatch(value.trim());

  static String normalizeMuninnAddr(String value) => value.trim().toLowerCase();

  bool get hasRnsConnection =>
      isValidMuninnAddr(muninnAddr) && rnsConfig.trim().isNotEmpty;

  factory AppConfig.fromJson(Map<String, dynamic> json) {
    final address = json['muninn'] as String? ?? '';
    return AppConfig(
      rnsConfig: json['rns_config'] as String? ?? '',
      username: json['username'] as String? ?? '',
      muninnAddr: isValidMuninnAddr(address)
          ? normalizeMuninnAddr(address)
          : '',
      chunkTtl: json['chunk_ttl'] as String? ?? '1w',
      dbPath: json['db_path'] as String? ?? 'huginn.db',
    );
  }

  Map<String, dynamic> toJson() => {
    'rns_config': rnsConfig,
    'username': username,
    'muninn': normalizeMuninnAddr(muninnAddr),
    'chunk_ttl': chunkTtl,
  };
}
