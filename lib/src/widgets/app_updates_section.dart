import 'package:flutter/material.dart';

import '../services/app_update_service.dart';

class AppUpdatesSection extends StatefulWidget {
  const AppUpdatesSection({
    super.key,
    this.service,
    this.controller,
    this.initialCheck,
    this.checkOnOpen = false,
    this.text,
  });
  final AppUpdateService? service;
  final AppUpdatesController? controller;
  final UpdateCheck? initialCheck;
  final bool checkOnOpen;
  final String Function(String en, String ru)? text;

  @override
  State<AppUpdatesSection> createState() => _AppUpdatesSectionState();
}

/// Owned by SettingsScreen so switching tabs or resizing the window does not
/// dispose the HTTP client, restart the transfer, or discard progress.
class AppUpdatesController extends ChangeNotifier {
  AppUpdatesController({AppUpdateService? service})
    : _service = service ?? AppUpdateService(),
      _ownsService = service == null;

  final bool _ownsService;
  bool _disposed = false;
  bool _opened = false;
  UpdateCheck? _initialCheck;
  final AppUpdateService _service;
  String? _version;
  UpdateAsset? _asset;
  String? _missingChecksum;
  String _status = 'Check for updates from GitHub Releases.';
  bool _busy = false;
  bool _installing = false;
  bool _error = false;
  double? _progress;

  void _open(UpdateCheck? check, bool checkOnOpen) {
    if (_opened) {
      if (!_busy && check != null && check != _initialCheck) {
        _error = false;
        _applyCheck(check);
      }
    } else if (check != null) {
      _applyCheck(check);
    } else if (checkOnOpen) {
      _check();
    } else {
      _loadVersion();
    }
    _initialCheck = check;
    _opened = true;
  }

  void _update(VoidCallback mutate) {
    if (_disposed) return;
    mutate();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_ownsService) _service.dispose();
    super.dispose();
  }

  Future<void> _loadVersion() async {
    try {
      final version = await _service.currentVersion();
      if (!_disposed) _update(() => _version = version);
    } catch (_) {
      // A manual check retries reading package information and reports errors.
    }
  }

  Future<void> _check() async {
    _update(() {
      _busy = true;
      _error = false;
      _asset = null;
      _missingChecksum = null;
      _status = 'Checking for updates…';
    });
    try {
      final check = await _service.check();
      if (_disposed) return;
      _update(() => _applyCheck(check));
    } catch (error) {
      _showError(error);
    } finally {
      if (!_disposed) _update(() => _busy = false);
    }
  }

  void _applyCheck(UpdateCheck check) {
    _version = check.currentVersion;
    _asset = null;
    _missingChecksum = null;
    if (check.release == null) {
      _status = 'No published stable releases yet.';
    } else if (!check.hasUpdate) {
      _status = 'You are using the latest version.';
    } else if (check.release!.asset != null && !check.canInstall) {
      _missingChecksum = check.release!.version;
    } else {
      _asset = check.release!.asset;
      _status = _asset == null
          ? 'Version ${check.release!.version} is available, but there is no '
                'installation package for this platform.'
          : 'Version ${check.release!.version} is available '
                '(${(_asset!.size / (1024 * 1024)).toStringAsFixed(1)} MB).';
    }
  }

  Future<void> _install() async {
    final asset = _asset;
    if (asset == null) return;
    _update(() {
      _busy = true;
      _installing = true;
      _error = false;
      _progress = 0;
      _status = 'Downloading and verifying the update…';
    });
    try {
      final opened = await _service.install(
        asset,
        onProgress: (progress) {
          if (!_disposed) _update(() => _progress = progress);
        },
      );
      if (_disposed) return;
      _update(() {
        _status = opened
            ? 'Installer opened. Complete the installation, then restart Huginn.'
            : 'Allow Huginn to install apps, then tap Install update again.';
      });
    } catch (error) {
      _showError(error);
    } finally {
      if (!_disposed) {
        _update(() {
          _busy = false;
          _installing = false;
          _progress = null;
        });
      }
    }
  }

  void _showError(Object error) {
    if (_disposed) return;
    _update(() {
      _error = true;
      _status = error is UpdateException
          ? error.message
          : 'Could not update the app. Check your connection and try again. ($error)';
    });
  }

  Future<void> _openInstallationSettings() async {
    _update(() {
      _busy = true;
      _error = false;
    });
    try {
      await _service.openInstallationSettings();
      if (_disposed) return;
      _update(() {
        _status =
            'Approve the package in Privacy & Security, then return to '
            'Huginn and tap Install update again if the installer has not opened.';
      });
    } catch (error) {
      _showError(error);
    } finally {
      if (!_disposed) _update(() => _busy = false);
    }
  }
}

class _AppUpdatesSectionState extends State<AppUpdatesSection> {
  late AppUpdatesController state;

  void _attachController() {
    state = widget.controller ?? AppUpdatesController(service: widget.service);
    state._open(widget.initialCheck, widget.checkOnOpen);
  }

  @override
  void initState() {
    super.initState();
    _attachController();
  }

  @override
  void didUpdateWidget(AppUpdatesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller ||
        widget.service != oldWidget.service) {
      if (oldWidget.controller == null) state.dispose();
      _attachController();
    } else if (widget.initialCheck != oldWidget.initialCheck) {
      state._open(widget.initialCheck, widget.checkOnOpen);
    }
  }

  @override
  void dispose() {
    if (widget.controller == null) state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) => _buildContent(context),
  );

  Widget _buildContent(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final missing = state._missingChecksum;
    final t = widget.text ?? (String en, String ru) => en;
    final canOpenInstallationSettings =
        state._asset != null &&
        state._service.canOpenInstallationSettings(state._asset!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.system_update, size: 18, color: colors.primary),
            const SizedBox(width: 6),
            Text(
              'App updates',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: colors.primary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text('Current version: ${state._version ?? 'unavailable'}'),
        const SizedBox(height: 4),
        Text(
          missing == null
              ? state._status
              : t(
                  'Version $missing has no valid SHA-256 checksum. Check again later.',
                  'Для версии $missing нет корректной контрольной суммы SHA-256. Проверьте обновления позже.',
                ),
          style: TextStyle(color: state._error ? colors.error : null),
        ),
        if (!state._service.supportsInstallation) ...[
          const SizedBox(height: 4),
          const Text(
            'Installing GitHub packages is not supported on this platform.',
          ),
        ],
        if (state._busy) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: state._installing ? state._progress : null,
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: state._busy ? null : state._check,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Check for updates'),
            ),
            FilledButton.icon(
              onPressed:
                  state._busy ||
                      state._asset == null ||
                      !state._service.supportsInstallation
                  ? null
                  : state._install,
              icon: const Icon(Icons.download, size: 18),
              label: Text(
                state._installing
                    ? 'Downloading ${((state._progress ?? 0) * 100).round()}%'
                    : 'Install update',
              ),
            ),
            if (canOpenInstallationSettings)
              OutlinedButton.icon(
                onPressed: state._busy ? null : state._openInstallationSettings,
                icon: const Icon(Icons.admin_panel_settings_outlined, size: 18),
                label: const Text('Allow installation…'),
              ),
          ],
        ),
        if (canOpenInstallationSettings) ...[
          const SizedBox(height: 8),
          Text(
            'If macOS blocked "${state._asset!.name}", open Privacy & Security, '
            'scroll to Security and choose Open Anyway for this package. '
            'If it is not listed, tap Install update to try opening it again.',
          ),
        ],
      ],
    );
  }
}
