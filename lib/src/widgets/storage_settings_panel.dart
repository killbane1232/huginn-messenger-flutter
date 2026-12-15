import 'package:flutter/material.dart';

import '../models/file_storage.dart';
import '../services/messenger_service.dart';
import 'downloads_screen.dart';
import '../models/chat_message.dart';
import 'attachment_details.dart';

class StorageSettingsPanel extends StatelessWidget {
  const StorageSettingsPanel({super.key, required this.service});
  final MessengerService service;

  @override
  Widget build(BuildContext context) {
    final t = service.appearanceSettings.text;
    return Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.view_in_ar_outlined),
          title: Text(t('File chunks', 'Чанки файлов')),
          subtitle: Text(
            t(
              'New file chunks expire after 365 days, including in Saved Messages. You can clear them sooner.',
              'Новые чанки файлов хранятся 365 дней, в том числе в «Избранном». Их можно удалить раньше.',
            ),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => FileStorageScreen(service: service, chunks: true),
            ),
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.download_done_outlined),
          title: Text(t('Downloaded files', 'Загруженные файлы')),
          subtitle: Text(
            t(
              'Delete downloaded copies from this device.',
              'Удаление скачанных копий с этого устройства.',
            ),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) =>
                  FileStorageScreen(service: service, chunks: false),
            ),
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.downloading_outlined),
          title: Text(t('Active downloads', 'Текущие загрузки')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => DownloadsScreen(service: service),
            ),
          ),
        ),
      ],
    );
  }
}

class FileStorageScreen extends StatefulWidget {
  const FileStorageScreen({
    super.key,
    required this.service,
    required this.chunks,
    this.detachedOnly = false,
  });
  final MessengerService service;
  final bool chunks;
  final bool detachedOnly;

  @override
  State<FileStorageScreen> createState() => _FileStorageScreenState();
}

class _FileStorageScreenState extends State<FileStorageScreen> {
  List<StoredFile>? _files;
  final _selected = <String>{};
  bool _busy = false;
  bool _failed = false;
  int _request = 0;
  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  bool _selectable(StoredFile item) => widget.chunks || item.canDelete;

  Future<void> _refresh() async {
    final request = ++_request;
    try {
      final files = await widget.service.getPersonalFileStorage();
      if (!mounted || request != _request) return;
      setState(() {
        _files = files
            .where(
              (f) =>
                  (!widget.detachedOnly || !f.referenced) &&
                  (widget.chunks ? f.chunkCount > 0 : f.localPath.isNotEmpty),
            )
            .toList();
        _selected.retainAll(_files!.where(_selectable).map((f) => f.fileId));
        _failed = false;
      });
    } catch (_) {
      if (mounted && request == _request) setState(() => _failed = true);
    }
  }

  static String _bytes(int count) {
    if (count < 1024) return '$count B';
    if (count < 1024 * 1024) return '${(count / 1024).toStringAsFixed(1)} KB';
    if (count < 1024 * 1024 * 1024) {
      return '${(count / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(count / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  Future<void> _delete() async {
    final ids = _selected.toList();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(
          widget.chunks
              ? _t(
                  'Delete chunks for ${ids.length} files?',
                  'Удалить чанки файлов: ${ids.length}?',
                )
              : _t(
                  'Delete ${ids.length} downloaded files?',
                  'Удалить загруженные файлы: ${ids.length}?',
                ),
        ),
        content: Text(
          widget.chunks
              ? _t(
                  'Only the selected files’ chunks on this device will be removed. Unfinished downloads will stop, and these chunks will no longer be available for delivery. Downloaded files and chat history are kept.',
                  'Будут удалены только локальные чанки выбранных файлов. Незавершённые загрузки остановятся, а эти чанки больше не будут доступны для доставки. Скачанные файлы и история чатов сохранятся.',
                )
              : _t(
                  'The selected downloaded copies will be deleted from this device. They will not be downloaded again automatically. Chat history and original files you sent are kept.',
                  'Выбранные скачанные копии будут удалены с устройства и не будут скачаны повторно автоматически. История чатов и оригиналы отправленных файлов сохранятся.',
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_t('Cancel', 'Отмена')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(_t('Delete', 'Удалить')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      if (widget.chunks) {
        await widget.service.clearPersonalFileChunks(ids);
      } else {
        await widget.service.deletePersonalDownloads(ids);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t('Selected files cleared', 'Выбранные файлы очищены'),
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                'Could not delete all selected files. Refresh and try again.',
                'Не удалось удалить все выбранные файлы. Обновите список и повторите попытку.',
              ),
            ),
          ),
        );
      }
    } finally {
      await _refresh();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final files = _files;
    final selectable = files?.where(_selectable).toList() ?? [];
    final selectedBytes =
        files
            ?.where((f) => _selected.contains(f.fileId))
            .fold<int>(
              0,
              (total, f) =>
                  total + (widget.chunks ? f.chunkBytes : f.downloadBytes),
            ) ??
        0;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.detachedOnly
              ? _t('Files from deleted chats', 'Файлы удалённых чатов')
              : widget.chunks
              ? _t('File chunks', 'Чанки файлов')
              : _t('Downloaded files', 'Загруженные файлы'),
        ),
        actions: [
          IconButton(
            tooltip: _t('Refresh', 'Обновить'),
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy || _selected.isEmpty || _failed ? null : _delete,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.delete_outline),
              label: Text(
                _busy
                    ? _t('Deleting…', 'Удаление…')
                    : '${_t('Delete selected', 'Удалить выбранное')} (${_selected.length}) · ${_bytes(selectedBytes)}',
              ),
            ),
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (widget.chunks)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _t(
                    'Only files you sent or received are listed. When chunks expire, your chat history, original files and downloaded copies are kept.',
                    'Здесь только отправленные и полученные вами файлы. Когда срок хранения чанков истечёт, история чатов, оригиналы и скачанные копии сохранятся.',
                  ),
                ),
              ),
            if (_failed)
              MaterialBanner(
                content: Text(
                  _t(
                    'Could not load files.',
                    'Не удалось загрузить список файлов.',
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: _busy ? null : _refresh,
                    child: Text(_t('Retry', 'Повторить')),
                  ),
                ],
              ),
            if (selectable.isNotEmpty)
              CheckboxListTile(
                title: Text(_t('Select all', 'Выбрать все')),
                value: _selected.length == selectable.length,
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _selected.clear();
                        if (value == true) {
                          _selected.addAll(selectable.map((f) => f.fileId));
                        }
                      }),
              ),
            Expanded(
              child: files == null
                  ? Center(
                      child: _failed
                          ? const Icon(Icons.error_outline)
                          : const CircularProgressIndicator(),
                    )
                  : files.isEmpty
                  ? Center(
                      child: Text(
                        _t('No files to clear', 'Нет файлов для очистки'),
                      ),
                    )
                  : ListView.builder(
                      itemCount: files.length,
                      itemBuilder: (context, index) {
                        final file = files[index];
                        final details = IconButton(
                          tooltip: _t('File details', 'Сведения о файле'),
                          icon: const Icon(Icons.more_vert),
                          onPressed: _busy
                              ? null
                              : () => showAttachmentDetails(
                                  context,
                                  widget.service,
                                  FileMeta(
                                    fileId: file.fileId,
                                    filename: file.displayName,
                                    filePath: file.localPath,
                                  ),
                                ),
                        );
                        final subtitle = Text(
                          [
                            if (widget.chunks)
                              '${file.chunkCount} ${_t('chunks', 'чанков')} · ${_bytes(file.chunkBytes)}'
                            else
                              _bytes(file.downloadBytes),
                            if (!file.referenced && !widget.detachedOnly)
                              _t('Deleted chat', 'Чат удалён'),
                            if (!_selectable(file))
                              _t('Protected copy', 'Защищённая копия'),
                          ].join(' · '),
                        );
                        if (!_selectable(file)) {
                          return ListTile(
                            key: ValueKey(file.fileId),
                            title: Text(file.displayName),
                            subtitle: subtitle,
                            trailing: details,
                          );
                        }
                        return CheckboxListTile(
                          key: ValueKey(file.fileId),
                          value: _selected.contains(file.fileId),
                          title: Text(file.displayName),
                          subtitle: subtitle,
                          secondary: widget.chunks
                              ? const Icon(Icons.insert_drive_file_outlined)
                              : details,
                          onChanged: _busy
                              ? null
                              : (value) => setState(() {
                                  if (value == true) {
                                    _selected.add(file.fileId);
                                  } else {
                                    _selected.remove(file.fileId);
                                  }
                                }),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
