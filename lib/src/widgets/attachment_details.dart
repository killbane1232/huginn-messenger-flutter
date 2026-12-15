import 'dart:async';

import 'package:flutter/material.dart';

import '../models/chat_message.dart';
import '../models/file_storage.dart';
import '../services/messenger_service.dart';
import '../services/platform_service.dart';

Future<void> showAttachmentDetails(
  BuildContext context,
  MessengerService service,
  FileMeta file,
) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  useSafeArea: true,
  isScrollControlled: true,
  builder: (_) => _AttachmentDetails(service: service, file: file),
);

class _AttachmentDetails extends StatefulWidget {
  const _AttachmentDetails({required this.service, required this.file});
  final MessengerService service;
  final FileMeta file;

  @override
  State<_AttachmentDetails> createState() => _AttachmentDetailsState();
}

class _AttachmentDetailsState extends State<_AttachmentDetails> {
  StoredFile? _item;
  String? _path;
  String? _error;
  bool _busy = true;
  int _request = 0;
  Timer? _timer;
  late final int _generation = widget.service.runtimeGeneration;
  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    _timer?.cancel();
    final request = ++_request;
    final service = widget.service;
    final file = widget.file;
    try {
      if (_generation != service.runtimeGeneration) {
        throw StateError('Session changed');
      }
      final item = await service.storedFile(file.fileId);
      if (!mounted || request != _request) return;
      final path = item == null && file.fileId.isNotEmpty
          ? null
          : await service.localFilePath(file, stored: item);
      if (!mounted || request != _request) return;
      setState(() {
        _item = item;
        _path = path;
        _busy = false;
        _error = null;
      });
      if (item?.status.active == true) {
        _timer = Timer(const Duration(seconds: 2), _refresh);
      }
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() {
        _busy = false;
        _item = null;
        _path = null;
        _error = _t(
          'Could not check the file. Refresh to retry.',
          'Не удалось проверить файл. Обновите сведения.',
        );
      });
    }
  }

  Future<void> _changeDownload({required bool cancel}) async {
    if (_busy) return;
    _timer?.cancel();
    ++_request;
    setState(() => _busy = true);
    try {
      if (_generation != widget.service.runtimeGeneration) {
        await _refresh();
        return;
      }
      final id = widget.file.fileId;
      if (cancel) {
        await widget.service.cancelFileDownload(id);
      } else {
        await widget.service.retryFileDownload(id);
      }
      if (mounted) await _refresh();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = cancel
              ? _t(
                  'Could not cancel download.',
                  'Не удалось отменить загрузку.',
                )
              : _t(
                  'Could not restart download.',
                  'Не удалось возобновить загрузку.',
                );
        });
      }
    }
  }

  Future<void> _open({required bool export}) async {
    final path = _path;
    if (path == null || _busy) return;
    setState(() => _busy = true);
    try {
      if (_generation != widget.service.runtimeGeneration ||
          path != await widget.service.localFilePath(widget.file)) {
        if (mounted) await _refresh();
        return;
      }
      if (!mounted || _generation != widget.service.runtimeGeneration) return;
      if (export) {
        final saved = await PlatformService.exportFile(
          path,
          widget.file.filename,
        );
        if (!saved) return; // User dismissed the picker.
      } else if (!await PlatformService.openFile(path)) {
        throw StateError('No viewer');
      }
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = export
              ? _t('Could not save a copy.', 'Не удалось сохранить копию.')
              : _t(
                  'No app could open this file.',
                  'Не удалось открыть этот файл.',
                ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _status(DownloadStatus status) {
    if (_path != null) {
      return _t('Available on this device', 'Файл на устройстве');
    }
    return switch (status) {
      DownloadStatus.downloading => _t('Downloading', 'Загрузка'),
      DownloadStatus.verifying => _t('Verifying file…', 'Проверка файла…'),
      DownloadStatus.cancelled => _t('Download cancelled', 'Загрузка отменена'),
      DownloadStatus.deleted => _t(
        'Downloaded copy deleted',
        'Скачанная копия удалена',
      ),
      DownloadStatus.expired => _t('Download expired', 'Срок загрузки истёк'),
      DownloadStatus.failed => _t('Download failed', 'Ошибка загрузки'),
      _ =>
        widget.file.filePath.isNotEmpty && _item?.canRetry != true
            ? _t(
                'Original file is no longer available',
                'Исходный файл больше недоступен',
              )
            : _t('File unavailable', 'Файл недоступен'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    final total = item?.totalChunks ?? 0;
    final received = item?.receivedChunks ?? 0;
    final status = item?.status ?? DownloadStatus.unavailable;
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.file.filename.isEmpty
                        ? widget.file.fileId
                        : widget.file.filename,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: _t('Refresh', 'Обновить'),
                  onPressed: _busy ? null : _refresh,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (_busy)
              const LinearProgressIndicator()
            else ...[
              Text(_status(status)),
              if (status.active && total > 0) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(value: (received / total).clamp(0, 1)),
                Text('$received / $total ${_t("parts", "частей")}'),
              ],
              if (_error != null)
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  if (status.active)
                    OutlinedButton(
                      onPressed: () => _changeDownload(cancel: true),
                      child: Text(_t('Cancel download', 'Отменить загрузку')),
                    ),
                  if (item?.canRetry == true && _path == null)
                    FilledButton.icon(
                      onPressed: () => _changeDownload(cancel: false),
                      icon: const Icon(Icons.download),
                      label: Text(_t('Download again', 'Скачать снова')),
                    ),
                  if (_path != null) ...[
                    FilledButton(
                      onPressed: () => _open(export: false),
                      child: Text(_t('Open', 'Открыть')),
                    ),
                    if (PlatformService.supportsFileExport)
                      OutlinedButton.icon(
                        onPressed: () => _open(export: true),
                        icon: const Icon(Icons.save_alt),
                        label: Text(_t('Save a copy', 'Сохранить копию')),
                      ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
