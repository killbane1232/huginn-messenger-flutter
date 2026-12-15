enum DownloadStatus {
  downloading,
  verifying,
  cancelled,
  deleted,
  unavailable,
  ready,
  original,
  failed,
  expired;

  static DownloadStatus parse(Object? value) =>
      values.where((status) => status.name == value).firstOrNull ?? unavailable;
  bool get active => this == downloading || this == verifying;
}

class StoredFile {
  const StoredFile({
    required this.fileId,
    required this.filename,
    required this.chunkCount,
    required this.chunkBytes,
    required this.localPath,
    required this.downloadBytes,
    this.status = DownloadStatus.unavailable,
    this.canDelete = false,
    this.canRetry = false,
    this.referenced = true,
    this.receivedChunks = 0,
    this.totalChunks = 0,
  });
  final DownloadStatus status;
  final bool referenced;
  final bool canDelete;
  final bool canRetry;
  final int receivedChunks;
  final int totalChunks;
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
    status: DownloadStatus.parse(json['status']),
    canDelete: json['can_delete'] == true,
    canRetry: json['can_retry'] == true,
    referenced: json['referenced'] != false,
    receivedChunks: json['received_chunks'] as int? ?? 0,
    totalChunks: json['total_chunks'] as int? ?? 0,
  );
}
