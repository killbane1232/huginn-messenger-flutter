import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_update_monitor.dart';
import '../services/app_update_service.dart';

/// Keeps update alerts independent of the current chat or settings route.
class AppUpdateCoordinator extends StatefulWidget {
  const AppUpdateCoordinator({
    super.key,
    required this.monitor,
    required this.navigatorKey,
    required this.onOpenUpdates,
    required this.showNotification,
    required this.notificationsReady,
    required this.canPresent,
    required this.text,
    required this.child,
  });

  final AppUpdateMonitor monitor;
  final GlobalKey<NavigatorState> navigatorKey;
  final Future<void> Function(UpdateCheck?) onOpenUpdates;
  final Future<void> Function(UpdateCheck) showNotification;
  final bool notificationsReady;
  final bool canPresent;
  final String Function(String en, String ru) text;
  final Widget child;

  @override
  State<AppUpdateCoordinator> createState() => _AppUpdateCoordinatorState();
}

class _AppUpdateCoordinatorState extends State<AppUpdateCoordinator>
    with WidgetsBindingObserver {
  int _handledChecks = 0;
  UpdateCheck? _pendingPrompt;
  UpdateCheck? _pendingNotification;
  DialogRoute<bool>? _dialog;
  String? _dialogVersion;
  bool _wasHidden = false;
  bool _scheduled = false;
  bool _updatesOpen = false;

  bool get _foreground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _wasHidden =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    widget.monitor.addListener(_changed);
    widget.monitor.start();
    _changed();
  }

  @override
  void didUpdateWidget(AppUpdateCoordinator oldWidget) {
    super.didUpdateWidget(oldWidget);
    _changed();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _wasHidden = true;
    } else if (state == AppLifecycleState.resumed) {
      if (_wasHidden) {
        _wasHidden = false;
        unawaited(widget.monitor.check());
      }
      _schedulePresentation();
    }
  }

  void _changed() {
    final check = widget.monitor.latestCheck;
    if (check != null && widget.monitor.completedChecks != _handledChecks) {
      _handledChecks = widget.monitor.completedChecks;
      final notify =
          widget.monitor.shouldNotify(check) &&
          !_updatesOpen &&
          check.release!.version != _dialogVersion;
      _pendingNotification = notify ? check : null;
      _pendingPrompt = notify ? check : null;
    }
    if (widget.notificationsReady && _pendingNotification != null) {
      final check = _pendingNotification!;
      _pendingNotification = null;
      unawaited(_notify(check));
    }
    _schedulePresentation();
  }

  Future<void> _notify(UpdateCheck check) async {
    try {
      await widget.showNotification(check);
    } catch (error) {
      // A denied permission or unavailable notification daemon must not hide
      // the in-app alert or prevent later checks.
      debugPrint('Failed to show update notification: $error');
    }
  }

  void _schedulePresentation() {
    if (_scheduled || !widget.canPresent || !_foreground) return;
    if (!widget.monitor.openSettingsRequested &&
        (_pendingPrompt == null || _dialog != null || _updatesOpen)) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !widget.canPresent || !_foreground) return;
      final navigator = widget.navigatorKey.currentState;
      if (navigator == null) return;
      if (widget.monitor.openSettingsRequested) {
        widget.monitor.openSettingsRequested = false;
        _pendingPrompt = null;
        final dialog = _dialog;
        if (dialog != null && dialog.isActive) navigator.removeRoute(dialog);
        unawaited(_openUpdates());
        return;
      }
      final check = _pendingPrompt;
      if (check == null || _dialog != null || _updatesOpen) return;
      _pendingPrompt = null;
      unawaited(_showPrompt(navigator, check));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _showPrompt(NavigatorState navigator, UpdateCheck check) async {
    final t = widget.text;
    _dialogVersion = check.release!.version;
    final dialog = DialogRoute<bool>(
      context: navigator.context,
      builder: (context) => AlertDialog(
        title: Text(t('Update available', 'Доступно обновление')),
        content: Text(
          t(
            'Huginn ${check.release!.version} is available. Open settings to install the update.',
            'Доступна версия Huginn ${check.release!.version}. Откройте настройки, чтобы установить обновление.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(t('Later', 'Позже')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(t('Open updates', 'Открыть обновления')),
          ),
        ],
      ),
    );
    _dialog = dialog;
    final open = await navigator.push(dialog);
    if (!mounted) return;
    _dialog = null;
    _dialogVersion = null;
    if (open == true) {
      await _openUpdates();
    } else if (!_updatesOpen) {
      final version = check.release!.version;
      if (_pendingNotification?.release?.version == version) {
        _pendingNotification = null;
      }
      unawaited(widget.monitor.remindLater(version));
    }
    _schedulePresentation();
  }

  Future<void> _openUpdates() async {
    _updatesOpen = true;
    _pendingPrompt = null;
    try {
      await widget.onOpenUpdates(widget.monitor.latestCheck);
    } finally {
      _updatesOpen = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.monitor.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
