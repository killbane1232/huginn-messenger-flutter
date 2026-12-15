import 'package:flutter/material.dart';
import '../services/attachment_batch.dart';

class AttachmentProgress extends StatelessWidget {
  const AttachmentProgress({
    super.key,
    required this.batch,
    required this.onStop,
    required this.text,
  });
  final AttachmentBatch batch;
  final VoidCallback onStop;
  final String Function(String, String) text;

  @override
  Widget build(BuildContext context) {
    final current = batch.items[batch.index];
    final total = batch.items.length;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  batch.stopping
                      ? text(
                          'Stopping after this file…',
                          'Остановка после текущего файла…',
                        )
                      : '${text("Preparing", "Подготовка")} ${batch.index + 1}/$total · ${current.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: total == 1 ? null : batch.index / total,
                ),
              ],
            ),
          ),
          if (batch.index < total - 1)
            IconButton(
              tooltip: text(
                'Stop after this file',
                'Остановить после этого файла',
              ),
              onPressed: batch.stopping ? null : onStop,
              icon: const Icon(Icons.stop_circle_outlined),
            ),
        ],
      ),
    );
  }
}

Future<bool> confirmFailedForwards(
  BuildContext context,
  String recipient,
  AttachmentBatch batch,
  String Function(String, String) t,
) async {
  String describe(AttachmentTransfer item) {
    if (item.queued) return t('Queued', 'В очереди');
    if (item.persisted) {
      return t('Saved in chat, not queued', 'Сохранено в чате, не отправлено');
    }
    if (item.unavailable) return t('File unavailable', 'Файл недоступен');
    if (item.result == null) {
      return t('Stopped before sending', 'Отменено до отправки');
    }
    return item.result!.error;
  }

  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            '$recipient · ${batch.queuedCount}/${batch.items.length} ${t("queued", "в очереди")}',
          ),
          content: SizedBox(
            width: 380,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final item in batch.items)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      item.queued
                          ? Icons.check_circle_outline
                          : Icons.error_outline,
                    ),
                    title: Text(item.name),
                    subtitle: Text(describe(item)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(t('Close', 'Закрыть')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(t('Retry unsent', 'Повторить неотправленные')),
            ),
          ],
        ),
      ) ??
      false;
}
