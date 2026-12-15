import '../models/chat_message.dart';
import '../models/send_result.dart';
import 'messenger_service.dart';

/// One outgoing message per file. Keep its assigned ID across retries so a
/// failed delivery is retried in place instead of creating another message.
class AttachmentTransfer {
  AttachmentTransfer(this.file, this.text, {this.replyTo, this.retryId});
  final FileMeta file;
  final String text;
  final String? replyTo;
  String? retryId;
  SendResult? result;
  bool unavailable = false;
  bool get queued => result?.queued == true;
  bool get persisted => queued || retryId != null;
  String get name => file.filename.isEmpty ? file.fileId : file.filename;

  Future<void> prepare(MessengerService service, String target) async {
    if (queued) return;
    unavailable = false;
    try {
      final id = retryId;
      if (id != null) {
        result = await service.retryAttachment(id);
      } else {
        final generation = service.runtimeGeneration;
        final path = file.fileId.isEmpty
            ? file.filePath
            : await service.localFilePath(file);
        if (path == null || path.isEmpty) {
          unavailable = true;
          result = const SendResult.rejected('File unavailable');
          return;
        }
        if (service.runtimeGeneration != generation) {
          result = const SendResult.rejected('Connection changed');
          return;
        }
        result = await service.sendAttachment(
          target,
          text,
          path,
          replyToMessageId: replyTo,
        );
        if (result!.status == SendStatus.savedForRetry &&
            result!.messageId.isNotEmpty) {
          retryId = result!.messageId;
        }
      }
    } catch (_) {
      result = const SendResult.rejected('Could not prepare file');
    }
  }
}

class AttachmentBatch {
  AttachmentBatch(this.items);
  final List<AttachmentTransfer> items;
  bool stopping = false;
  int index = 0;
  bool get done => items.every((entry) => entry.queued);
  int get queuedCount => items.where((entry) => entry.queued).length;
  int get savedCount =>
      items.where((entry) => entry.persisted && !entry.queued).length;

  Future<void> run(
    MessengerService service,
    String target,
    void Function() onProgress,
  ) async {
    stopping = false;
    final generation = service.runtimeGeneration;
    for (var i = 0; i < items.length; i++) {
      if (stopping || generation != service.runtimeGeneration) break;
      final item = items[i];
      if (item.queued) continue;
      index = i;
      onProgress();
      await item.prepare(service, target);
    }
  }
}
