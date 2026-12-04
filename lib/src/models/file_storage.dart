class StoredFile {
  const StoredFile({
    required this.fileId,
    required this.filename,
    required this.chunkCount,
    required this.chunkBytes,
    required this.localPath,
    required this.downloadBytes,
  });
  final String fileId;
  final String filename;
  final int chunkCount;
  final int chunkBytes;
  final String localPath;
  final int downloadBytes;
  String get displayName => filename.isEmpty ? fileId : filename;

  factory StoredFile.fromJson(Map<String, dynamic> json) => StoredFile(
    fileId: json['file_id'] as String,
    filename: json['filename'] as String? ?? '',
    chunkCount: json['chunk_count'] as int,
    chunkBytes: json['chunk_bytes'] as int,
    localPath: json['local_path'] as String? ?? '',
    downloadBytes: json['download_bytes'] as int? ?? 0,
  );
}
