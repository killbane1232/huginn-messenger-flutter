import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart' show kProfileMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'huginn_messenger.dart';
import 'src/services/account_login.dart';
import 'src/widgets/account_transfer_dialog.dart';
import 'src/services/platform_service.dart';
import 'src/services/connection_lifecycle.dart';
import 'src/services/message_notification_dispatcher.dart';
import 'src/services/rns_settings_store.dart';
import 'src/services/rns_connector.dart';
import 'src/widgets/rns_setup_screen.dart';
import 'src/services/notification_service.dart';
import 'src/widgets/notification_settings_panel.dart';
import 'src/widgets/downloads_screen.dart';
import 'src/widgets/forward_picker.dart';
import 'src/widgets/group_invitation_card.dart';
import 'src/widgets/attachment_progress.dart';
import 'src/widgets/attachment_details.dart';
import 'src/services/attachment_batch.dart';
import 'src/services/chat_draft.dart';
import 'src/widgets/app_updates_section.dart';
import 'src/widgets/app_update_coordinator.dart';
import 'src/services/app_update_monitor.dart';
import 'src/services/app_update_service.dart';
import 'src/widgets/sticker_picker.dart';
import 'src/widgets/inline_keyboard.dart';
import 'src/widgets/muninn_connection_indicator.dart';
import 'src/widgets/chat_date_separator.dart';
import 'src/widgets/message_markdown_text.dart';
import 'src/widgets/message_formatting.dart';
import 'src/widgets/message_input_shortcuts.dart';
import 'src/widgets/message_actions_focus.dart';
import 'src/widgets/message_input_settings_tile.dart';
import 'src/models/chat_folder.dart';
import 'src/widgets/chat_folder_navigation.dart';
import 'src/widgets/chat_folder_pages.dart';
import 'src/widgets/chat_folders_screen.dart';
import 'src/widgets/appearance_settings_panel.dart';
import 'src/widgets/storage_settings_panel.dart';
import 'src/models/peer_link.dart';
import 'src/widgets/share_peer_dialog.dart';
import 'src/widgets/rename_peer_dialog.dart';
import 'src/widgets/peer_qr_scanner_screen.dart';

const _appTitle = kProfileMode ? 'Huginn Profile' : 'Huginn Messenger';

void main() {
  runApp(const HuginnApp());
}

String _peerLoginForDisplay(
  Iterable<Peer> peers,
  String identity, {
  String? fallback,
  String? preferredKey,
}) {
  final peer = Peer.findByIdentity(peers, identity, preferredKey: preferredKey);
  if (peer != null) return peer.displayName;

  if (fallback != null) return fallback;
  final separator = identity.indexOf(':');
  return separator > 0 ? identity.substring(0, separator) : identity;
}

String _formatTime(DateTime dt) {
  final localTime = dt.toLocal();
  final h = localTime.hour.toString().padLeft(2, '0');
  final m = localTime.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

class HuginnApp extends StatefulWidget {
  const HuginnApp({
    super.key,
    this.service,
    this.backgroundService,
    this.openSettings = RnsSettingsStore.open,
    this.initializeNotifications = NotificationService.init,
  });

  final MessengerService? service;
  final AndroidBackgroundService? backgroundService;
  final Future<RnsSettingsStore> Function() openSettings;
  final Future<String?> Function({
    required void Function(String) onNotificationTap,
    required void Function() onUpdateTap,
    required bool requestPermission,
  })
  initializeNotifications;

  @override
  State<HuginnApp> createState() => _HuginnAppState();
}

class _HuginnAppState extends State<HuginnApp> {
  late final _service = widget.service ?? MessengerService();
  late final _background =
      widget.backgroundService ?? AndroidBackgroundService();
  late final _connectionLifecycle = ConnectionLifecycle(
    onResume: _resumeConnection,
  );
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();
  bool _loading = true;
  bool _needsLogin = false;
  bool _needsNetwork = false;
  RnsSettings? _rnsSettings;
  RnsConnector? _rnsConnector;
  final _rnsProgress = ValueNotifier<String>('Connecting to Reticulum…');
  String? _error;
  String? _pendingNotificationChatId;
  bool _notificationNavigationScheduled = false;
  late final _notificationDispatcher = MessageNotificationDispatcher(_service);
  late final _updateMonitor = AppUpdateMonitor(
    database: _service.frontendDatabase,
  );
  bool _notificationsReady = false;
  Future<void>? _notificationInitialization;
  AppLifecycleListener? _notificationLifecycle;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _permissionWarning;
  bool _permissionWarningVisible = false;
  GlobalKey<_SettingsScreenState>? _updatesScreenKey;
  Route<void>? _updatesRoute;
  Future<void>? _updatesNavigation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(_connectionLifecycle);
    _notificationDispatcher.start();
    if (Platform.isMacOS) {
      // Switching to System Settings can leave the window visible but inactive.
      _notificationLifecycle = AppLifecycleListener(
        onResume: () {
          if (_notificationsReady && !_loading && !_needsNetwork) {
            _refreshNotifications();
          }
        },
      );
    }
    _init();
  }

  Future<void> _resumeConnection(Duration away) async {
    if (_loading || _needsNetwork) return;
    _initPlatformServices();
    _service.wakeConnections();
    if (away < const Duration(seconds: 30) &&
        _service.muninnConnectionState == MuninnConnectionState.connected) {
      return;
    }
    try {
      if (!_service.isReady) await _service.recoverRnsConnection();
    } catch (error, stackTrace) {
      debugPrint('Failed to restore Reticulum after resume: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_connectionLifecycle);
    _rnsProgress.dispose();
    _notificationLifecycle?.dispose();
    _notificationDispatcher.dispose();
    _updateMonitor.dispose();
    unawaited(_background.dispose());
    _service.dispose();
    super.dispose();
  }

  void _handleNotificationTap(String chatId) {
    final value = chatId.trim();
    if (value.isEmpty) return;
    unawaited(PlatformService.showMainWindow());
    _pendingNotificationChatId = value;
    _scheduleNotificationNavigation();
  }

  void _handleUpdateNotificationTap() {
    unawaited(PlatformService.showMainWindow());
    _updateMonitor.requestOpenSettings();
  }

  Future<void> _openUpdates(UpdateCheck? check) async {
    final navigator = _navigatorKey.currentState;
    if (navigator == null) return;
    final existing = _updatesRoute;
    if (existing != null && existing.isActive) {
      _updatesScreenKey?.currentState?._showUpdates(check);
      navigator.popUntil((route) => route == existing);
      await _updatesNavigation;
      return;
    }
    final screenKey = GlobalKey<_SettingsScreenState>();
    _updatesScreenKey = screenKey;
    final route = MaterialPageRoute<void>(
      settings: const RouteSettings(name: 'settings:updates'),
      builder: (_) => SettingsScreen(
        key: screenKey,
        service: _service,
        openUpdates: true,
        initialUpdateCheck: check,
      ),
    );
    _updatesRoute = route;
    try {
      await (_updatesNavigation = navigator.push(route));
    } finally {
      if (_updatesRoute == route) {
        _updatesRoute = null;
        _updatesNavigation = null;
        _updatesScreenKey = null;
      }
    }
  }

  Future<void> _showUpdateNotification(UpdateCheck check) {
    final t = _service.appearanceSettings.text;
    return NotificationService.showUpdateNotification(
      title: t('Update available', 'Доступно обновление'),
      body: t(
        'Huginn ${check.release!.version} is available. Open settings to install it.',
        'Доступна версия Huginn ${check.release!.version}. Нажмите, чтобы открыть обновления в настройках.',
      ),
    );
  }

  void _scheduleNotificationNavigation() {
    if (_loading ||
        _error != null ||
        _needsNetwork ||
        _needsLogin ||
        _pendingNotificationChatId == null ||
        _notificationNavigationScheduled) {
      return;
    }
    _notificationNavigationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notificationNavigationScheduled = false;
      if (!mounted) return;
      final chatId = _pendingNotificationChatId;
      final navigator = _navigatorKey.currentState;
      if (chatId == null || navigator == null) return;

      _pendingNotificationChatId = null;
      _openNotificationChat(navigator, chatId);
    });
  }

  void _openNotificationChat(NavigatorState navigator, String chatId) {
    for (final group in _service.getGroups()) {
      if (group.uid == chatId) {
        navigator.push(
          MaterialPageRoute(
            settings: RouteSettings(name: 'chat:$chatId'),
            builder: (_) => ChatScreen(
              service: _service,
              peerId: group.uid,
              peerName: group.name,
              isGroup: true,
            ),
          ),
        );
        return;
      }
    }

    Peer? matchingPeer;
    for (final peer in _service.getPeers()) {
      if (peer.key == chatId ||
          peer.login == chatId ||
          peer.displayLogin == chatId) {
        matchingPeer = peer;
        break;
      }
    }
    navigator.push(
      MaterialPageRoute(
        settings: RouteSettings(name: 'chat:$chatId'),
        builder: (_) => ChatScreen(
          service: _service,
          peerId: matchingPeer?.key ?? chatId,
          peerName:
              matchingPeer?.displayLogin ??
              _peerLoginForDisplay(_service.peers, chatId),
        ),
      ),
    );
  }

  Future<void> _init() async {
    if (!_loading) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      await _service.appearanceSettings.load();
      final store = await widget.openSettings();
      try {
        final saved = await store.load();
        _rnsSettings = saved;
        if (saved == null) {
          // A new installation and a previous release without a destination
          // both use the same setup. Do not initialize a temporary account.
          if (mounted) {
            setState(() {
              _loading = false;
              _needsNetwork = true;
            });
          }
          return;
        }
        // Reuse the last selected node without discovery, even while offline.
        if (!await RnsConnector.resumeSaved(_service, store, saved)) {
          throw StateError('Could not start Reticulum');
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _loading = false;
            _needsNetwork = true;
            _error = _service.appearanceSettings.text(
              'Could not load the saved RNS connection. Check the destination or import your connection settings.',
              'Не удалось восстановить подключение RNS. Проверьте адрес Muninn или импортируйте настройки.',
            );
          });
        }
        return;
      }
      _showConnectedSession();
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = _service.appearanceSettings.text(
            'Could not start Huginn: $error',
            'Не удалось запустить Huginn. Проверьте настройки подключения.',
          );
        });
      }
    }
  }

  void _showConnectedSession() {
    if (!mounted) return;
    _initPlatformServices();
    setState(() {
      _loading = false;
      _needsNetwork = false;
      _error = null;
      _needsLogin = _service.needsLoginSetup;
    });
    _scheduleNotificationNavigation();
  }

  Future<void> _connectRns(RnsSettings settings) async {
    _rnsProgress.value = _service.appearanceSettings.text(
      'Connecting to Reticulum…',
      'Подключение к Reticulum…',
    );
    final store = await widget.openSettings();
    final connector = RnsConnector.forService(_service, store);
    _rnsConnector = connector;
    late final RnsSettings selected;
    try {
      selected = await connector.connect(
        settings,
        onStatus: (value) {
          if (mounted) _rnsProgress.value = value;
        },
      );
    } finally {
      if (identical(_rnsConnector, connector)) _rnsConnector = null;
    }
    _rnsSettings = selected;
    _showConnectedSession();
  }

  Future<void> _changeLoginConnection() async {
    await _navigatorKey.currentState?.push<void>(
      MaterialPageRoute(
        builder: (route) => RnsSetupScreen(
          initial: _rnsSettings,
          text: _service.appearanceSettings.text,
          progress: _rnsProgress,
          onCancel: _cancelRnsSearch,
          onConnect: (settings) async {
            await _connectRns(settings);
            if (route.mounted) Navigator.of(route).pop();
          },
        ),
      ),
    );
  }

  void _cancelRnsSearch() {
    _rnsProgress.value = _service.appearanceSettings.text(
      'Cancelling search and restoring the previous connection…',
      'Отменяем поиск и восстанавливаем предыдущее подключение…',
    );
    _rnsConnector?.cancel();
  }

  void _initPlatformServices() {
    // Neither a foreground-service restriction nor a permission prompt
    // should defer the RNS wake-up or the other platform task.
    unawaited(_background.ensureStarted(_service.wakeConnections));
    _refreshNotifications();
  }

  void _refreshNotifications() {
    _notificationInitialization ??= _initializeNotifications().whenComplete(
      () => _notificationInitialization = null,
    );
  }

  Future<void> _initializeNotifications() async {
    if (Platform.isMacOS) _notificationDispatcher.pauseForPermissionCheck();
    try {
      await _service.notificationPreferences.load();
      if (!mounted) return;
      final hasActivity = await _background.hasActivity();
      if (!mounted) return;
      final initialization = widget.initializeNotifications(
        onNotificationTap: _handleNotificationTap,
        onUpdateTap: _handleUpdateNotificationTap,
        requestPermission: hasActivity,
      );
      // A macOS permission prompt must wait for the user's decision.
      final initialChatId = Platform.isMacOS
          ? await initialization
          : await initialization.timeout(const Duration(seconds: 8));
      if (!mounted) return;
      setState(() => _notificationsReady = true);
      if (initialChatId != null) {
        _pendingNotificationChatId = initialChatId;
        _scheduleNotificationNavigation();
      }
      _notificationDispatcher.ready();
      _showNotificationPermissionWarning();
    } catch (error, stackTrace) {
      debugPrint('Failed to initialize notifications: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (mounted) {
        if (_notificationsReady) _notificationDispatcher.ready();
        _scaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              _service.appearanceSettings.text(
                'Failed to initialize notifications.',
                'Не удалось включить уведомления.',
              ),
            ),
          ),
        );
      }
    }
  }

  void _showNotificationPermissionWarning() {
    if (!NotificationService.needsPermission) {
      if (_permissionWarningVisible) _permissionWarning?.close();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !NotificationService.needsPermission ||
          _permissionWarning != null) {
        return;
      }
      final t = _service.appearanceSettings.text;
      final system = Platform.isMacOS ? 'macOS' : 'Android';
      final warning = _scaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(
          onVisible: () {
            // A warning may be queued behind a different snackbar.
            _permissionWarningVisible = true;
            if (!NotificationService.needsPermission) {
              _permissionWarning?.close();
            }
          },
          content: Text(
            t(
              'Message notifications are disabled in $system settings.',
              'Уведомления о сообщениях отключены в настройках $system.',
            ),
          ),
          duration: const Duration(seconds: 12),
          action: SnackBarAction(
            label: t('Settings', 'Настройки'),
            onPressed: PlatformService.openNotificationSettings,
          ),
        ),
      );
      _permissionWarning = warning;
      warning?.closed.then((_) {
        _permissionWarning = null;
        _permissionWarningVisible = false;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _service.appearanceSettings,
      builder: (context, _) => MaterialApp(
        navigatorKey: _navigatorKey,
        scaffoldMessengerKey: _scaffoldMessengerKey,
        title: _appTitle,
        debugShowCheckedModeBanner: false,
        theme: _service.appearanceSettings.theme(Brightness.light),
        darkTheme: _service.appearanceSettings.theme(Brightness.dark),
        themeMode: _service.appearanceSettings.themeMode,
        builder: (context, child) => AppUpdateCoordinator(
          monitor: _updateMonitor,
          navigatorKey: _navigatorKey,
          onOpenUpdates: _openUpdates,
          showNotification: _showUpdateNotification,
          notificationsReady: _notificationsReady,
          canPresent:
              !_loading && !_needsLogin && !_needsNetwork && _error == null,
          text: _service.appearanceSettings.text,
          child: child!,
        ),
        home: _loading
            ? Scaffold(
                body: SafeArea(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        MuninnConnectionIndicator(service: _service),
                      ],
                    ),
                  ),
                ),
              )
            : _needsNetwork
            ? RnsSetupScreen(
                text: _service.appearanceSettings.text,
                initial: _rnsSettings,
                initialNotice: _service.appearanceSettings.text(
                  'Huginn uses Reticulum. Enter your Muninn RNS destination or import your settings. Your existing account and messages will be kept.',
                  'Huginn работает через Reticulum. Введите RNS-адрес Muninn или импортируйте настройки. Ваш аккаунт и история сообщений сохранятся.',
                ),
                initialError: _error,
                onConnect: _connectRns,
                progress: _rnsProgress,
                onCancel: _cancelRnsSearch,
              )
            : _error != null
            ? Scaffold(
                appBar: AppBar(title: const Text('Huginn')),
                body: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _service.appearanceSettings.text(
                          'Error: $_error',
                          'Ошибка. $_error',
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _init,
                        child: Text(
                          _service.appearanceSettings.text(
                            'Retry',
                            'Повторить',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            : _needsLogin
            ? FirstLoginScreen(
                service: _service,
                onChangeConnection: _changeLoginConnection,
                onComplete: () {
                  if (mounted) {
                    setState(() => _needsLogin = false);
                    _scheduleNotificationNavigation();
                  }
                },
              )
            : HomeScreen(service: _service),
      ),
    );
  }
}

class FirstLoginScreen extends StatefulWidget {
  final MessengerService service;
  final VoidCallback onComplete;
  final VoidCallback? onChangeConnection;

  const FirstLoginScreen({
    super.key,
    required this.service,
    required this.onComplete,
    this.onChangeConnection,
  });

  @override
  State<FirstLoginScreen> createState() => _FirstLoginScreenState();
}

class _FirstLoginScreenState extends State<FirstLoginScreen> {
  final _loginCtrl = TextEditingController();
  bool _busy = false;
  bool _retryConnection = false;
  bool _restored = false;
  bool _showingTransfer = false;
  String? _error;

  @override
  void dispose() {
    _loginCtrl.dispose();
    super.dispose();
  }

  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);

  Future<void> _saveLogin() async {
    if (_busy) return;
    final login = _loginCtrl.text.trim();
    final error = widget.service.appearanceSettings.accountLoginError(login);
    if (error != null) {
      setState(() {
        _retryConnection = false;
        _error = error;
      });
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    bool ok;
    try {
      ok = await widget.service.setUsername(login);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (ok) {
      widget.onComplete();
    } else {
      setState(() {
        _busy = false;
        _retryConnection = !widget.service.isReady;
        _error = _retryConnection
            ? _t(
                'Could not reconnect. Your login is still in the field.',
                'Не удалось подключиться. Логин остался в поле.',
              )
            : _t(
                'Could not save your login. Try again.',
                'Не удалось сохранить логин. Повторите попытку.',
              );
      });
    }
  }

  Future<void> _restore({bool scan = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _showingTransfer = !_restored;
      _error = null;
    });
    try {
      if (_restored) {
        bool ready;
        try {
          ready =
              widget.service.isReady ||
              await widget.service.recoverRnsConnection();
        } catch (_) {
          ready = false;
        }
        if (!mounted) return;
        if (ready) {
          widget.onComplete();
        } else {
          _error = _t(
            'Could not reconnect. Try again.',
            'Не удалось подключиться. Повторите попытку.',
          );
        }
        return;
      }
      String? key;
      if (scan) {
        key = await _scanAccountKey(context, widget.service);
        if (!mounted || key == null) return;
      }
      final result = await showAccountTransfer(
        context,
        widget.service,
        scannedKey: key,
      );
      if (!mounted) return;
      if (result == AccountTransferResult.restored) widget.onComplete();
      _restored = result == AccountTransferResult.reconnect;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _showingTransfer = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.hub, size: 72, color: colorScheme.primary),
                  const SizedBox(height: 20),
                  MuninnConnectionIndicator(service: widget.service),
                  Text(
                    _t('Welcome to Huginn', 'Добро пожаловать в Huginn'),
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _restored
                        ? widget.service.appearanceSettings.accountReconnect
                        : _t(
                            'Choose a login or restore your identity from another device.',
                            'Выберите логин или перенесите аккаунт с другого устройства.',
                          ),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 28),
                  if (_restored) ...[
                    if (_error != null)
                      Text(_error!, style: TextStyle(color: colorScheme.error)),
                    FilledButton(
                      onPressed: _busy ? null : _restore,
                      child: Text(_t('Reconnect', 'Подключиться')),
                    ),
                  ] else ...[
                    TextField(
                      controller: _loginCtrl,
                      autofocus: true,
                      enabled: !_busy,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: _t('Login', 'Логин'),
                        hintText: _t('Your login', 'Ваш логин'),
                        prefixIcon: const Icon(Icons.person_outline),
                        border: const OutlineInputBorder(),
                        errorText: _error,
                        errorMaxLines: 3,
                      ),
                      onSubmitted: (_) => _saveLogin(),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _busy ? null : _saveLogin,
                        child: Text(
                          _retryConnection
                              ? _t(
                                  'Reconnect and retry',
                                  'Подключиться и повторить',
                                )
                              : _t('Continue', 'Продолжить'),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Expanded(child: Divider()),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            _t('or', 'или'),
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const Expanded(child: Divider()),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _restore,
                        icon: const Icon(Icons.key),
                        label: Text(_t('Apply key', 'Ввести ключ')),
                      ),
                    ),
                    if (Platform.isAndroid)
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : () => _restore(scan: true),
                          icon: const Icon(Icons.qr_code_scanner),
                          label: Text(
                            _t(
                              'Scan relogin QR code',
                              'Сканировать QR-код для входа',
                            ),
                          ),
                        ),
                      ),
                  ],
                  if (widget.onChangeConnection != null)
                    TextButton.icon(
                      onPressed: _busy ? null : widget.onChangeConnection,
                      icon: const Icon(Icons.settings_ethernet),
                      label: Text(
                        _t('Change connection', 'Изменить подключение'),
                      ),
                    ),
                  if (_busy && !_showingTransfer) ...[
                    const SizedBox(height: 20),
                    const CircularProgressIndicator(),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class HomeScreen extends StatelessWidget {
  final MessengerService service;
  const HomeScreen({super.key, required this.service});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Object>(
    valueListenable: service.account,
    builder: (context, session, _) => _AccountHome(
      key: ObjectKey(session),
      service: service,
      session: session,
    ),
  );
}

class _AccountHome extends StatefulWidget {
  const _AccountHome({super.key, required this.service, required this.session});
  final MessengerService service;
  final Object session;

  @override
  State<_AccountHome> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<_AccountHome> {
  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);
  List<ChatMessage> _invitations = [];

  bool get _sameAccount =>
      identical(widget.session, widget.service.account.value);
  String? _selectedFolderId;
  bool _scanningPeer = false;

  List<Peer> _peers = [];
  List<GroupChat> _groups = [];
  final Map<String, ChatMessage> _lastMessages = {};
  final Set<String> _loadedMessagePreviews = {};
  final Map<String, int> _previewVersions = {};
  final _previewErrors = <String>{};
  int _previewVersion = 0;
  Set<String> _hiddenChatIds = {};
  final Set<String> _deletedSearchResults = {};
  final _searchCtrl = TextEditingController();
  bool _searching = false;
  StreamSubscription<List<Peer>>? _peersSub;
  StreamSubscription<AppEvent>? _eventSub;

  int _byActivity(String a, String b) {
    final first = _lastMessages[a];
    final second = _lastMessages[b];
    if (first == null) return second == null ? 0 : 1;
    return second == null ? -1 : second.timestamp.compareTo(first.timestamp);
  }

  List<Peer> _peersInFolder(ChatFolder? folder) {
    final groupIds = _groups.map((group) => group.uid).toSet();
    final peers = _peers
        .where(
          (peer) =>
              !groupIds.contains(peer.displayLogin) &&
              _isChatVisible(peer.key) &&
              _matchesFolder(folder, peer.key, isGroup: false),
        )
        .toList();
    peers.sort((a, b) {
      final byTime = _byActivity(a.key, b.key);
      if (byTime != 0) return byTime;
      final byName = a.displayName.toLowerCase().compareTo(
        b.displayName.toLowerCase(),
      );
      return byName != 0 ? byName : a.key.compareTo(b.key);
    });
    return peers;
  }

  List<GroupChat> _groupsInFolder(ChatFolder? folder) {
    final groups = _groups.where(
      (group) =>
          _isChatVisible(group.uid) &&
          _matchesFolder(folder, group.uid, isGroup: true),
    );
    final query = _searching ? _searchCtrl.text.trim().toLowerCase() : '';
    final visible = groups
        .where(
          (group) =>
              query.isEmpty ||
              group.name.toLowerCase().contains(query) ||
              group.uid.toLowerCase().contains(query),
        )
        .toList();
    visible.sort((a, b) {
      final byTime = _byActivity(a.uid, b.uid);
      if (byTime != 0) return byTime;
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byName != 0 ? byName : a.uid.compareTo(b.uid);
    });
    return visible;
  }

  bool _isChatVisible(String chatId) => _searching
      ? !_deletedSearchResults.contains(chatId)
      : !_hiddenChatIds.contains(chatId);

  ChatFolder? get _selectedFolder {
    for (final folder in widget.service.chatFolders.folders) {
      if (folder.id == _selectedFolderId) return folder;
    }
    return null;
  }

  bool _matchesFolder(
    ChatFolder? folder,
    String chatId, {
    required bool isGroup,
  }) =>
      folder?.contains(
        chatId,
        isGroup: isGroup,
        unread: widget.service.hasUnreadMessages(chatId),
      ) ??
      true;

  void _foldersChanged() {
    if (!mounted || !_sameAccount) return;
    setState(() {
      if (_selectedFolder == null) _selectedFolderId = null;
    });
    unawaited(_loadMessagePreviews());
  }

  void _selectFolder(String? id) {
    setState(() => _selectedFolderId = id);
    unawaited(_loadMessagePreviews());
  }

  void _manageFolders() => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => ChatFoldersScreen(service: widget.service),
    ),
  );

  Widget _folderNavigation({required bool vertical}) {
    final groupIds = _groups.map((group) => group.uid).toSet();
    final chats = <String, bool>{
      for (final peer in widget.service.peers)
        if (!groupIds.contains(peer.displayLogin)) peer.key: false,
      for (final group in _groups) group.uid: true,
    };
    final unread = chats.entries
        .where(
          (chat) =>
              !_hiddenChatIds.contains(chat.key) &&
              widget.service.hasUnreadMessages(chat.key),
        )
        .toList();
    final folders = widget.service.chatFolders.folders;
    return ChatFolderNavigation(
      vertical: vertical,
      folders: folders,
      selectedId: _selectedFolderId,
      allUnreadCount: unread.length,
      unreadCounts: {
        for (final folder in folders)
          folder.id: unread
              .where(
                (chat) => folder.contains(
                  chat.key,
                  isGroup: chat.value,
                  unread: true,
                ),
              )
              .length,
      },
      onSelected: _selectFolder,
      onManage: _manageFolders,
    );
  }

  @override
  void initState() {
    super.initState();
    widget.service.chatFolders.addListener(_foldersChanged);
    _lastMessages.addAll(widget.service.messagePreviews);
    _hiddenChatIds = widget.service.getHiddenChatIds();
    _peersSub = widget.service.peersStream.listen((peers) {
      if (!mounted || !_sameAccount) return;
      setState(() {
        _hiddenChatIds = widget.service.getHiddenChatIds();
        _peers = _searching
            ? widget.service.searchPeers(_searchCtrl.text)
            : peers;
      });
      unawaited(_loadMessagePreviews());
    });
    _eventSub = widget.service.events.listen((event) {
      if (mounted && _sameAccount && event is ChatReadStateChangedEvent) {
        setState(() {});
        return;
      }
      if (mounted && _sameAccount && event is MessageDeletedEvent) {
        widget.service.forgetMessagePreview(event.chatId);
        _previewVersions[event.chatId] = ++_previewVersion;
        setState(() => _lastMessages.remove(event.chatId));
        unawaited(_loadMessagePreviews(refresh: true, only: event.chatId));
        return;
      }
      if (!mounted || !_sameAccount || event is! MessageEvent) return;
      final message = event.message;
      if (_hiddenChatIds.contains(message.chatId)) {
        _hiddenChatIds = widget.service.getHiddenChatIds();
      }
      if (message.isGroupInvitation ||
          (message.chatId.isNotEmpty &&
              !_loadedMessagePreviews.contains(message.chatId))) {
        _loadGroups();
        unawaited(_loadMessagePreviews());
      }
      if (message.chatId.isEmpty) {
        // When an older core omits the chat ID, refresh the batch instead
        // of guessing the conversation from the sender.
        unawaited(_loadMessagePreviews(refresh: true));
      } else if (!_hiddenChatIds.contains(message.chatId)) {
        _deletedSearchResults.remove(message.chatId);
        setState(() {
          _rememberLastMessage(message.chatId, message);
        });
      }
    });
    _loadGroups();
    _loadPeers();
  }

  void _loadGroups() {
    if (!mounted || !_sameAccount) return;
    final groups = widget.service.getGroups();
    final invitations = widget.service.getGroupInvitations();
    if (mounted && _sameAccount) {
      setState(() {
        _groups = groups;
        _invitations = invitations;
      });
    }
  }

  void _loadPeers() {
    final peers = widget.service.peers;
    if (mounted && _sameAccount) setState(() => _peers = peers);
    unawaited(_loadMessagePreviews());
  }

  Future<void> _loadMessagePreviews({
    bool refresh = false,
    String? only,
  }) async {
    final groups = _groups.map((g) => g.uid).toSet();
    final candidates = only == null
        ? {
            savedMessagesChatId,
            ...groups,
            for (final peer in _peers)
              if (!groups.contains(peer.displayLogin)) peer.key,
            if (refresh) ..._loadedMessagePreviews,
            if (refresh) ..._previewErrors,
          }
        : {only};
    final ids = <String>{
      for (final id in candidates)
        if (id.isNotEmpty &&
            !_hiddenChatIds.contains(id) &&
            (refresh || !_loadedMessagePreviews.contains(id)))
          id,
    };
    if (ids.isEmpty) return;
    _loadedMessagePreviews.addAll(ids);
    final version = ++_previewVersion;
    for (final id in ids) {
      _previewVersions[id] = version;
    }
    final Map<String, ChatMessage> previews;
    try {
      previews = await widget.service.getChatPreviews(ids);
    } catch (_) {
      if (!mounted || !_sameAccount) return;
      setState(() {
        for (final id in ids) {
          if (_previewVersions[id] != version) continue;
          _loadedMessagePreviews.remove(id);
          _previewErrors.add(id);
        }
      });
      return;
    }
    if (!mounted || !_sameAccount) return;
    // A single rebuild and a single cache transaction for the whole page.
    setState(() {
      for (final id in ids) {
        if (_previewVersions[id] != version) continue;
        _previewErrors.remove(id);
        final message = previews[id];
        if (message != null) {
          _rememberLastMessage(id, message);
        } else if (_lastMessages.remove(id) != null) {
          widget.service.forgetMessagePreview(id);
        }
      }
    });
  }

  void _rememberLastMessage(String chatId, ChatMessage message) {
    final previous = _lastMessages[chatId];
    if (previous != null &&
        message.msgId.isNotEmpty &&
        previous.msgId == message.msgId &&
        !message.shouldReplace(previous)) {
      return;
    }
    // Delayed delivery or a history read must not replace a newer live event.
    if (previous != null && ChatMessage.compareHistory(message, previous) < 0) {
      return;
    }
    _previewVersions[chatId] = ++_previewVersion;
    _previewErrors.remove(chatId);
    _lastMessages[chatId] = message;
    widget.service.rememberMessagePreview(chatId, message);
  }

  @override
  void dispose() {
    widget.service.chatFolders.removeListener(_foldersChanged);
    _peersSub?.cancel();
    _eventSub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _search(String q) {
    _deletedSearchResults.clear();
    final query = q.trim();
    if (query.isEmpty) {
      setState(() {
        _searching = false;
        _peers = widget.service.peers;
      });
      unawaited(_loadMessagePreviews());
      return;
    }

    final peers = widget.service.searchPeers(query);
    setState(() {
      if (PeerLink.tryParse(query) != null) _selectedFolderId = null;
      _searching = true;
      _peers = peers;
    });
    unawaited(_loadMessagePreviews());
  }

  Future<void> _scanPeerQr() async {
    if (_scanningPeer) return;
    _scanningPeer = true;
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final link = await Navigator.of(context).push<PeerLink>(
        MaterialPageRoute(
          builder: (_) =>
              PeerQrScannerScreen(settings: widget.service.appearanceSettings),
        ),
      );
      if (!mounted || !_sameAccount || link == null) return;
      final self = link.peerKey == widget.service.currentPeerKey;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => ChatScreen(
            service: widget.service,
            peerId: self ? savedMessagesChatId : link.peerKey,
            peerName: self ? widget.service.savedMessagesName : link.login,
          ),
        ),
      );
    } finally {
      _scanningPeer = false;
    }
  }

  Future<void> _showInvitations() async {
    final pending = List.of(_invitations);
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(_t('Group invitations', 'Приглашения в группы')),
          content: SizedBox(
            width: 400,
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: pending.length,
              separatorBuilder: (_, _) => const Divider(),
              itemBuilder: (_, i) {
                final msg = pending[i];
                return GroupInvitationCard(
                  key: ValueKey(msg.msgId),
                  service: widget.service,
                  message: msg,
                  sender: _peerLoginForDisplay(
                    widget.service.peers,
                    msg.authorKey.isEmpty ? msg.from : msg.authorKey,
                  ),
                  onResolved: (updated) {
                    if (!mounted || !_sameAccount) return;
                    update(() => pending.removeAt(i));
                    _rememberLastMessage(updated.chatId, updated);
                    _loadGroups();
                    if (pending.isEmpty) Navigator.pop(context);
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(_t('Close', 'Закрыть')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createGroup() async {
    final nameCtrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_t('Create group chat', 'Создать группу')),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: InputDecoration(
            hintText: _t('Group name', 'Название группы'),
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(_t('Cancel', 'Отмена')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, nameCtrl.text.trim()),
            child: Text(_t('Create', 'Создать')),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final group = await widget.service.createGroup(name);
    if (mounted && _sameAccount) {
      if (group != null) {
        _loadGroups();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t('Group "$name" created', 'Группа «$name» создана'),
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t('Failed to create group', 'Не удалось создать группу'),
            ),
          ),
        );
      }
    }
  }

  Future<void> _refresh() async {
    _hiddenChatIds = widget.service.getHiddenChatIds();
    _loadGroups();
    widget.service.refreshPeers();
    await _loadMessagePreviews(refresh: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final verticalFolders = useChatFolderRail(context);
    final mobile =
        theme.platform == TargetPlatform.android ||
        theme.platform == TargetPlatform.iOS;

    return Scaffold(
      appBar: AppBar(
        title: const Text(_appTitle),
        bottom: MuninnConnectionIndicator(service: widget.service),
        centerTitle: true,
        actions: [
          if (_invitations.isNotEmpty)
            IconButton(
              tooltip: _t('Group invitations', 'Приглашения в группы'),
              icon: Badge.count(
                count: _invitations.length,
                child: const Icon(Icons.group_add_outlined),
              ),
              onPressed: _showInvitations,
            ),
          if (_previewErrors.isNotEmpty)
            IconButton(
              tooltip: widget.service.appearanceSettings.text(
                'Retry loading previews',
                'Повторить загрузку превью',
              ),
              onPressed: () => _loadMessagePreviews(refresh: true),
              icon: const Icon(Icons.sync_problem),
            ),
          DownloadsButton(service: widget.service),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: _t('Settings', 'Настройки'),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => SettingsScreen(service: widget.service),
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _createGroup,
        icon: const Icon(Icons.group_add),
        label: Text(_t('New group', 'Новая группа')),
      ),
      body: SafeArea(
        top: false,
        child: Row(
          children: [
            if (verticalFolders) _folderNavigation(vertical: true),
            Expanded(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: InputDecoration(
                        hintText: widget.service.appearanceSettings.text(
                          'Search local chats or paste a peer link',
                          'Поиск локальных чатов или ссылка на пир',
                        ),
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: IconButton(
                          tooltip: widget.service.appearanceSettings.text(
                            'Scan QR',
                            'Сканировать QR',
                          ),
                          icon: const Icon(Icons.qr_code_scanner),
                          onPressed: _scanPeerQr,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(28),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        filled: true,
                        fillColor: colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.4),
                      ),
                      onChanged: _search,
                    ),
                  ),
                  if (!verticalFolders) _folderNavigation(vertical: false),
                  Expanded(
                    child: mobile
                        ? ChatFolderPages(
                            folders: widget.service.chatFolders.folders,
                            selectedId: _selectedFolderId,
                            onSelected: _selectFolder,
                            itemBuilder: (_, folder) =>
                                _combinedList(theme, colorScheme, folder),
                          )
                        : _combinedList(theme, colorScheme, _selectedFolder),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyState(IconData icon, String text) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 64, color: Colors.grey[400]),
          const SizedBox(height: 12),
          Text(text, style: TextStyle(color: Colors.grey[500], fontSize: 16)),
        ],
      ),
    );
  }

  Widget _combinedList(
    ThemeData theme,
    ColorScheme colorScheme,
    ChatFolder? folder,
  ) {
    final peers = _peersInFolder(folder);
    final groups = _groupsInFolder(folder);
    final showSaved =
        _matchesFolder(folder, savedMessagesChatId, isGroup: false) &&
        (!_searching ||
            widget.service.savedMessagesName.toLowerCase().contains(
              _searchCtrl.text.trim().toLowerCase(),
            ));
    if (!showSaved && groups.isEmpty && peers.isEmpty) {
      return _emptyState(
        _searching ? Icons.search_off : Icons.chat_bubble_outline,
        _searching
            ? _t('No peers or groups found', 'Пиры и группы не найдены')
            : folder != null
            ? _t('No chats in this folder', 'В этой папке пока нет чатов')
            : _t('No conversations yet', 'У вас пока нет чатов'),
      );
    }

    final groupStart = showSaved ? 1 : 0;
    final peerStart = groupStart + (groups.isEmpty ? 0 : groups.length + 1);
    final count = peerStart + (peers.isEmpty ? 0 : peers.length + 1);
    // Keep formatting, author lookup, avatars and context menus lazy even
    // when the first preview batch contains thousands of conversations.
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        key: PageStorageKey('chat-list:${folder?.id ?? 'all'}'),
        padding: const EdgeInsets.only(bottom: 80),
        itemCount: count,
        itemBuilder: (_, index) {
          if (index < groupStart) return _savedMessagesTile();
          if (index < peerStart) {
            if (index == groupStart) {
              return _chatSection(
                theme,
                colorScheme,
                groups.length,
                groups: true,
              );
            }
            return _groupTile(groups[index - groupStart - 1]);
          }
          if (index == peerStart) {
            return _chatSection(
              theme,
              colorScheme,
              peers.length,
              groups: false,
            );
          }
          return _peerTile(peers[index - peerStart - 1], theme);
        },
      ),
    );
  }

  Widget _chatSection(
    ThemeData theme,
    ColorScheme colors,
    int count, {
    required bool groups,
  }) {
    final t = widget.service.appearanceSettings.text;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, groups ? 12 : 8, 16, 4),
      child: Row(
        children: [
          Icon(
            groups ? Icons.group : Icons.people,
            size: 18,
            color: colors.primary,
          ),
          const SizedBox(width: 6),
          Text(
            groups ? t('Groups', 'Группы') : t('Peers', 'Пиры'),
            style: theme.textTheme.titleSmall?.copyWith(color: colors.primary),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$count',
              style: TextStyle(fontSize: 12, color: colors.onPrimaryContainer),
            ),
          ),
        ],
      ),
    );
  }

  Widget _savedMessagesTile() {
    final name = widget.service.savedMessagesName;
    final lastMessage = _lastMessages[savedMessagesChatId];
    return _chatContextMenu(
      chatId: savedMessagesChatId,
      name: name,
      child: ListTile(
        key: const ValueKey(savedMessagesChatId),
        leading: CircleAvatar(
          backgroundColor: Theme.of(context).colorScheme.primary,
          child: Icon(
            Icons.bookmark,
            color: Theme.of(context).colorScheme.onPrimary,
          ),
        ),
        title: Text(name),
        subtitle: Text(
          lastMessage?.localizedPreview(_t) ??
              widget.service.appearanceSettings.text(
                'Notes and files for yourself',
                'Заметки и файлы для себя',
              ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ChatScreen(
              service: widget.service,
              peerId: savedMessagesChatId,
              peerName: name,
            ),
          ),
        ),
      ),
    );
  }

  Widget _groupTile(GroupChat g) {
    final message = _lastMessages[g.uid];
    final author = message == null
        ? ''
        : widget.service.isOwnMessage(message)
        ? widget.service.appearanceSettings.text('You', 'Вы')
        : _peerLoginForDisplay(
            widget.service.peers,
            message.authorKey.isNotEmpty ? message.authorKey : message.from,
          );
    return _chatContextMenu(
      chatId: g.uid,
      name: g.name,
      child: ListTile(
        key: ValueKey(g.uid),
        leading: CircleAvatar(
          backgroundColor: Colors.indigo,
          child: const Icon(Icons.group, color: Colors.white, size: 22),
        ),
        title: Text(
          g.name,
          style: const TextStyle(fontWeight: FontWeight.w500),
        ),
        subtitle: Text(
          message == null
              ? widget.service.appearanceSettings.text(
                  'No messages yet',
                  'Сообщений пока нет',
                )
              : author.isEmpty
              ? message.localizedPreview(_t)
              : '$author: ${message.localizedPreview(_t)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: _chatTrailing(
          g.uid,
          status: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (message != null)
                Text(
                  _formatTime(message.timestamp),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ChatScreen(
                service: widget.service,
                peerId: g.uid,
                peerName: g.name,
                isGroup: true,
              ),
            ),
          );
          _loadGroups();
        },
      ),
    );
  }

  Widget _peerTile(Peer p, ThemeData theme) {
    final lastMessage = _lastMessages[p.key];
    return _chatContextMenu(
      chatId: p.key,
      name: p.displayName,
      child: ListTile(
        key: ValueKey(p.key),
        leading: Stack(
          children: [
            CircleAvatar(
              backgroundColor: p.online ? Colors.green : Colors.grey[400],
              child: Text(
                p.displayName.isNotEmpty
                    ? p.displayName.characters.first.toUpperCase()
                    : '?',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            if (p.online)
              Positioned(
                right: 0,
                bottom: 0,
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: Colors.green,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: theme.scaffoldBackgroundColor,
                      width: 2,
                    ),
                  ),
                ),
              ),
          ],
        ),
        title: Text(
          p.displayName,
          style: const TextStyle(fontWeight: FontWeight.w500),
        ),
        subtitle: Text(
          lastMessage == null
              ? _t('No messages yet', 'Сообщений пока нет')
              : lastMessage.localizedPreview(_t),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: _chatTrailing(
          p.key,
          status: p.online
              ? Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _t('online', 'в сети'),
                    style: TextStyle(fontSize: 11, color: Colors.green),
                  ),
                )
              : null,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ChatScreen(
              service: widget.service,
              peerId: p.key == widget.service.currentPeerKey
                  ? savedMessagesChatId
                  : p.key,
              peerName: p.key == widget.service.currentPeerKey
                  ? widget.service.savedMessagesName
                  : p.displayLogin,
            ),
          ),
        ),
      ),
    );
  }

  Widget? _chatTrailing(String chatId, {Widget? status}) {
    if (!widget.service.hasUnreadMessages(chatId)) return status;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (status != null) ...[status, const SizedBox(width: 12)],
        Tooltip(
          message: _t('Unread messages', 'Непрочитанные сообщения'),
          excludeFromSemantics: true,
          child: Semantics(
            label: _t('Unread messages', 'Непрочитанные сообщения'),
            child: Container(
              key: ValueKey('unread:$chatId'),
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _chatContextMenu({
    required String chatId,
    required String name,
    required Widget child,
  }) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onLongPressStart: (details) =>
        _showChatMenu(chatId, name, details.globalPosition),
    onSecondaryTapDown: (details) =>
        _showChatMenu(chatId, name, details.globalPosition),
    child: child,
  );

  Future<void> _showChatMenu(
    String chatId,
    String name,
    Offset position,
  ) async {
    final t = widget.service.appearanceSettings.text;
    final generation = widget.service.runtimeGeneration;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final localPosition = overlay.globalToLocal(position);
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(localPosition.dx, localPosition.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        if (chatId != savedMessagesChatId &&
            !_groups.any((group) => group.uid == chatId))
          PopupMenuItem(
            value: 'rename',
            child: Text(
              widget.service.appearanceSettings.text(
                'Rename peer',
                'Переименовать пир',
              ),
            ),
          ),
        PopupMenuItem(
          value: 'folders',
          child: Row(
            children: [
              Icon(Icons.folder_outlined),
              SizedBox(width: 12),
              Text(_t('Add to folders', 'Добавить в папки')),
            ],
          ),
        ),
        if (chatId != savedMessagesChatId)
          PopupMenuItem(
            value: 'delete',
            child: Row(
              children: [
                Icon(
                  Icons.delete_outline,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 12),
                Text(t('Delete chat', 'Удалить чат')),
              ],
            ),
          ),
      ],
    );
    if (!mounted || !_sameAccount) return;
    if (action == 'rename') {
      await showRenamePeerDialog(context, widget.service, chatId);
      return;
    }
    if (action == 'folders') {
      await showChatFolderPicker(context, widget.service, chatId);
      return;
    }
    if (action != 'delete') return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(t('Delete chat?', 'Удалить чат?')),
        content: Text(
          t(
            'Delete "$name" and its message history from this device? '
                'New messages will bring the chat back. This cannot be undone.\n\n'
                'Downloaded files stay in Data and Storage. Unfinished downloads stop unless another chat uses them.',
            'Удалить «$name» и его историю на этом устройстве? При получении нового сообщения чат появится снова. Восстановить историю нельзя.\n\n'
                'Скачанные файлы останутся в разделе «Данные и память». Незавершённые загрузки остановятся, если файлы не используются в других чатах.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('Cancel', 'Отмена')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('Delete', 'Удалить')),
          ),
        ],
      ),
    );
    if (!mounted ||
        !_sameAccount ||
        confirmed != true ||
        generation != widget.service.runtimeGeneration) {
      return;
    }
    if (!widget.service.deleteChat(chatId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Failed to delete chat. Try again.',
              'Не удалось удалить чат. Повторите попытку.',
            ),
          ),
        ),
      );
      return;
    }
    setState(() {
      _hiddenChatIds = {..._hiddenChatIds, chatId};
      _deletedSearchResults.add(chatId);
      _lastMessages.remove(chatId);
      _loadedMessagePreviews.remove(chatId);
      _previewVersions[chatId] = ++_previewVersion;
      _previewErrors.remove(chatId);
    });
    widget.service.forgetMessagePreview(chatId);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          t(
            'Chat deleted. Downloads kept.',
            'Чат удалён. Скачанные файлы сохранены.',
          ),
        ),
        action: SnackBarAction(
          label: t('Manage files', 'Файлы'),
          onPressed: () {
            if (!mounted ||
                !_sameAccount ||
                generation != widget.service.runtimeGeneration) {
              return;
            }
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => FileStorageScreen(
                  service: widget.service,
                  chunks: false,
                  detachedOnly: true,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _InviteDialog extends StatefulWidget {
  final MessengerService service;
  final String groupUid;
  const _InviteDialog({required this.service, required this.groupUid});

  @override
  State<_InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<_InviteDialog> {
  List<Peer> _peers = [];
  final _searchCtrl = TextEditingController();
  bool _inviting = false;
  String? _error;
  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);
  StreamSubscription<List<Peer>>? _peersSub;

  @override
  void initState() {
    super.initState();
    _peers = _contacts(widget.service.getPeers());
    _peersSub = widget.service.peersStream.listen((peers) {
      if (mounted) setState(() => _peers = _contacts(peers));
    });
  }

  @override
  void dispose() {
    _peersSub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  List<Peer> _contacts(List<Peer> all) {
    final query = _searchCtrl.text.trim();
    final peers = query.isNotEmpty ? widget.service.searchPeers(query) : all;
    return peers
        .where((peer) => peer.key != widget.service.currentPeerKey)
        .toList();
  }

  void _search(String _) {
    setState(() {
      _error = null;
      _peers = _contacts(widget.service.peers);
    });
  }

  Future<void> _invite(Peer peer) async {
    if (_inviting) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _inviting = true;
    });
    final generation = widget.service.runtimeGeneration;
    var ok = false;
    try {
      // Let the dialog paint the busy state before enqueueing the invitation.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || generation != widget.service.runtimeGeneration) return;
      ok = widget.service.inviteToGroup(widget.groupUid, peer.key);
    } catch (_) {
      ok = false;
    } finally {
      if (mounted) {
        setState(() {
          _inviting = false;
          if (!ok) {
            _error = _t(
              'Could not send invitation. Try again.',
              'Не удалось отправить приглашение. Повторите попытку.',
            );
          }
        });
      }
    }
    if (ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _t(
              'Invited ${peer.displayName}',
              'Приглашение для ${peer.displayName} отправлено',
            ),
          ),
        ),
      );
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return AlertDialog(
      semanticLabel: _t('Invite to group', 'Пригласить в группу'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
      backgroundColor: colorScheme.surface,
      content: SizedBox(
        width: 440,
        // The title, input and error must share the same viewport with the
        // contacts when the keyboard leaves less than a full row of space.
        child: CustomScrollView(
          shrinkWrap: true,
          primary: false,
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 20),
                  Semantics(
                    header: true,
                    child: Text(
                      _t('Invite to group', 'Пригласить в группу'),
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _searchCtrl,
                    decoration: InputDecoration(
                      hintText: widget.service.appearanceSettings.text(
                        'Search local peers or paste a peer link',
                        'Поиск локальных пиров или ссылка на пир',
                      ),
                      prefixIcon: const Icon(Icons.search),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(28),
                      ),
                      filled: true,
                      fillColor: colorScheme.surfaceContainerHighest.withValues(
                        alpha: 0.4,
                      ),
                    ),
                    onChanged: _search,
                  ),
                  const SizedBox(height: 8),
                  if (_error case final error?)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        error,
                        style: TextStyle(color: colorScheme.error),
                      ),
                    ),
                ],
              ),
            ),
            if (_inviting)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                ),
              )
            else
              SliverList.builder(
                itemCount: _peers.length,
                itemBuilder: (_, i) {
                  final p = _peers[i];
                  return ListTile(
                    leading: CircleAvatar(
                      backgroundColor: p.online
                          ? Colors.green
                          : Colors.grey[400],
                      child: Text(
                        p.displayName.isNotEmpty
                            ? p.displayName.characters.first.toUpperCase()
                            : '?',
                      ),
                    ),
                    title: Text(p.displayName),
                    onTap: () => _invite(p),
                  );
                },
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_t('Cancel', 'Отмена')),
        ),
      ],
    );
  }
}

class ChatScreen extends StatelessWidget {
  final MessengerService service;
  final String peerId;
  final String peerName;
  final bool isGroup;
  const ChatScreen({
    super.key,
    required this.service,
    required this.peerId,
    required this.peerName,
    this.isGroup = false,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service.drafts,
    builder: (_, _) {
      final draft = service.chatDraft(peerId);
      // A different chat or account must start with new history, selection,
      // undo stack, focus and outstanding callbacks.
      return _ChatView(
        key: ValueKey((service.account.value, draft)),
        screen: this,
        draft: draft,
      );
    },
  );
}

class _ChatView extends StatefulWidget {
  const _ChatView({super.key, required this.screen, required this.draft});
  final ChatScreen screen;
  final ChatDraft draft;
  MessengerService get service => screen.service;
  String get peerId => screen.peerId;
  String get peerName => screen.peerName;
  bool get isGroup => screen.isGroup;

  @override
  State<_ChatView> createState() => _ChatScreenState();
}

enum _MessageAction { edit, reply, forward, copy, createSticker, delete, retry }

class _ChatScreenState extends State<_ChatView> with WidgetsBindingObserver {
  ChatDraft get _draft => widget.draft;
  TextEditingController get _msgCtrl => _draft.input;
  final _msgFocus = FocusNode();
  final _scrollCtrl = ScrollController(keepScrollOffset: false);
  List<ChatMessage> _msgs = [];
  final _pendingMessageEdits = <String, ChatMessage>{};
  final _retrying = <String>{};
  final _pendingReads = <String, ChatMessage>{};
  // Keep the reversed list unchanged while reading older messages. Inserting
  // variable-height rows at index zero would move the visible conversation.
  final _arrivals = <String, ChatMessage>{};
  bool _atLatest = true;
  static const double _followDistance = 56;

  bool _loading = true;
  bool _loadingMore = false;
  bool _historyReady = false;
  bool _historyError = false;
  String? _nextCursor;
  late final Object _account = widget.service.account.value;
  static const int _pageSize = 64;
  StreamSubscription<AppEvent>? _eventSub;
  List<DraftFile> get _attachedFiles => _draft.files;
  bool _picking = false;
  bool _covered = false;
  AttachmentBatch? _otherBatch;
  AttachmentBatch? get _sending => _draft.sending ?? _otherBatch;
  bool get _blocked =>
      _sending != null || _picking || _draft.checking || _draft.unavailable;
  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);

  void _notice(String text, {bool? showCloseIcon}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          showCloseIcon: showCloseIcon,
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 72),
          content: Text(text, maxLines: 3, overflow: TextOverflow.ellipsis),
        ),
      );
  }

  ChatMessage? get _replyingTo => _draft.reply;
  final Set<String> _deletedMessageIds = {};

  Future<bool> _openMessageLink(String url) async {
    final link = PeerLink.tryParse(url);
    if (link == null) return PlatformService.openUrl(url);
    final self = link.peerKey == widget.service.currentPeerKey;
    final chatId = self ? savedMessagesChatId : link.peerKey;
    if (chatId == widget.peerId) return true;
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => ChatScreen(
            service: widget.service,
            peerId: chatId,
            peerName: self ? widget.service.savedMessagesName : link.login,
          ),
        ),
      ),
    );
    return true;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _draft.addListener(_draftChanged);
    unawaited(_draft.checkFiles(opening: true));
    _loadHistory();
    _eventSub = widget.service.events.listen(_onEvent);
    _scrollCtrl.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateChatVisibility();
    // A previous route can remain mounted while a linked chat is in front.
    final covered = !(ModalRoute.isCurrentOf(context) ?? true);
    if (!covered) {
      final returning = _covered;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _markReadIfVisible();
        if (returning && !_picking) unawaited(_draft.checkFiles());
      });
    }
    _covered = covered;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _updateChatVisibility();
    if (state == AppLifecycleState.resumed) {
      _markReadIfVisible();
      if (!_picking) unawaited(_draft.checkFiles());
    }
  }

  void _draftChanged() {
    if (mounted) setState(() {});
  }

  void _updateChatVisibility() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final foreground =
        lifecycle == null || lifecycle == AppLifecycleState.resumed;
    if (_historyReady &&
        _atLatest &&
        foreground &&
        (ModalRoute.isCurrentOf(context) ?? true)) {
      widget.service.activeChat.show(this, widget.peerId);
    } else {
      widget.service.activeChat.hide(this);
    }
  }

  void _markReadIfVisible() {
    if (!mounted ||
        !_historyReady ||
        !_atLatest ||
        _account != widget.service.account.value) {
      return;
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    widget.service.markChatRead(widget.peerId);
    if (_pendingReads.isNotEmpty) {
      final messages = _pendingReads.values.toList();
      _pendingReads.clear();
      unawaited(
        widget.service.acknowledgeReadMessages(widget.peerId, messages),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.service.activeChat.hide(this);
    _otherBatch?.stopping = true;
    _draft.removeListener(_draftChanged);
    _draft.detach();
    _msgFocus.dispose();
    _scrollCtrl.dispose();
    _eventSub?.cancel();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.minScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send() async {
    if (_blocked) return;
    _msgFocus.requestFocus();
    // Keep the composer active after clearing a reply or attachment rebuilds
    // the input area, including sends from Enter and the soft keyboard.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (ModalRoute.isCurrentOf(context) ?? true)) {
        _msgFocus.requestFocus();
      }
    });
    final t = _msgCtrl.text.trim();
    if (t.isEmpty && _attachedFiles.isEmpty) return;

    final text = _replyingTo == null ? t : _replyText(_replyingTo!, t);

    if (_attachedFiles.isEmpty) {
      final ok = widget.service.sendMessage(
        widget.peerId,
        text,
        replyToMessageId: _replyingTo?.msgId,
      );
      if (ok) {
        _draft.clear();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.service.lastSendError ??
                  _t(
                    'Failed to queue message',
                    'Не удалось поставить сообщение в очередь',
                  ),
            ),
          ),
        );
      }
      return;
    }

    final generation = widget.service.runtimeGeneration;
    final batch = await _draft.send(widget.service, text);
    if (!mounted || generation != widget.service.runtimeGeneration) return;
    final unsent = batch.items.where((item) => !item.persisted).toList();
    _notice(
      [
        if (batch.queuedCount > 0)
          _t(
            '${batch.queuedCount} file(s) queued',
            'В очереди файлов: ${batch.queuedCount}',
          ),
        if (batch.savedCount > 0)
          _t(
            '${batch.savedCount} saved but not queued. Tap the failed message to retry.',
            'Сохранено, но не отправлено: ${batch.savedCount}. Нажмите на сообщение для повтора.',
          ),
        if (unsent.isNotEmpty)
          _t(
            '${unsent.length} still attached',
            'Осталось в редакторе: ${unsent.length}',
          ),
        if (unsent.isNotEmpty && unsent.first.result != null)
          unsent.first.result!.error,
      ].join(' · '),
    );
  }

  Future<bool> _sendBatch(String target, AttachmentBatch batch) async {
    if (_sending != null) return false;
    final service = widget.service;
    final generation = service.runtimeGeneration;
    try {
      await batch.run(
        service,
        target,
        () => setState(() => _otherBatch = batch),
      );
    } finally {
      if (mounted) setState(() => _otherBatch = null);
    }
    return mounted && service.runtimeGeneration == generation;
  }

  bool _sendSticker(String sticker) {
    final text = _replyingTo == null
        ? sticker
        : _replyText(_replyingTo!, sticker);
    final ok = widget.service.sendMessage(
      widget.peerId,
      text,
      replyToMessageId: _replyingTo?.msgId,
    );
    if (ok && _replyingTo != null) {
      _draft.reply = null;
    }
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _t('Failed to send sticker', 'Не удалось отправить стикер'),
          ),
        ),
      );
    }
    return ok;
  }

  String _messagePreview(ChatMessage message) {
    return message.localizedPreview(_t);
  }

  String _replyText(ChatMessage message, String body) {
    return FormattedMessageText.encodeReply(
      author: _messageAuthorForFormatting(message),
      preview: _messagePreview(message),
      body: body,
    );
  }

  String _messageAuthorForFormatting(ChatMessage message) {
    // Reply/forward metadata leaves this device; private names are for rendering only.
    if (message.from == widget.service.currentUserId) {
      return widget.service.currentUsername ?? message.from;
    }
    for (final peer in widget.service.peers) {
      if (peer.key == message.from || peer.login == message.from) {
        return peer.displayLogin;
      }
    }
    return message.from.split(':').first;
  }

  void _startReply(ChatMessage message) {
    _draft.reply = message;
    _msgFocus.requestFocus();
  }

  Future<void> _forwardMessage(ChatMessage message) async {
    if (_sending != null) return;
    final generation = widget.service.runtimeGeneration;
    final target = await chooseForwardTarget(context, widget.service);
    if (target == null ||
        !mounted ||
        generation != widget.service.runtimeGeneration) {
      return;
    }
    final parsed = FormattedMessageText.parse(message.text);
    final author = parsed.forwardedFrom ?? _messageAuthorForFormatting(message);
    final text = FormattedMessageText.forward(
      author: author,
      body: parsed.body,
    );
    if (message.files.isEmpty) {
      final saved = widget.service.sendMessage(target.id, text);
      final result = widget.service.lastMessageResult;
      _notice(
        saved && result?.queued == false
            ? _t(
                'Saved in the destination chat. Retry the failed message there.',
                'Сохранено в чате получателя. Повторите отправку из этого чата.',
              )
            : saved
            ? _t('Message forwarded', 'Сообщение переслано')
            : _t('Failed to forward message', 'Не удалось переслать сообщение'),
      );
      return;
    }
    final batch = AttachmentBatch([
      for (final (index, file) in message.files.indexed)
        AttachmentTransfer(
          file,
          index == 0
              ? text
              : FormattedMessageText.forward(
                  author: author,
                  body: '[Attachment]',
                ),
        ),
    ]);
    while (mounted && widget.service.runtimeGeneration == generation) {
      if (!await _sendBatch(target.id, batch)) return;
      if (batch.done) {
        _notice(
          _t(
            'Message forwarded to ${target.name}',
            'Переслано в ${target.name}',
          ),
        );
        return;
      }
      if (!mounted ||
          !await confirmFailedForwards(context, target.name, batch, _t)) {
        return;
      }
    }
  }

  Future<void> _showMessageMenu(ChatMessage message, Offset position) async {
    final body = FormattedMessageText.parse(message.text).body;
    final own = widget.service.isOwnMessage(message);
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final action = await showMenu<_MessageAction>(
      context: context,
      position: RelativeRect.fromRect(
        overlay.globalToLocal(position) & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        if (own && message.sendFailed)
          PopupMenuItem(
            enabled: false,
            child: Text(
              _failureLabel(message),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (own && !message.isHidden && message.msgId.isNotEmpty)
          PopupMenuItem(
            value: _MessageAction.edit,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.edit_outlined),
              title: Text(_t('Edit', 'Редактировать')),
            ),
          ),
        if (body.trim().isNotEmpty)
          PopupMenuItem(
            value: _MessageAction.copy,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.copy_outlined),
              title: Text(_t('Copy text', 'Скопировать текст')),
            ),
          ),
        if (message.sendFailed && own) ...[
          PopupMenuItem(
            value: _MessageAction.delete,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.delete_outline),
              title: Text(_t('Delete', 'Удалить')),
            ),
          ),
          PopupMenuItem(
            value: _MessageAction.retry,
            enabled: _sending == null,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.refresh),
              title: Text(_t('Retry', 'Переотправить')),
            ),
          ),
        ] else ...[
          PopupMenuItem(
            value: _MessageAction.reply,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.reply),
              title: Text(_t('Reply', 'Ответить')),
            ),
          ),
          PopupMenuItem(
            value: _MessageAction.forward,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.forward),
              title: Text(_t('Forward', 'Переслать')),
            ),
          ),
          if (body.trim().isNotEmpty)
            PopupMenuItem(
              value: _MessageAction.createSticker,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.add_reaction_outlined),
                title: Text(
                  _t(
                    'Create sticker from message',
                    'Создать стикер из сообщения',
                  ),
                ),
              ),
            ),
        ],
      ],
    );
    if (!mounted) return;
    switch (action) {
      case _MessageAction.edit:
        await _editMessage(message);
      case _MessageAction.reply:
        _startReply(message);
      case _MessageAction.forward:
        await _forwardMessage(message);
      case _MessageAction.copy:
        try {
          await Clipboard.setData(ClipboardData(text: body));
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(_t('Text copied', 'Текст скопирован'))),
          );
        } catch (_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                _t('Could not copy text', 'Не удалось скопировать текст'),
              ),
            ),
          );
        }
      case _MessageAction.createSticker:
        await _createStickerFromMessage(message);
      case _MessageAction.delete:
        if (widget.service.deleteFailedMessage(widget.peerId, message.msgId)) {
          _removeMessage(message.msgId);
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                _t('Could not delete message', 'Не удалось удалить сообщение'),
              ),
            ),
          );
        }
      case _MessageAction.retry:
        await _retryMessage(message);
      case null:
        break;
    }
  }

  Future<void> _retryMessage(ChatMessage message) async {
    final id = message.msgId;
    // The menu may still be open when a late confirmation or edit arrives.
    final latest = _msgs.where((row) => row.msgId == id).firstOrNull;
    if (id.isEmpty ||
        !identical(message, latest) ||
        !message.sendFailed ||
        !_retrying.add(id)) {
      return;
    }
    try {
      ChatMessage? updated;
      if (message.files.isEmpty) {
        updated = widget.service.retryMessage(id);
      } else {
        final transfer = AttachmentTransfer(
          message.files.first,
          message.text,
          retryId: id,
        );
        if (!await _sendBatch(widget.peerId, AttachmentBatch([transfer]))) {
          return;
        }
        if (!mounted || widget.service.account.value != _account) return;
        if (transfer.queued) updated = transfer.result?.message;
      }
      if (updated != null && updated.msgId == id) {
        _appendMessage(updated);
      } else if (_msgs.any((row) => identical(row, message))) {
        _notice(
          _t(
            'Could not queue the retry',
            'Не удалось повторно поставить сообщение в очередь',
          ),
          showCloseIcon: true,
        );
      }
    } finally {
      _retrying.remove(id);
    }
  }

  Future<void> _editMessage(ChatMessage message) async {
    final updated = await showDialog<ChatMessage>(
      context: context,
      builder: (context) =>
          _MessageEditDialog(service: widget.service, message: message),
    );
    if (mounted && updated != null) _appendMessage(updated, edited: true);
  }

  void _showStickers() {
    FocusScope.of(context).unfocus();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) =>
          StickerPicker(library: widget.service.stickers, onSend: _sendSticker),
    );
  }

  Future<void> _createStickerFromMessage(ChatMessage message) async {
    await showStickerEditor(
      context: context,
      library: widget.service.stickers,
      initialText: FormattedMessageText.parse(message.text).body,
    );
  }

  Future<void> _pickFile() async {
    if (_picking || _sending != null) return;
    final generation = widget.service.runtimeGeneration;
    final chat = widget.peerId;
    setState(() => _picking = true);
    try {
      final result = await FilePicker.pickFiles(allowMultiple: true);
      if (!mounted ||
          generation != widget.service.runtimeGeneration ||
          chat != widget.peerId ||
          result == null ||
          result.files.isEmpty) {
        return;
      }
      final files = [
        for (final file in result.files)
          if (file.path != null && file.path!.trim().isNotEmpty)
            DraftFile(path: file.path!, name: file.name),
      ];
      _draft.addFiles(files);
      final skipped = result.files.length - files.length;
      if (skipped > 0) {
        _notice(
          _t(
            '$skipped file(s) have no local path. Save a copy and try again.',
            'Нет локального пути для $skipped файлов. Сохраните копию и попробуйте снова.',
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        _notice(
          _t(
            'Could not select files. Try again.',
            'Не удалось выбрать файлы. Повторите попытку.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _discardDraft() async {
    if (_picking || _sending != null || _draft.empty) return;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_t('Discard draft?', 'Сбросить черновик?')),
        content: Text(
          _t(
            'Clear the text, reply and selected attachments in this chat? Files on this device are kept.',
            'Убрать текст, цитату и выбранные вложения из этого чата? Файлы останутся на устройстве.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_t('Cancel', 'Отмена')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(_t('Discard', 'Сбросить')),
          ),
        ],
      ),
    );
    if (mounted && discard == true && _sending == null) _draft.clear();
  }

  void _invite() {
    showDialog(
      context: context,
      builder: (ctx) =>
          _InviteDialog(service: widget.service, groupUid: widget.peerId),
    );
  }

  String _peerNameForDisplay(String identity) {
    if (widget.service.isOwnIdentity(identity, chatId: widget.peerId)) {
      return 'You';
    }
    return _peerLoginForDisplay(
      widget.service.peers,
      identity,
      preferredKey: widget.isGroup ? null : widget.peerId,
    );
  }

  bool _isImageFile(String filename) {
    final ext = filename.split('.').last.toLowerCase();
    return ['jpg', 'jpeg', 'png', 'gif', 'bmp', 'webp'].contains(ext);
  }

  Widget _buildFileRow(FileMeta f, bool own, ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openFile(f),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.attach_file,
                size: 14,
                color: own ? colorScheme.onPrimary : colorScheme.onSurface,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  f.filename.isNotEmpty ? f.filename : '[file]',
                  style: TextStyle(
                    fontSize: 13,
                    color: own ? colorScheme.onPrimary : colorScheme.onSurface,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
              _fileActions(f, own, colorScheme),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openFile(FileMeta file) async {
    final service = widget.service;
    final generation = service.runtimeGeneration;
    try {
      final path = await service.localFilePath(file);
      if (!mounted || service.runtimeGeneration != generation) return;
      if (path == null) {
        await showAttachmentDetails(context, service, file);
        return;
      }
      if (!await PlatformService.openFile(path) && mounted) {
        _notice(
          _t('No app could open this file', 'Не удалось открыть этот файл'),
        );
      }
    } catch (_) {
      if (mounted) await showAttachmentDetails(context, service, file);
    }
  }

  Widget _fileActions(FileMeta file, bool own, ColorScheme colors) =>
      IconButton(
        visualDensity: VisualDensity.compact,
        iconSize: 18,
        tooltip: _t('File details', 'Сведения о файле'),
        icon: Icon(
          Icons.more_vert,
          color: own ? colors.onPrimary : colors.onSurface,
        ),
        onPressed: () => showAttachmentDetails(context, widget.service, file),
      );

  void _onEvent(AppEvent e) {
    if (e is PeersEvent) {
      if (mounted) setState(() {});
      return;
    }
    if (e is FilesRemovedEvent) {
      for (final path in e.paths.values) {
        unawaited(FileImage(File(path)).evict());
      }
      if (mounted) setState(() {});
      return;
    }
    if (e is MessageDeletedEvent && e.chatId == widget.peerId) {
      _removeMessage(e.msgId);
      return;
    }
    if (e is MessageEvent) {
      final msg = e.message;
      if (msg.chatId.isEmpty) {
        unawaited(_appendLegacyEventIfCurrent(msg));
        return;
      }
      if (msg.chatId != widget.peerId) return;
      _appendMessage(msg, edited: e.edited);
    } else if (e is FileReadyEvent &&
        _msgs.any(
          (message) => message.files.any((file) => file.fileId == e.fileId),
        )) {
      setState(() {});
    }
  }

  void _appendMessage(ChatMessage message, {bool edited = false}) {
    if (!mounted ||
        message.isHidden ||
        _deletedMessageIds.contains(message.msgId)) {
      return;
    }
    final waiting = _arrivals[message.msgId];
    if (waiting != null) {
      if (message.shouldReplace(waiting)) {
        _arrivals[message.msgId] = message;
      }
      return;
    }
    final existing = message.msgId.isEmpty
        ? -1
        : _msgs.indexWhere((item) => item.msgId == message.msgId);
    if (existing >= 0) {
      // A delayed failure event must not undo a successful retry.
      if (message.shouldReplace(_msgs[existing])) {
        setState(() => _msgs[existing] = message);
      }
      return;
    }
    if (edited) {
      if (_loading ||
          _loadingMore ||
          message.delivery != null ||
          message.groupInvitation != null) {
        final pending = _pendingMessageEdits[message.msgId];
        if (pending == null || message.shouldReplace(pending)) {
          _pendingMessageEdits[message.msgId] = message;
          // Keep the most recent out-of-order status events bounded when
          // many old outgoing messages expire together.
          if (_pendingMessageEdits.length > 2 * _pageSize) {
            _pendingMessageEdits.remove(_pendingMessageEdits.keys.first);
          }
        }
      }
      return;
    }
    final pending = _pendingMessageEdits.remove(message.msgId);
    final latest = pending != null && pending.shouldReplace(message)
        ? pending
        : message;
    _pendingReads[message.msgId] = latest;
    if (!_atLatest && !widget.service.isOwnMessage(message)) {
      setState(
        () =>
            _arrivals[message.msgId.isEmpty
                    ? 'legacy-${_arrivals.length}'
                    : message.msgId] =
                latest,
      );
      return;
    }
    setState(() {
      _msgs.add(latest);
      _msgs.sort(ChatMessage.compareHistory);
    });
    _markReadIfVisible();
    _scrollToBottom();
  }

  void _removeMessage(String msgId) {
    if (!mounted) return;
    setState(() {
      _deletedMessageIds.add(msgId);
      _pendingReads.remove(msgId);
      _arrivals.remove(msgId);
      _pendingMessageEdits.remove(msgId);
      _msgs.removeWhere((message) => message.msgId == msgId);
      if (_replyingTo?.msgId == msgId) _draft.reply = null;
    });
  }

  Future<void> _appendLegacyEventIfCurrent(ChatMessage eventMessage) async {
    if (eventMessage.msgId.isEmpty) return;
    final session = _account;
    try {
      final page = await widget.service.getHistoryPage(
        widget.peerId,
        limit: _pageSize,
      );
      if (!mounted || session != widget.service.account.value) return;
      final matching = page.messages.where(
        (m) => m.msgId == eventMessage.msgId,
      );
      if (matching.isNotEmpty) _appendMessage(matching.first);
    } catch (_) {
      // This is a best-effort match for an event without a chat ID. Never
      // append it to the wrong conversation or advance the history cursor.
    }
  }

  void _onScroll() {
    final atLatest = _scrollCtrl.position.extentBefore <= _followDistance;
    if (_atLatest != atLatest) {
      _atLatest = atLatest;
      if (_atLatest && _arrivals.isNotEmpty) {
        setState(() {
          _mergeHistory(_arrivals.values.toList());
          _arrivals.clear();
        });
        _scrollToBottom();
      }
      _updateChatVisibility();
      if (_atLatest) _markReadIfVisible();
    }
    if (_scrollCtrl.position.extentAfter <= 100 &&
        !_historyError &&
        !_loadingMore &&
        _nextCursor != null) {
      _loadHistory();
    }
  }

  void _mergeHistory(List<ChatMessage> history) {
    final byId = <String, ChatMessage>{};
    final legacy = <ChatMessage>[];
    for (final message in [...history, ..._msgs]) {
      if (message.isHidden || _deletedMessageIds.contains(message.msgId)) {
        continue;
      }
      if (message.msgId.isEmpty) {
        legacy.add(message);
        continue;
      }
      final pending = _pendingMessageEdits[message.msgId];
      final candidate = pending != null && pending.shouldReplace(message)
          ? pending
          : message;
      final existing = byId[message.msgId];
      if (existing == null || candidate.shouldReplace(existing)) {
        byId[message.msgId] = candidate;
      }
    }
    _pendingMessageEdits.removeWhere((id, _) => byId.containsKey(id));
    _msgs = [...legacy, ...byId.values]..sort(ChatMessage.compareHistory);
  }

  Future<void> _loadHistory() async {
    final session = _account;
    final cursor = _nextCursor;
    setState(() {
      _historyError = false;
      _loading = !_historyReady;
      _loadingMore = _historyReady;
    });
    final HistoryPage page;
    try {
      page = await widget.service.getHistoryPage(
        widget.peerId,
        limit: _pageSize,
        before: cursor,
      );
    } catch (_) {
      if (!mounted || session != widget.service.account.value) return;
      setState(() {
        _historyError = true;
        _loading = _loadingMore = false;
      });
      return;
    }
    if (!mounted || session != widget.service.account.value) return;
    setState(() {
      _mergeHistory(page.messages);
      for (final message in page.messages) {
        if (!_deletedMessageIds.contains(message.msgId)) {
          _pendingReads[message.msgId] = message;
        }
      }
      _nextCursor = page.nextCursor;
      _historyReady = true;
      _loading = _loadingMore = false;
    });
    // The reversed list grows at the far end, preserving the visible offset.
    _updateChatVisibility();
    _markReadIfVisible();
  }

  Widget _historyRetry() => Padding(
    padding: const EdgeInsets.all(8),
    child: Row(
      children: [
        const Icon(Icons.error_outline),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            _t('Could not load messages', 'Не удалось загрузить сообщения'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        TextButton(
          onPressed: _loadHistory,
          child: Text(_t('Retry', 'Повторить')),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.isGroup || widget.peerId == savedMessagesChatId
                  ? widget.peerName
                  : _peerLoginForDisplay(
                      widget.service.peers,
                      widget.peerId,
                      fallback: widget.peerName,
                    ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16),
            ),
            if (widget.isGroup)
              Text(
                _t('Group', 'Группа'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        centerTitle: false,
        bottom: MuninnConnectionIndicator(service: widget.service),
        actions: [
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _msgCtrl,
            builder: (_, _, _) => _draft.empty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: _t('Discard draft', 'Сбросить черновик'),
                    icon: const Icon(Icons.delete_sweep_outlined),
                    onPressed: _picking || _sending != null
                        ? null
                        : _discardDraft,
                  ),
          ),
          DownloadsButton(service: widget.service),
          if (!widget.isGroup && widget.peerId != savedMessagesChatId)
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: widget.service.appearanceSettings.text(
                'Rename peer',
                'Переименовать пир',
              ),
              onPressed: () =>
                  showRenamePeerDialog(context, widget.service, widget.peerId),
            ),
          if (widget.isGroup)
            IconButton(
              icon: const Icon(Icons.person_add),
              tooltip: _t('Invite to group', 'Пригласить в группу'),
              onPressed: _invite,
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            children: [
              if (_historyError)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: constraints.maxHeight * 0.4,
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    child: _historyRetry(),
                  ),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _msgs.isEmpty
                    ? _historyError
                          ? const SizedBox.shrink()
                          : _emptyChat(theme)
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          ListView.builder(
                            controller: _scrollCtrl,
                            // Anchor the latest message to the composer, including
                            // while the keyboard or a multiline input resizes it.
                            reverse: true,
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                            itemCount: _msgs.length + (_loadingMore ? 1 : 0),
                            findChildIndexCallback: (key) {
                              if (key is! ValueKey<String>) return null;
                              final index = _msgs.indexWhere(
                                (m) => m.msgId == key.value,
                              );
                              return index < 0
                                  ? null
                                  : _msgs.length - 1 - index;
                            },
                            itemBuilder: (_, i) {
                              if (i == _msgs.length) {
                                return const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 16),
                                  child: Center(
                                    child: SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  ),
                                );
                              }
                              final idx = _msgs.length - 1 - i;
                              final m = _msgs[idx];
                              final own = widget.service.isOwnMessage(m);
                              final startsDay =
                                  idx == 0 ||
                                  !DateUtils.isSameDay(
                                    _msgs[idx - 1].timestamp.toLocal(),
                                    m.timestamp.toLocal(),
                                  );
                              return Column(
                                key: m.msgId.isEmpty
                                    ? ObjectKey(m)
                                    : ValueKey(m.msgId),
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (startsDay)
                                    ChatDateSeparator(timestamp: m.timestamp),
                                  _interactiveMessage(
                                    m,
                                    own,
                                    theme,
                                    colorScheme,
                                  ),
                                ],
                              );
                            },
                          ),
                          if (_arrivals.isNotEmpty)
                            Positioned(
                              bottom: 8,
                              right: 12,
                              left: 12,
                              child: Center(
                                child: FilledButton.tonalIcon(
                                  key: const ValueKey('jump-to-new'),
                                  onPressed: _scrollToBottom,
                                  icon: const Icon(
                                    Icons.arrow_downward,
                                    size: 18,
                                  ),
                                  label: Text(
                                    _t(
                                      'New messages (${_arrivals.length})',
                                      'Новые сообщения (${_arrivals.length})',
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  // Leave space for the retry action even with an expanded
                  // multiline draft and a large software keyboard.
                  maxHeight:
                      constraints.maxHeight * (_historyError ? 0.55 : 0.84),
                ),
                child: SingleChildScrollView(
                  reverse: true,
                  primary: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_sending case final batch?)
                        AttachmentProgress(
                          batch: batch,
                          text: _t,
                          onStop: () => setState(() => batch.stopping = true),
                        ),
                      if (_attachedFiles.isNotEmpty)
                        _attachedFilesBar(colorScheme),
                      _inputBar(colorScheme),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyChat(ThemeData theme) {
    return Center(
      child: SingleChildScrollView(
        primary: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.chat_bubble_outline, size: 64, color: Colors.grey[400]),
            const SizedBox(height: 12),
            Text(
              _t('No messages yet', 'Сообщений пока нет'),
              style: TextStyle(color: Colors.grey[500], fontSize: 16),
            ),
            const SizedBox(height: 4),
            Text(
              _t(
                'Send a message to start the conversation',
                'Отправьте первое сообщение',
              ),
              style: TextStyle(color: Colors.grey[400], fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  String _failureLabel(ChatMessage message) => message.deliveryUnconfirmed
      ? _t(
          'The queue expired without confirmation. The recipient may already have this message.',
          'Срок отправки истёк без подтверждения. Возможно, сообщение уже получено.',
        )
      : _t('Not sent', 'Не отправлено');

  ({IconData icon, String label})? _deliveryStatus(ChatMessage message) {
    if (message.sendFailed) {
      return (
        icon: message.deliveryUnconfirmed
            ? Icons.help_outline_rounded
            : Icons.error_outline_rounded,
        label: _failureLabel(message),
      );
    }
    return switch (message.delivery) {
      MessageDelivery.queued => (
        icon: Icons.schedule_rounded,
        label: _t('Queued', 'В очереди'),
      ),
      MessageDelivery.registered => (
        icon: Icons.done_rounded,
        label: _t('Registered in the directory', 'Зарегистрировано в каталоге'),
      ),
      MessageDelivery.placed => (
        icon: Icons.cloud_done_outlined,
        label: _t('Copy stored', 'Копия размещена'),
      ),
      MessageDelivery.expiredUnconfirmed || null => null,
    };
  }

  Widget _messageTimestamp(ChatMessage message, bool own, ColorScheme colors) {
    final status = own ? _deliveryStatus(message) : null;
    final edited = message.editedAt == null ? null : _t('Edited', 'Изменено');
    final foreground = own ? colors.onPrimary : colors.onSurfaceVariant;
    final subtle = foreground.withValues(alpha: 0.7);
    final time = Text(
      _formatTime(message.timestamp),
      style: TextStyle(fontSize: 10, color: own ? subtle : foreground),
    );
    if (status == null && edited == null) return time;

    final row = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        if (edited != null)
          Icon(
            Icons.edit_outlined,
            size: 12,
            color: subtle,
            semanticLabel: edited,
          ),
        Flexible(
          child: FittedBox(fit: BoxFit.scaleDown, child: time),
        ),
        if (status != null)
          Icon(
            status.icon,
            size: 14,
            color: message.sendFailed
                ? foreground.withValues(alpha: 0.9)
                : subtle,
            semanticLabel: status.label,
          ),
      ],
    );
    // Failed bubbles handle taps and hover as a whole, including attachments.
    if (own && message.sendFailed) return row;
    return Tooltip(
      message: [?edited, ?status?.label].join(' · '),
      triggerMode: TooltipTriggerMode.tap,
      excludeFromSemantics: true,
      child: row,
    );
  }

  Widget _messageBubble(ChatMessage m, bool own, ColorScheme colorScheme) {
    final formatted = FormattedMessageText.parse(
      m.isGroupInvitation ? '' : m.text,
    );
    final borderRadius = BorderRadius.only(
      topLeft: const Radius.circular(18),
      topRight: const Radius.circular(18),
      bottomLeft: Radius.circular(own ? 18 : 4),
      bottomRight: Radius.circular(own ? 4 : 18),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Column(
        crossAxisAlignment: own
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (widget.isGroup && !own)
            Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 2),
              child: Text(
                _peerNameForDisplay(m.authorKey.isEmpty ? m.from : m.authorKey),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.primary,
                ),
              ),
            ),
          Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: own
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            children: [
              if (!own) const SizedBox(width: 8),
              Flexible(
                child: Container(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width * 0.72,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: own
                        ? colorScheme.primary
                        : colorScheme.surfaceContainerHigh,
                    borderRadius: borderRadius,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (formatted.reply case final reply?)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 7),
                          padding: const EdgeInsets.fromLTRB(9, 6, 9, 6),
                          decoration: BoxDecoration(
                            color: own
                                ? colorScheme.onPrimary.withValues(alpha: 0.12)
                                : colorScheme.primary.withValues(alpha: 0.09),
                            border: Border(
                              left: BorderSide(
                                width: 3,
                                color: own
                                    ? colorScheme.onPrimary
                                    : colorScheme.primary,
                              ),
                            ),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _peerNameForDisplay(reply.author),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: own
                                      ? colorScheme.onPrimary
                                      : colorScheme.primary,
                                ),
                              ),
                              Text(
                                reply.preview,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: own
                                      ? colorScheme.onPrimary.withValues(
                                          alpha: 0.85,
                                        )
                                      : colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (formatted.forwardedFrom case final author?)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.forward,
                                size: 14,
                                color: own
                                    ? colorScheme.onPrimary.withValues(
                                        alpha: 0.85,
                                      )
                                    : colorScheme.primary,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  _t(
                                    'Forwarded from ${_peerNameForDisplay(author)}',
                                    'Переслано от ${_peerNameForDisplay(author)}',
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: own
                                        ? colorScheme.onPrimary.withValues(
                                            alpha: 0.85,
                                          )
                                        : colorScheme.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (m.files.isNotEmpty)
                        ...m.files.map((f) {
                          final isImage = _isImageFile(f.filename);
                          final filePath = f.fileId.isEmpty
                              ? f.filePath
                              : widget.service.filePaths[f.fileId];
                          if (isImage &&
                              filePath != null &&
                              filePath.isNotEmpty) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: GestureDetector(
                                    onTap: () => _openFile(f),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxHeight:
                                              MediaQuery.sizeOf(
                                                context,
                                              ).height *
                                              0.6,
                                        ),
                                        child: Image.file(
                                          File(filePath),
                                          width:
                                              MediaQuery.sizeOf(context).width *
                                              0.6,
                                          fit: BoxFit.contain,
                                          errorBuilder: (_, _, _) =>
                                              Text(f.filename),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                _fileActions(f, own, colorScheme),
                              ],
                            );
                          }
                          return _buildFileRow(f, own, colorScheme);
                        }),
                      if (m.isGroupInvitation)
                        GroupInvitationCard(
                          key: ValueKey(m.msgId),
                          service: widget.service,
                          message: m,
                          onResolved: (result) =>
                              _appendMessage(result, edited: true),
                        )
                      else if (formatted.body.isNotEmpty)
                        Padding(
                          padding: EdgeInsets.only(
                            top: m.files.isNotEmpty ? 4 : 0,
                          ),
                          child: MessageMarkdownText(
                            translate: _t,
                            key: ValueKey(m.text),
                            text: formatted.body,
                            onOpenLink: _openMessageLink,
                            accentColor: own
                                ? colorScheme.onPrimary
                                : colorScheme.primary,
                            style: TextStyle(
                              color: own
                                  ? colorScheme.onPrimary
                                  : colorScheme.onSurface,
                            ),
                          ),
                        ),
                      const SizedBox(height: 4),
                      _messageTimestamp(m, own, colorScheme),
                    ],
                  ),
                ),
              ),
              if (own) const SizedBox(width: 8),
            ],
          ),
          if (m.replyMarkup case final markup?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox(
                width: MediaQuery.sizeOf(context).width * 0.72,
                child: InlineKeyboard(
                  key: ValueKey((m.msgId, m.revision, m.revisionId)),
                  sentLabel: _t('Command queued', 'Команда отправлена'),
                  markup: markup,
                  enabled: !own && !m.sendFailed && m.msgId.isNotEmpty,
                  onPressed: (row, column) {
                    var sent = false;
                    try {
                      sent = widget.service.sendCallback(
                        m.msgId,
                        row,
                        column,
                        expectedRevision: m.revision,
                        expectedRevisionId: m.revisionId,
                      );
                    } catch (_) {
                      sent = false;
                    }
                    if (!sent) {
                      _notice(
                        _t(
                          'Could not send command. Try again.',
                          'Не удалось отправить команду. Повторите попытку.',
                        ),
                      );
                    }
                    return sent;
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _interactiveMessage(
    ChatMessage message,
    bool own,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    Widget child = _messageBubble(message, own, colorScheme);
    if (message.isGroupInvitation) return child;
    final platform = theme.platform;
    Widget accessible(Widget bubble) => MessageActionsFocus(
      label: _t('Message actions', 'Действия с сообщением'),
      onOpen: (offset) => _showMessageMenu(message, offset),
      child: bubble,
    );

    if (message.sendFailed && own) {
      final failed = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => _showMessageMenu(message, details.globalPosition),
        onSecondaryTapUp: (details) =>
            _showMessageMenu(message, details.globalPosition),
        onLongPressStart: (details) =>
            _showMessageMenu(message, details.globalPosition),
        child: IgnorePointer(child: child),
      );
      return accessible(
        Tooltip(
          message: _failureLabel(message),
          triggerMode: TooltipTriggerMode.manual,
          excludeFromSemantics: true,
          child: failed,
        ),
      );
    }

    if (platform == TargetPlatform.android || platform == TargetPlatform.iOS) {
      child = GestureDetector(
        onLongPressStart: (details) =>
            _showMessageMenu(message, details.globalPosition),
        child: Dismissible(
          key: ValueKey(
            message.msgId.isNotEmpty
                ? message.msgId
                : '${message.from}-${message.timestamp.microsecondsSinceEpoch}-${message.text.hashCode}',
          ),
          direction: DismissDirection.endToStart,
          confirmDismiss: (_) async {
            _startReply(message);
            return false;
          },
          background: Container(
            margin: const EdgeInsets.symmetric(vertical: 3),
            padding: const EdgeInsets.only(right: 22),
            alignment: Alignment.centerRight,
            color: colorScheme.primaryContainer.withValues(alpha: 0.55),
            child: Icon(Icons.reply, color: colorScheme.onPrimaryContainer),
          ),
          child: SizedBox(width: double.infinity, child: child),
        ),
      );
    } else if (platform == TargetPlatform.linux ||
        platform == TargetPlatform.macOS ||
        platform == TargetPlatform.windows) {
      child = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapDown: (details) =>
            _showMessageMenu(message, details.globalPosition),
        child: child,
      );
    }

    return accessible(child);
  }

  Widget _attachedFilesBar(ColorScheme colorScheme) {
    // Surface inaccessible items even when the horizontal list is long.
    // Keep the original selection order when dispatching the files.
    final visible = _draft.unavailable
        ? [
            ..._attachedFiles.where((file) => file.unavailable),
            ..._attachedFiles.where((file) => !file.unavailable),
          ]
        : _attachedFiles;
    return Container(
      height: 52,
      padding: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(color: colorScheme.outlineVariant, width: 0.5),
        ),
      ),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: visible.length,
        itemBuilder: (_, i) {
          final f = visible[i];
          return Padding(
            padding: const EdgeInsets.only(right: 6, top: 8, bottom: 8),
            child: InputChip(
              avatar: Icon(
                _draft.checking
                    ? Icons.hourglass_top_outlined
                    : f.unavailable
                    ? Icons.error_outline
                    : Icons.insert_drive_file,
                size: 16,
              ),
              backgroundColor: f.unavailable
                  ? colorScheme.errorContainer
                  : null,
              label: Text(
                f.unavailable
                    ? _t('${f.name} · Unavailable', '${f.name} · Недоступен')
                    : f.name,
                style: const TextStyle(fontSize: 13),
              ),
              tooltip: f.unavailable
                  ? _t('Check file again', 'Проверить файл снова')
                  : null,
              onPressed: f.unavailable && !_draft.checking
                  ? _draft.checkFiles
                  : null,
              deleteIcon: const Icon(Icons.close, size: 16),
              onDeleted: _sending != null ? null : () => _draft.removeFile(f),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _inputBar(ColorScheme colorScheme) {
    return Container(
      key: const ValueKey('message-composer'),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 12),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(color: colorScheme.outlineVariant, width: 0.5),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_replyingTo case final message?)
            Container(
              margin: const EdgeInsets.fromLTRB(48, 0, 4, 8),
              padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.65,
                ),
                border: Border(
                  left: BorderSide(color: colorScheme.primary, width: 3),
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _peerNameForDisplay(
                            message.authorKey.isEmpty
                                ? message.from
                                : message.authorKey,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colorScheme.primary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          _messagePreview(message),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: _t('Cancel reply', 'Отменить ответ'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _draft.reply = null,
                  ),
                ],
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              IconButton(
                icon: const Icon(Icons.attach_file),
                tooltip: _t('Attach file', 'Прикрепить файл'),
                onPressed: _picking || _sending != null ? null : _pickFile,
              ),
              IconButton(
                icon: const Icon(Icons.emoji_emotions_outlined),
                tooltip: _t('Stickers', 'Стикеры'),
                onPressed: _showStickers,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: ListenableBuilder(
                  listenable: widget.service.messageInputSettings,
                  builder: (context, _) {
                    final sendOnEnter = widget.service.messageInputSettings
                        .sendOnEnter(Theme.of(context).platform);
                    return MessageInputShortcuts(
                      controller: _msgCtrl,
                      sendOnEnter: sendOnEnter,
                      onSend: _send,
                      child: MessageFormattingShortcuts(
                        controller: _msgCtrl,
                        child: TextField(
                          controller: _msgCtrl,
                          focusNode: _msgFocus,
                          contextMenuBuilder: (context, editableTextState) =>
                              MessageFormattingContextMenu(
                                translate: _t,
                                editableTextState: editableTextState,
                              ),
                          maxLines: 5,
                          minLines: 1,
                          keyboardType: TextInputType.multiline,
                          textInputAction: sendOnEnter
                              ? TextInputAction.send
                              : TextInputAction.newline,
                          decoration: InputDecoration(
                            hintText: _t(
                              'Type a message...',
                              'Введите сообщение…',
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(24),
                              borderSide: BorderSide.none,
                            ),
                            filled: true,
                            fillColor: colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.5),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                          ),
                          onEditingComplete: () {},
                          onSubmitted: sendOnEnter ? (_) => _send() : null,
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 4),
              TextFieldTapRegion(
                child: Tooltip(
                  message: _t('Send message', 'Отправить сообщение'),
                  child: FilledButton(
                    onPressed: _blocked ? null : _send,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(46, 46),
                      padding: const EdgeInsets.all(0),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(24),
                      ),
                    ),
                    child: const Icon(Icons.send, size: 20),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum _SettingsSection {
  profile,
  connection,
  general,
  updates,
  notifications,
  storage,
  appearance,
  language,
  stickers,
  folders,
}

class SettingsScreen extends StatefulWidget {
  final MessengerService service;
  final bool openUpdates;
  final UpdateCheck? initialUpdateCheck;
  final AppUpdateService? updateService;
  const SettingsScreen({
    super.key,
    required this.service,
    this.openUpdates = false,
    this.initialUpdateCheck,
    this.updateService,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late TextEditingController _uCtrl;
  String? _loginError;
  bool _transferDialogOpen = false;
  late String _messageChunkTtl;
  bool _saving = false;
  _SettingsSection? _section;
  _SettingsSection? _failedSave;
  bool _retryConnection = false;
  UpdateCheck? _updateCheck;
  AppUpdatesController? _updates;
  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);

  @override
  void initState() {
    super.initState();
    _loadProfile();
    if (widget.openUpdates) {
      _section = _SettingsSection.updates;
    }
    _updateCheck = widget.initialUpdateCheck;
  }

  void _loadProfile() {
    _failedSave = null;
    _loginError = null;
    final c = widget.service.config;
    _uCtrl = TextEditingController(text: c.username);
    _messageChunkTtl = c.chunkTtl;
  }

  Future<void> _restoreAccount({bool scan = false}) async {
    if (_saving || _transferDialogOpen) return;
    _transferDialogOpen = true;
    AccountTransferResult? result;
    try {
      String? key;
      if (scan) {
        key = await _scanAccountKey(context, widget.service);
        if (!mounted || key == null) return;
      }
      result = await showAccountTransfer(
        context,
        widget.service,
        scannedKey: key,
      );
    } finally {
      _transferDialogOpen = false;
    }
    if (!mounted || result == null || result == AccountTransferResult.failed) {
      return;
    }
    widget.service.refreshAccount();
    final old = _uCtrl;
    setState(_loadProfile);
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result == AccountTransferResult.restored
              ? _t('Account restored', 'Аккаунт восстановлен')
              : widget.service.appearanceSettings.accountReconnect,
        ),
      ),
    );
  }

  void _showUpdates(UpdateCheck? check) {
    setState(() {
      _section = _SettingsSection.updates;
      _updateCheck = check;
    });
  }

  @override
  void dispose() {
    _updates?.dispose();
    _uCtrl.dispose();
    super.dispose();
  }

  void _generateReloginKey() {
    final sig = widget.service.generateReloginSignature();
    if (sig == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _t('Failed to generate key', 'Не удалось создать ключ'),
          ),
        ),
      );
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_t('Relogin key', 'Ключ для входа')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(12),
                  child: QrImageView(
                    data: sig,
                    size: 280,
                    backgroundColor: Colors.white,
                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  _t(
                    'Scan this code or enter the key on your other device. Keep the key private.',
                    'Отсканируйте код или введите ключ на другом устройстве. Никому не передавайте ключ.',
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(_t('Show text key', 'Показать текстовый ключ')),
                  children: [
                    SelectableText(
                      sig,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(_t('Close', 'Закрыть')),
          ),
        ],
      ),
    );
  }

  void _sharePeer() {
    final link = PeerLink.fromPeerKey(widget.service.currentPeerKey);
    if (link == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _t(
              'Your peer link is unavailable. Please try again later.',
              'Ссылка на ваш пир недоступна. Попробуйте позже.',
            ),
          ),
        ),
      );
      return;
    }
    showDialog<void>(
      context: context,
      builder: (_) => SharePeerDialog(
        link: link,
        settings: widget.service.appearanceSettings,
      ),
    );
  }

  Future<void> _editRnsNetwork() async {
    final store = await RnsSettingsStore.open();
    RnsSettings? initial;
    try {
      initial = await store.load();
    } catch (_) {
      // A damaged settings file should not prevent editing the connection.
    }
    if (!mounted) return;
    final progress = ValueNotifier<String>(
      _t('Connecting to Reticulum…', 'Подключение к Reticulum…'),
    );
    RnsConnector? connector;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (routeContext) => RnsSetupScreen(
            text: _t,
            initial: initial,
            progress: progress,
            onCancel: () {
              progress.value = _t(
                'Cancelling search and restoring the previous connection…',
                'Отменяем поиск и восстанавливаем предыдущее подключение…',
              );
              connector?.cancel();
            },
            onConnect: (settings) async {
              connector = RnsConnector.forService(widget.service, store);
              await connector!.connect(
                settings,
                onStatus: (value) {
                  if (routeContext.mounted) progress.value = value;
                },
              );
              if (routeContext.mounted) Navigator.of(routeContext).pop();
            },
          ),
        ),
      );
    } finally {
      progress.dispose();
    }
    if (mounted) setState(() {});
  }

  Future<void> _save() async {
    if (_saving) return;
    final section = _section;
    if (section == _SettingsSection.profile) {
      final error = widget.service.appearanceSettings.accountLoginError(
        _uCtrl.text,
      );
      if (error != null) {
        setState(() {
          _loginError = error;
          _failedSave = null;
        });
        return;
      }
    }
    setState(() => _saving = true);
    bool ok;
    try {
      final current = widget.service.config;
      final updated = AppConfig(
        username: section == _SettingsSection.profile
            ? _uCtrl.text.trim()
            : current.username,
        muninnAddr: current.muninnAddr,
        chunkTtl: section == _SettingsSection.storage
            ? _messageChunkTtl
            : current.chunkTtl,
        dbPath: current.dbPath,
        rnsConfig: current.rnsConfig,
      );
      ok = await widget.service.saveRnsConfig(updated);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _failedSave = ok ? null : section;
      _retryConnection = !ok && !widget.service.isReady;
    });
    if (ok) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_t('Saved', 'Сохранено'))));
    }
  }

  Widget _saveButton(_SettingsSection section) {
    final retry = _failedSave == section;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (retry)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              _retryConnection
                  ? _t(
                      'Could not reconnect. Your changes are still in the form.',
                      'Не удалось подключиться. Изменения остались в форме.',
                    )
                  : _t(
                      'Could not save. Try again.',
                      'Не удалось сохранить. Повторите попытку.',
                    ),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        FilledButton.icon(
          onPressed: _saving ? null : _save,
          icon: Icon(retry ? Icons.refresh : Icons.save_outlined),
          label: Text(
            _saving
                ? _t('Saving…', 'Сохранение…')
                : retry && _retryConnection
                ? _t('Reconnect and retry', 'Подключиться и повторить')
                : retry
                ? _t('Retry', 'Повторить')
                : _t('Save', 'Сохранить'),
          ),
        ),
      ],
    );
  }

  String _sectionTitle(_SettingsSection section) => switch (section) {
    _SettingsSection.profile => _t('My Profile', 'Мой профиль'),
    _SettingsSection.connection => _t('Connection', 'Соединение'),
    _SettingsSection.general => _t('General', 'Общие настройки'),
    _SettingsSection.updates => _t('App updates', 'Обновления приложения'),
    _SettingsSection.notifications => _t(
      'Notifications and Sounds',
      'Уведомления и звуки',
    ),
    _SettingsSection.storage => _t('Data and Storage', 'Данные и память'),
    _SettingsSection.appearance => _t('Appearance', 'Оформление'),
    _SettingsSection.language => _t('Language', 'Язык'),
    _SettingsSection.stickers => _t('Stickers and Emoji', 'Стикеры и эмодзи'),
    _SettingsSection.folders => _t('Chat Folders', 'Папки чатов'),
  };

  static const _icons = [
    Icons.person,
    Icons.lan_outlined,
    Icons.settings_outlined,
    Icons.system_update,
    Icons.notifications_outlined,
    Icons.storage_outlined,
    Icons.brush_outlined,
    Icons.language,
    Icons.emoji_emotions_outlined,
    Icons.folder_outlined,
  ];
  static const _colors = [
    Color(0xfff44270),
    Color(0xff41bd62),
    Color(0xff3598ee),
    Color(0xff3598ee),
    Color(0xfff2544b),
    Color(0xff42bd64),
    Color(0xff36a8cb),
    Color(0xffba70d5),
    Color(0xfff5a000),
    Color(0xffbd73d8),
  ];

  Widget _menu(bool wide) => ListView(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
    children: [
      for (final section in _SettingsSection.values)
        Padding(
          padding: EdgeInsets.only(
            bottom: section == _SettingsSection.profile ? 22 : 4,
          ),
          child: ListTile(
            key: ValueKey('settings-${section.name}'),
            enabled: !_saving,
            selected: wide && (_section ?? _SettingsSection.general) == section,
            selectedColor: Theme.of(context).colorScheme.onPrimary,
            selectedTileColor: Theme.of(context).colorScheme.primary,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(26),
            ),
            leading: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: widget.service.appearanceSettings.colorfulMenu
                    ? _colors[section.index]
                    : widget.service.appearanceSettings.accent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(_icons[section.index], color: Colors.white, size: 21),
            ),
            title: Text(_sectionTitle(section)),
            trailing: section == _SettingsSection.language
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.service.appearanceSettings.language == 'ru'
                            ? 'Русский'
                            : 'English',
                        style: const TextStyle(fontSize: 12),
                      ),
                      const Icon(Icons.chevron_right, size: 18),
                    ],
                  )
                : const Icon(Icons.chevron_right, size: 18),
            onTap: () => setState(() => _section = section),
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service.appearanceSettings,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 820;
        final section = _section ?? (wide ? _SettingsSection.general : null);
        return PopScope(
          canPop: wide || _section == null,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !_saving) setState(() => _section = null);
          },
          child: Scaffold(
            appBar: AppBar(
              leading: !wide && _section != null
                  ? BackButton(
                      onPressed: _saving
                          ? null
                          : () => setState(() => _section = null),
                    )
                  : null,
              title: Text(
                !wide && section != null
                    ? _sectionTitle(section)
                    : _t('Settings', 'Настройки'),
              ),
              bottom: MuninnConnectionIndicator(service: widget.service),
            ),
            body: SafeArea(
              top: false,
              child: wide
                  ? Row(
                      children: [
                        SizedBox(width: 310, child: _menu(true)),
                        const VerticalDivider(width: 1),
                        Expanded(
                          child: _sectionBody(section!, showTitle: true),
                        ),
                      ],
                    )
                  : section == null
                  ? _menu(false)
                  : _sectionBody(section),
            ),
          ),
        );
      },
    ),
  );

  Widget _sectionBody(_SettingsSection section, {bool showTitle = false}) {
    final colorScheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          key: ValueKey('section-${section.name}'),
          padding: const EdgeInsets.all(24),
          children: [
            if (showTitle) ...[
              Text(
                _sectionTitle(section),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 24),
            ],
            if (section == _SettingsSection.profile) ...[
              _sectionHeader(
                _t('Account', 'Аккаунт'),
                Icons.person,
                colorScheme,
              ),
              const SizedBox(height: 8),
              TextField(
                key: ObjectKey(_uCtrl),
                controller: _uCtrl,
                enabled: !_saving,
                onChanged: (_) {
                  if (_loginError != null) setState(() => _loginError = null);
                },
                decoration: InputDecoration(
                  labelText: _t('Username', 'Логин'),
                  errorText: _loginError,
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 24),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.share_outlined),
                title: Text(_t('Share peer', 'Поделиться пиром')),
                subtitle: Text(
                  _t('Chat link and QR code', 'Ссылка на чат и QR-код'),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _sharePeer,
              ),
              const SizedBox(height: 24),
              _sectionHeader(
                _t('Relogin', 'Перенос аккаунта'),
                Icons.key,
                colorScheme,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _saving ? null : _generateReloginKey,
                      icon: const Icon(Icons.key, size: 18),
                      label: Text(_t('Generate key', 'Создать ключ')),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _saving ? null : _restoreAccount,
                      icon: const Icon(Icons.vpn_key, size: 18),
                      label: Text(_t('Apply key', 'Ввести ключ')),
                    ),
                  ),
                ],
              ),
              if (Platform.isAndroid) ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _saving
                        ? null
                        : () => _restoreAccount(scan: true),
                    icon: const Icon(Icons.qr_code_scanner, size: 18),
                    label: Text(
                      _t(
                        'Scan relogin QR code',
                        'Сканировать QR-код для входа',
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 24),
              _saveButton(section),
            ],
            if (section == _SettingsSection.connection) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.hub_outlined),
                title: Text(_t('RNS network', 'Сеть RNS')),
                subtitle: Text(widget.service.config.muninnAddr),
                trailing: const Icon(Icons.chevron_right),
                onTap: _saving ? null : _editRnsNetwork,
              ),
            ],
            if (section == _SettingsSection.general) ...[
              MessageInputSettingsTile(
                settings: widget.service.messageInputSettings,
              ),
            ],
            if (section == _SettingsSection.updates)
              AppUpdatesSection(
                text: _t,
                controller: _updates ??= AppUpdatesController(
                  service: widget.updateService,
                ),
                initialCheck: _updateCheck,
                checkOnOpen: widget.openUpdates,
              ),
            if (section == _SettingsSection.notifications) ...[
              NotificationSettingsPanel(
                preferences: widget.service.notificationPreferences,
                text: _t,
              ),
            ],
            if (section == _SettingsSection.storage) ...[
              StorageSettingsPanel(service: widget.service),
              const SizedBox(height: 24),
              DropdownButtonFormField<String>(
                initialValue: _messageChunkTtl,
                decoration: InputDecoration(
                  labelText: _t(
                    'Message chunk TTL',
                    'Срок хранения частей сообщений',
                  ),
                  border: const OutlineInputBorder(),
                  helperText: _t(
                    'This setting only affects message delivery. File chunks have a separate retention period.',
                    'Этот срок действует только для доставки сообщений. У чанков файлов отдельный срок хранения.',
                  ),
                  helperMaxLines: 5,
                ),
                items: [
                  DropdownMenuItem(
                    value: '1d',
                    child: Text(_t('1 day', '1 день')),
                  ),
                  DropdownMenuItem(
                    value: '1w',
                    child: Text(_t('1 week', '1 неделя')),
                  ),
                  DropdownMenuItem(
                    value: '1m',
                    child: Text(_t('1 month', '1 месяц')),
                  ),
                ],
                onChanged: _saving
                    ? null
                    : (v) => setState(() => _messageChunkTtl = v!),
              ),
              const SizedBox(height: 24),
              _saveButton(section),
            ],
            if (section == _SettingsSection.appearance)
              AppearanceSettingsPanel(
                settings: widget.service.appearanceSettings,
              ),
            if (section == _SettingsSection.language)
              AppearanceSettingsPanel(
                settings: widget.service.appearanceSettings,
                languageOnly: true,
              ),
            if (section == _SettingsSection.stickers) ...[
              Text(
                _t(
                  'Manage your sticker collection',
                  'Управление коллекцией стикеров',
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 440,
                child: StickerPicker(
                  library: widget.service.stickers,
                  onSend: (text) {
                    showStickerEditor(
                      context: context,
                      library: widget.service.stickers,
                      initialText: text,
                    );
                    return false;
                  },
                ),
              ),
            ],
            if (section == _SettingsSection.folders)
              ListTile(
                leading: const Icon(Icons.folder_copy_outlined),
                title: Text(
                  _t('Manage chat folders', 'Управление папками чатов'),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ChatFoldersScreen(service: widget.service),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String label, IconData icon, ColorScheme colorScheme) {
    return Row(
      children: [
        Icon(icon, size: 18, color: colorScheme.primary),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: colorScheme.primary,
          ),
        ),
      ],
    );
  }
}

Future<String?> _scanAccountKey(
  BuildContext context,
  MessengerService service,
) => Navigator.of(context).push<String>(
  MaterialPageRoute(
    builder: (_) => _ReloginQrScannerScreen(service.appearanceSettings.text),
  ),
);

class _ReloginQrScannerScreen extends StatefulWidget {
  const _ReloginQrScannerScreen(this.text);
  final String Function(String, String) text;

  @override
  State<_ReloginQrScannerScreen> createState() =>
      _ReloginQrScannerScreenState();
}

class _ReloginQrScannerScreenState extends State<_ReloginQrScannerScreen> {
  final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );
  bool _resultReturned = false;

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_resultReturned) return;
    String? value;
    for (final barcode in capture.barcodes) {
      final candidate = barcode.rawValue?.trim();
      if (candidate != null && candidate.isNotEmpty) {
        value = candidate;
        break;
      }
    }
    if (value == null) return;

    _resultReturned = true;
    try {
      await _controller.stop();
    } on MobileScannerException {
      // Disposing the route also releases the camera.
    }
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(value);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.text('Scan relogin QR code', 'Сканировать QR-код для входа'),
        ),
      ),
      body: SafeArea(
        top: false,
        child: Stack(
          fit: StackFit.expand,
          children: [
            MobileScanner(
              controller: _controller,
              onDetect: _onDetect,
              errorBuilder: (_, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    widget.text(
                      'Could not open the camera. Check permissions or enter the key manually.',
                      'Не удалось открыть камеру. Проверьте разрешения или введите ключ вручную.',
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
            IgnorePointer(
              child: Center(
                child: Container(
                  width: 260,
                  height: 260,
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white, width: 3),
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 24,
              right: 24,
              bottom: 32,
              child: Text(
                widget.text(
                  'Point the camera at a Huginn relogin QR code',
                  'Наведите камеру на QR-код для входа в Huginn',
                ),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  shadows: [Shadow(blurRadius: 4, color: Colors.black)],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageEditDialog extends StatefulWidget {
  final MessengerService service;
  final ChatMessage message;
  const _MessageEditDialog({required this.service, required this.message});
  @override
  State<_MessageEditDialog> createState() => _MessageEditDialogState();
}

class _MessageEditDialogState extends State<_MessageEditDialog> {
  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);
  late final _parsed = FormattedMessageText.parse(widget.message.text);
  // Preserve the original wire prefix byte for byte, including legacy quotes.
  late final _prefix = widget.message.text.substring(
    0,
    widget.message.text.length - _parsed.body.length,
  );
  late final _controller = TextEditingController(text: _parsed.body);
  String? _error;
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_t('Edit message', 'Редактировать сообщение')),
    scrollable: true,
    content: SizedBox(
      width: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_parsed.reply case final reply?) ...[
            Text(reply.author, style: Theme.of(context).textTheme.labelLarge),
            Text(reply.preview, maxLines: 3, overflow: TextOverflow.ellipsis),
            const Divider(),
          ],
          if (_parsed.forwardedFrom case final author?) ...[
            Text(_t('Forwarded from $author', 'Переслано от $author')),
            const Divider(),
          ],
          TextField(
            controller: _controller,
            autofocus: true,
            minLines: 3,
            maxLines: 10,
            decoration: InputDecoration(
              labelText: _t('Message text', 'Текст сообщения'),
              errorText: _error,
              errorMaxLines: 3,
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(_t('Cancel', 'Отмена')),
      ),
      FilledButton(
        onPressed: () {
          if (_controller.text == _parsed.body) {
            Navigator.pop(context);
            return;
          }
          if (_controller.text.trim().isEmpty && widget.message.files.isEmpty) {
            setState(() => _error = _t('Enter a message', 'Введите сообщение'));
            return;
          }
          final updated = widget.service.editMessage(
            widget.message,
            '$_prefix${_controller.text}',
          );
          if (updated != null) {
            Navigator.pop(context, updated);
          } else {
            setState(
              () => _error =
                  widget.service.lastSendError ??
                  _t('Could not edit message', 'Не удалось изменить сообщение'),
            );
          }
        },
        child: Text(_t('Save', 'Сохранить')),
      ),
    ],
  );
}
