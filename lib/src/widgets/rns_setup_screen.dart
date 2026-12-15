import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import '../models/rns_settings.dart';
import '../services/rns_search_cancellation.dart';
import '../services/rns_settings_transfer.dart';

class RnsSetupScreen extends StatefulWidget {
  const RnsSetupScreen({
    super.key,
    this.initial,
    this.initialError,
    this.text,
    this.initialNotice,
    required this.onConnect,
    this.progress,
    this.onCancel,
  });
  final ValueListenable<String>? progress;
  final VoidCallback? onCancel;
  final RnsSettings? initial;
  final String? initialError;
  final String Function(String, String)? text;
  final String? initialNotice;
  final Future<void> Function(RnsSettings) onConnect;

  @override
  State<RnsSetupScreen> createState() => _RnsSetupScreenState();
}

class _RnsSetupScreenState extends State<RnsSetupScreen> {
  String _t(String en, String ru) => widget.text?.call(en, ru) ?? en;
  late final _destination = TextEditingController(
    text: widget.initial?.address ?? 'rns://',
  );
  late final _host = TextEditingController(text: widget.initial?.host ?? '');
  late final _port = TextEditingController(
    text: '${widget.initial?.port ?? 4242}',
  );
  late String? _error = widget.initialError;
  String? _notice;
  bool _busy = false;
  bool _transferring = false;
  bool get _locked => _busy || _transferring;
  bool _cancelling = false;
  late RnsInterfaceMode _mode = widget.initial?.mode ?? RnsInterfaceMode.auto;
  late RnsSettings? _loadedSettings = widget.initial;

  @override
  void dispose() {
    _destination.dispose();
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  RnsSettings _settingsFromForm() {
    final cachedNode = _mode.usesPublic && _mode == _loadedSettings?.mode
        ? _loadedSettings
        : null;
    return RnsSettings(
      mode: _mode,
      destination: _destination.text.trim(),
      host: _mode.usesPublic ? cachedNode?.host ?? '' : _host.text.trim(),
      nodeName: cachedNode?.nodeName ?? '',
      nodeLatencyMs: cachedNode?.nodeLatencyMs,
      port: _mode.usesPublic
          ? cachedNode?.port ?? 4242
          : int.tryParse(_port.text.trim()) ?? 0,
    );
  }

  Future<void> _importConfig() async {
    setState(() {
      _transferring = true;
      _notice = null;
    });
    try {
      final settings = await RnsSettingsTransfer.importSettings();
      if (!mounted || settings == null) return;
      setState(() {
        _loadedSettings = settings;
        _destination.text = settings.address;
        _host.text = settings.host;
        _port.text = '${settings.port}';
        _mode = settings.mode;
        _error = null;
        _notice = _t(
          'RNS config imported. Review the settings and press Connect.',
          'Настройки RNS импортированы. Проверьте их и нажмите «Подключиться».',
        );
      });
    } on FormatException catch (error) {
      if (mounted) {
        setState(
          () => _error = _t(
            'Import failed. ${error.message}',
            'Не удалось импортировать настройки. Проверьте содержимое файла.',
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = _t(
            'Could not import the RNS config. Try selecting the file again.',
            'Не удалось импортировать настройки RNS. Попробуйте выбрать файл ещё раз.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _transferring = false);
    }
  }

  Future<void> _exportConfig() async {
    final settings = _settingsFromForm();
    setState(() {
      _notice = null;
      _error = settings.localizedValidationError(_t);
    });
    if (_error != null) return;
    setState(() => _transferring = true);
    try {
      final saved = await RnsSettingsTransfer.exportSettings(settings);
      if (mounted && saved) {
        setState(
          () => _notice = _t(
            'RNS config exported.',
            'Настройки RNS экспортированы.',
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = _t(
            'Could not export the RNS config. Try saving the file again.',
            'Не удалось экспортировать настройки RNS. Попробуйте сохранить файл ещё раз.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _transferring = false);
    }
  }

  Future<void> _connect() async {
    final settings = _settingsFromForm();
    setState(() => _error = settings.localizedValidationError(_t));
    if (_error != null) return;
    setState(() => _busy = true);
    try {
      await widget.onConnect(settings);
    } on RnsSearchCancelled {
      if (mounted) {
        setState(
          () => _error = _t(
            'Connection search cancelled.',
            'Поиск подключения отменён.',
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = _t(
            'Connection failed. Check the RNS destination and selected network connection, then retry.\n$error',
            'Не удалось подключиться. Проверьте адрес RNS и выбранную сеть, затем повторите попытку.',
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _cancelling = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_locked,
    child: Scaffold(
      appBar: AppBar(title: const Text('Huginn Messenger')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(24),
            children: [
              Text(
                _t('Connect to Reticulum', 'Подключение к Reticulum'),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 12),
              Text(
                widget.initialNotice ??
                    _t(
                      'Enter the RNS destination of Muninn and choose how to join Reticulum.',
                      'Введите RNS-адрес Muninn и выберите способ подключения к Reticulum.',
                    ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _locked ? null : _importConfig,
                    icon: const Icon(Icons.file_upload_outlined),
                    label: Text(_t('Import config', 'Импорт настроек')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _locked ? null : _exportConfig,
                    icon: const Icon(Icons.file_download_outlined),
                    label: Text(_t('Export config', 'Экспорт настроек')),
                  ),
                ],
              ),
              if (_notice != null) ...[
                const SizedBox(height: 12),
                Text(_notice!),
              ],
              const SizedBox(height: 24),
              TextField(
                controller: _destination,
                enabled: !_locked,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: _t('Muninn destination', 'Адрес Muninn'),
                  hintText: 'rns://0123456789abcdef0123456789abcdef',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<RnsInterfaceMode>(
                key: ValueKey(_mode),
                initialValue: _mode,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: _t('Connection', 'Подключение'),
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final mode in RnsInterfaceMode.values)
                    DropdownMenuItem(
                      value: mode,
                      child: Text(mode.localizedLabel(_t)),
                    ),
                ],
                onChanged: _locked
                    ? null
                    : (value) => setState(() {
                        _mode = value!;
                        _error = null;
                      }),
              ),
              if (_mode.usesAuto) ...[
                const SizedBox(height: 12),
                Text(
                  _t(
                    'Discovers Reticulum nodes on the same Wi-Fi or Ethernet network. No IP address is needed. Allow local network access when prompted.',
                    'Узлы Reticulum в той же сети Wi-Fi или Ethernet определяются автоматически. IP-адрес не нужен. При запросе разрешите доступ к локальной сети.',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _t(
                    'If Muninn also runs on this computer with AutoInterface, use TCP in this app and AutoInterface on the other device.',
                    'Если на этом компьютере уже запущен Muninn с AutoInterface, используйте здесь TCP, а на другом устройстве — AutoInterface.',
                  ),
                ),
              ],
              if (_mode.usesPublic) ...[
                const SizedBox(height: 12),
                Text(
                  _t(
                    'Measures TCP connection time for all suitable nodes from directory.rns.recipes, then checks Muninn through reachable nodes from fastest to slowest.',
                    'Измеряем время TCP-подключения к узлам из directory.rns.recipes, затем проверяем доступность Muninn, начиная с самых быстрых узлов.',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _t(
                    'Muninn must also be reachable in the wider RNS network. A public node does not replace your Muninn server.',
                    'Muninn должен быть доступен в общей сети RNS. Публичный узел не заменяет ваш сервер Muninn.',
                  ),
                ),
                if (_loadedSettings?.mode == _mode &&
                    _loadedSettings!.host.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _t(
                        'Last selected: ${_loadedSettings!.nodeName} · ${_loadedSettings!.host}:${_loadedSettings!.port}',
                        'Предыдущий узел · ${_loadedSettings!.nodeName} · ${_loadedSettings!.host}:${_loadedSettings!.port}',
                      ),
                    ),
                  ),
              ],
              if (_mode.usesTcp && !_mode.usesPublic) ...[
                const SizedBox(height: 16),
                TextField(
                  controller: _host,
                  enabled: !_locked,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: _t('TCP node host', 'Имя или IP-адрес TCP-узла'),
                    hintText: '192.168.1.10',
                    helperText: _t(
                      'On Android, use the Mac’s LAN IP. Emulator: 10.0.2.2.',
                      'На Android укажите локальный IP-адрес Mac. Для эмулятора используйте 10.0.2.2.',
                    ),
                    helperMaxLines: 2,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _port,
                  enabled: !_locked,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: _t('TCP node port', 'Порт TCP-узла'),
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 16),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _locked ? null : _connect,
                child: Text(
                  _busy
                      ? _t('Connecting…', 'Подключение…')
                      : _t('Connect', 'Подключиться'),
                ),
              ),
              if (_busy) ...[
                if (widget.onCancel != null)
                  TextButton(
                    onPressed: _cancelling
                        ? null
                        : () {
                            setState(() => _cancelling = true);
                            widget.onCancel!();
                          },
                    child: Text(
                      _cancelling
                          ? _t('Cancelling…', 'Отмена…')
                          : _t('Cancel search', 'Отменить поиск'),
                    ),
                  ),
                const SizedBox(height: 16),
                const LinearProgressIndicator(),
                const SizedBox(height: 8),
                if (widget.progress != null)
                  ValueListenableBuilder<String>(
                    valueListenable: widget.progress!,
                    builder: (_, value, _) => Text(value),
                  )
                else
                  Text(
                    _mode.usesPublic
                        ? _t(
                            'Checks every suitable public node until Muninn is reached. You can cancel the search.',
                            'Проверяем публичные узлы, пока не найдём Muninn. Поиск можно отменить.',
                          )
                        : _t(
                            'Discovering the route can take up to a minute.',
                            'Поиск маршрута может занять до минуты.',
                          ),
                  ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
