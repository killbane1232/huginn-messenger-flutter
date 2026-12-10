import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart' show kProfileMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'huginn_messenger.dart';
import 'src/services/platform_service.dart';
import 'src/services/connection_lifecycle.dart';
import 'src/services/message_notification_dispatcher.dart';
import 'src/models/rns_settings.dart';
import 'src/services/rns_settings_store.dart';
import 'src/services/rns_connector.dart';
import 'src/widgets/rns_setup_screen.dart';
import 'src/services/notification_service.dart';
import 'src/widgets/downloads_screen.dart';
import 'src/widgets/app_updates_section.dart';
import 'src/widgets/app_update_coordinator.dart';
import 'src/services/app_update_monitor.dart';
import 'src/services/app_update_service.dart';
import 'src/widgets/sticker_picker.dart';
import 'src/widgets/inline_keyboard.dart';
import 'src/widgets/muninn_ice_dialog.dart';
import 'src/widgets/muninn_connection_indicator.dart';
import 'src/widgets/chat_date_separator.dart';
import 'src/widgets/message_markdown_text.dart';
import 'src/widgets/message_formatting.dart';
import 'src/widgets/message_input_shortcuts.dart';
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

bool _needsLoginSetup(String? username) {
  final value = username?.trim() ?? '';
  if (value.isEmpty) return true;
  return RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
  ).hasMatch(value);
}

class HuginnApp extends StatefulWidget {
  const HuginnApp({super.key});

  @override
  State<HuginnApp> createState() => _HuginnAppState();
}

class _HuginnAppState extends State<HuginnApp> {
  final _service = MessengerService();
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
  final _updateMonitor = AppUpdateMonitor();
  bool _notificationsReady = false;
  Future<void>? _platformServicesInitialization;
  GlobalKey<_SettingsScreenState>? _updatesScreenKey;
  Route<void>? _updatesRoute;
  Future<void>? _updatesNavigation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(_connectionLifecycle);
    _notificationDispatcher.start();
    _init();
  }

  Future<void> _resumeConnection(Duration away) async {
    if (_loading || _needsNetwork) return;
    await PlatformService.resume();
    _service.wakeConnections();
    unawaited(_initPlatformServices());
    if (!mounted) return;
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
    _notificationDispatcher.dispose();
    _updateMonitor.dispose();
    _service.dispose();
    PlatformService.dispose();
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
    try {
      await _service.appearanceSettings.load();
      final store = await RnsSettingsStore.open();
      _rnsSettings = await store.load();
      if (_rnsSettings == null) {
        // Existing release users keep their account, database and HTTP servers.
        final ok = await _service.init();
        if (!ok) throw StateError('Failed to init messenger');
        unawaited(_initPlatformServices());
        if (mounted) {
          setState(() {
            _loading = false;
            _needsNetwork = false;
            _needsLogin = _needsLoginSetup(_service.currentUsername);
          });
        }
        _scheduleNotificationNavigation();
        return;
      }
      // Restore saved native configuration without public-node discovery. This
      // also lets a sticky service recover while offline and without a window.
      if (await _service.init(useAutoInterface: _rnsSettings!.usesAuto)) {
        unawaited(_initPlatformServices());
        if (mounted) {
          setState(() {
            _loading = false;
            _needsNetwork = false;
            _needsLogin = _needsLoginSetup(_service.currentUsername);
          });
        }
        _scheduleNotificationNavigation();
      } else {
        await _connectRns(_rnsSettings!);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _needsNetwork = _rnsSettings != null;
          _error = 'Could not connect: $error';
        });
      }
    }
  }

  Future<void> _connectRns(RnsSettings settings) async {
    final store = await RnsSettingsStore.open();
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
    unawaited(_initPlatformServices());
    if (mounted) {
      setState(() {
        _rnsSettings = selected;
        _loading = false;
        _needsNetwork = false;
        _error = null;
        _needsLogin = _needsLoginSetup(_service.currentUsername);
      });
    }
    _scheduleNotificationNavigation();
  }

  void _cancelRnsSearch() {
    _rnsProgress.value =
        'Cancelling search and restoring the previous connection…';
    _rnsConnector?.cancel();
  }

  Future<void> _initPlatformServices() =>
      _platformServicesInitialization ??= _initializePlatformServices()
          .whenComplete(() => _platformServicesInitialization = null);

  Future<void> _initializePlatformServices() async {
    try {
      await PlatformService.init(_service).timeout(const Duration(seconds: 8));
    } catch (error, stackTrace) {
      debugPrint('Failed to initialize platform services: $error');
      debugPrintStack(stackTrace: stackTrace);
    }

    try {
      final initialization = NotificationService.init(
        onNotificationTap: _handleNotificationTap,
        onUpdateTap: _handleUpdateNotificationTap,
        requestPermission: await PlatformService.hasActivity(),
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
        _scaffoldMessengerKey.currentState?.showSnackBar(
          const SnackBar(content: Text('Failed to initialize notifications.')),
        );
      }
    }
  }

  void _showNotificationPermissionWarning() {
    if (NotificationService.notificationsEnabled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            Platform.isMacOS
                ? 'Message notifications are disabled in macOS System Settings.'
                : 'Message notifications are disabled in Android settings.',
          ),
          duration: const Duration(seconds: 12),
          action: SnackBarAction(
            label: 'Settings',
            onPressed: PlatformService.openNotificationSettings,
          ),
        ),
      );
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
          canPresent: !_loading && !_needsLogin,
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
                        if (_rnsSettings != null) ...[
                          const SizedBox(height: 12),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: ValueListenableBuilder<String>(
                              valueListenable: _rnsProgress,
                              builder: (_, value, _) =>
                                  Text(value, textAlign: TextAlign.center),
                            ),
                          ),
                          TextButton(
                            onPressed: _cancelRnsSearch,
                            child: const Text('Cancel search'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              )
            : _needsNetwork
            ? RnsSetupScreen(
                initial: _rnsSettings,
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
                      Text('Error: $_error'),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _init,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              )
            : _needsLogin
            ? FirstLaunchScreen(
                service: _service,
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

class FirstLaunchScreen extends StatefulWidget {
  final MessengerService service;
  final VoidCallback onComplete;

  const FirstLaunchScreen({
    super.key,
    required this.service,
    required this.onComplete,
  });

  @override
  State<FirstLaunchScreen> createState() => _FirstLaunchScreenState();
}

class _FirstLaunchScreenState extends State<FirstLaunchScreen> {
  bool _connectionConfigured = false;

  @override
  Widget build(BuildContext context) => _connectionConfigured
      ? FirstLoginScreen(
          service: widget.service,
          onComplete: widget.onComplete,
        )
      : SettingsScreen.connectionSetup(
          service: widget.service,
          onComplete: () => setState(() => _connectionConfigured = true),
        );
}

class FirstLoginScreen extends StatefulWidget {
  final MessengerService service;
  final VoidCallback onComplete;

  const FirstLoginScreen({
    super.key,
    required this.service,
    required this.onComplete,
  });

  @override
  State<FirstLoginScreen> createState() => _FirstLoginScreenState();
}

class _FirstLoginScreenState extends State<FirstLoginScreen> {
  final _loginCtrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _loginCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveLogin() async {
    final login = _loginCtrl.text.trim();
    if (login.isEmpty) {
      setState(() => _error = 'Enter a login');
      return;
    }
    if (_needsLoginSetup(login)) {
      setState(() => _error = 'Login cannot be a UUID');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await widget.service.setUsername(login);
    if (!mounted) return;
    if (ok) {
      widget.onComplete();
    } else {
      setState(() {
        _busy = false;
        _error = 'Failed to save login';
      });
    }
  }

  Future<void> _scanReloginQr() async {
    if (!Platform.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('QR scanning is only available on Android'),
        ),
      );
      return;
    }

    final signature = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const _ReloginQrScannerScreen()),
    );
    if (!mounted || signature == null || signature.trim().isEmpty) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = widget.service.applyReloginSignature(signature.trim());
    if (!mounted) return;
    if (ok && !_needsLoginSetup(widget.service.currentUsername)) {
      widget.onComplete();
    } else {
      setState(() {
        _busy = false;
        _error = 'Failed to apply relogin QR code';
      });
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
                    'Welcome to Huginn',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Choose a login or restore your identity from another device.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 28),
                  TextField(
                    controller: _loginCtrl,
                    autofocus: true,
                    enabled: !_busy,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      labelText: 'Login',
                      hintText: 'Your login',
                      prefixIcon: const Icon(Icons.person_outline),
                      border: const OutlineInputBorder(),
                      errorText: _error,
                    ),
                    onSubmitted: (_) => _saveLogin(),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _busy ? null : _saveLogin,
                      child: const Text('Continue'),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Expanded(child: Divider()),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          'or',
                          style: TextStyle(color: colorScheme.onSurfaceVariant),
                        ),
                      ),
                      const Expanded(child: Divider()),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _scanReloginQr,
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('Scan relogin QR code'),
                    ),
                  ),
                  if (_busy) ...[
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

class HomeScreen extends StatefulWidget {
  final MessengerService service;
  const HomeScreen({super.key, required this.service});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String? _selectedFolderId;
  bool _scanningPeer = false;

  List<Peer> _peers = [];
  List<GroupChat> _groups = [];
  final Map<String, ChatMessage> _lastMessages = {};
  final Set<String> _loadedMessagePreviews = {};
  final Map<String, int> _previewVersions = {};
  Set<String> _hiddenChatIds = {};
  final Set<String> _deletedSearchResults = {};
  final _searchCtrl = TextEditingController();
  bool _searching = false;
  StreamSubscription<List<Peer>>? _peersSub;
  StreamSubscription<AppEvent>? _eventSub;

  List<Peer> get _visiblePeers => _peersInFolder(_selectedFolder);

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
      final aMessage = _lastMessages[a.key];
      final bMessage = _lastMessages[b.key];
      if (aMessage != null && bMessage != null) {
        final byTime = bMessage.timestamp.compareTo(aMessage.timestamp);
        if (byTime != 0) return byTime;
      } else if (aMessage != null) {
        return -1;
      } else if (bMessage != null) {
        return 1;
      }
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
    if (!_searching) return groups.toList();

    final query = _searchCtrl.text.trim().toLowerCase();
    return groups.where((group) {
      return group.name.toLowerCase().contains(query) ||
          group.uid.toLowerCase().contains(query);
    }).toList();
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
    if (!mounted) return;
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
      if (!mounted) return;
      setState(() {
        _hiddenChatIds = widget.service.getHiddenChatIds();
        _peers = _searching
            ? widget.service.searchPeers(_searchCtrl.text)
            : peers;
      });
      unawaited(_loadMessagePreviews());
    });
    _eventSub = widget.service.events.listen((event) {
      if (mounted && event is ChatReadStateChangedEvent) {
        setState(() {});
        return;
      }
      if (mounted && event is MessageDeletedEvent) {
        widget.service.forgetMessagePreview(event.chatId);
        _previewVersions.update(event.chatId, (v) => v + 1, ifAbsent: () => 1);
        setState(() => _lastMessages.remove(event.chatId));
        unawaited(_loadMessagePreviews(refresh: true));
        return;
      }
      if (!mounted || event is! MessageEvent) return;
      _hiddenChatIds = widget.service.getHiddenChatIds();
      _loadGroups();
      final message = event.message;
      if (message.chatId.isEmpty) {
        // Older cores omit the chat ID, including for outgoing/group messages.
        // Read each chat's history instead of guessing from the sender.
        unawaited(_loadMessagePreviews(refresh: true));
      } else if (!_hiddenChatIds.contains(message.chatId)) {
        _deletedSearchResults.remove(message.chatId);
        _rememberLastMessage(message.chatId, message);
      }
    });
    _loadGroups();
    _loadPeers();
  }

  void _loadGroups() {
    final groups = widget.service.getGroups();
    if (mounted) setState(() => _groups = groups);
  }

  void _loadPeers() {
    final peers = widget.service.getPeers();
    if (mounted) setState(() => _peers = peers);
    unawaited(_loadMessagePreviews());
  }

  Future<void> _loadMessagePreviews({bool refresh = false}) async {
    final peerIds = {
      savedMessagesChatId,
      ..._visiblePeers.map((peer) => peer.key),
      if (refresh) ..._loadedMessagePreviews,
    };
    for (final peerId in peerIds) {
      if (!_loadedMessagePreviews.add(peerId) && !refresh) continue;
      final version = _previewVersions[peerId] ?? 0;
      final previous = _lastMessages[peerId];
      final messages = await widget.service.getMessagesPaginated(
        peerId,
        limit: 1,
      );
      if (!mounted) return;
      if ((_previewVersions[peerId] ?? 0) != version) continue;
      if (messages.isNotEmpty) {
        _rememberLastMessage(peerId, messages.last);
      } else if (identical(_lastMessages[peerId], previous)) {
        widget.service.forgetMessagePreview(peerId);
        setState(() => _lastMessages.remove(peerId));
      }
    }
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
    if (previous != null && message.timestamp.isBefore(previous.timestamp)) {
      return;
    }
    setState(() => _lastMessages[chatId] = message);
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
      if (!mounted || link == null) return;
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

  Future<void> _createGroup() async {
    final nameCtrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create group chat'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Group name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, nameCtrl.text.trim()),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final group = await widget.service.createGroup(name);
    if (mounted) {
      if (group != null) {
        _loadGroups();
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Group "$name" created')));
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Failed to create group')));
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
          DownloadsButton(service: widget.service),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Settings',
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
        label: const Text('New group'),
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
            ? 'No peers or groups found'
            : folder != null
            ? 'No chats in this folder'
            : 'No conversations yet',
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        key: PageStorageKey('chat-list:${folder?.id ?? 'all'}'),
        padding: const EdgeInsets.only(bottom: 80),
        children: [
          if (showSaved) _savedMessagesTile(),
          if (groups.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Icon(Icons.group, size: 18, color: colorScheme.primary),
                  const SizedBox(width: 6),
                  Text(
                    'Groups',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${groups.length}',
                      style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ...groups.map(_groupTile),
          ],
          if (peers.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Row(
                children: [
                  Icon(Icons.people, size: 18, color: colorScheme.primary),
                  const SizedBox(width: 6),
                  Text(
                    'Peers',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${peers.length}',
                      style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ...peers.map((p) => _peerTile(p, theme)),
          ],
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
          lastMessage?.preview ??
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
        trailing: _chatTrailing(g.uid, status: const Icon(Icons.chevron_right)),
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
          lastMessage?.preview ?? 'No messages yet',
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
                  child: const Text(
                    'online',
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
          message: 'Unread messages',
          excludeFromSemantics: true,
          child: Semantics(
            label: 'Unread messages',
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
        const PopupMenuItem(
          value: 'folders',
          child: Row(
            children: [
              Icon(Icons.folder_outlined),
              SizedBox(width: 12),
              Text('Add to folders'),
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
                const Text('Delete chat'),
              ],
            ),
          ),
      ],
    );
    if (!mounted) return;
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
        title: const Text('Delete chat?'),
        content: Text(
          'Delete "$name" and its message history from this device? '
          'New messages will bring the chat back. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    if (!widget.service.deleteChat(chatId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to delete chat. Try again.')),
      );
      return;
    }
    setState(() {
      _hiddenChatIds = {..._hiddenChatIds, chatId};
      _deletedSearchResults.add(chatId);
      _lastMessages.remove(chatId);
      _loadedMessagePreviews.remove(chatId);
      _previewVersions[chatId] = (_previewVersions[chatId] ?? 0) + 1;
    });
    widget.service.forgetMessagePreview(chatId);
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
  bool _searching = false;
  StreamSubscription<List<Peer>>? _peersSub;

  @override
  void initState() {
    super.initState();
    _peers = widget.service.getPeers();
    _peersSub = widget.service.peersStream.listen((peers) {
      if (mounted) {
        setState(
          () => _peers = _searching
              ? widget.service.searchPeers(_searchCtrl.text)
              : peers,
        );
      }
    });
  }

  @override
  void dispose() {
    _peersSub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _search(String q) {
    final query = q.trim();
    final searching = query.isNotEmpty;
    final peers = searching
        ? widget.service.searchPeers(query)
        : widget.service.peers;
    setState(() {
      _searching = searching;
      _peers = peers
          .where((peer) => peer.key != widget.service.currentPeerKey)
          .toList();
    });
  }

  Future<void> _invite(Peer peer) async {
    setState(() => _inviting = true);
    final ok = widget.service.inviteToGroup(widget.groupUid, peer.key);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok ? 'Invited ${peer.displayName}' : 'Failed to invite',
          ),
        ),
      );
      if (ok) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return AlertDialog(
      title: const Text('Invite to group'),
      backgroundColor: colorScheme.surface,
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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
            _inviting
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: CircularProgressIndicator(),
                  )
                : Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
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
                  ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

class ChatScreen extends StatefulWidget {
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
  State<ChatScreen> createState() => _ChatScreenState();
}

enum _MessageAction { edit, reply, forward, copy, createSticker, delete, retry }

class _ForwardTarget {
  final String id;
  final String name;
  final bool isGroup;

  const _ForwardTarget({
    required this.id,
    required this.name,
    required this.isGroup,
  });
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final _msgCtrl = TextEditingController();
  final _msgFocus = FocusNode();
  final _scrollCtrl = ScrollController(keepScrollOffset: false);
  List<ChatMessage> _msgs = [];
  final _pendingMessageEdits = <String, ChatMessage>{};
  bool _loading = true;
  bool _loadingMore = false;
  bool _allLoaded = false;
  int _loadedOlderCount = 0;
  static const int _pageSize = 64;
  StreamSubscription<AppEvent>? _eventSub;
  final List<_AttachedFile> _attachedFiles = [];
  ChatMessage? _replyingTo;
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
    _loadInitial();
    _eventSub = widget.service.events.listen(_onEvent);
    _scrollCtrl.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateChatVisibility();
    // Subscribe to route visibility, including returning from another chat.
    if (ModalRoute.isCurrentOf(context) ?? true) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _markReadIfVisible());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _updateChatVisibility();
    if (state == AppLifecycleState.resumed) _markReadIfVisible();
  }

  @override
  void didUpdateWidget(ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service ||
        oldWidget.peerId != widget.peerId) {
      oldWidget.service.activeChat.hide(this);
      _updateChatVisibility();
    }
  }

  void _updateChatVisibility() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final foreground =
        lifecycle == null || lifecycle == AppLifecycleState.resumed;
    if (foreground && (ModalRoute.isCurrentOf(context) ?? true)) {
      widget.service.activeChat.show(this, widget.peerId);
    } else {
      widget.service.activeChat.hide(this);
    }
  }

  void _markReadIfVisible() {
    if (!mounted || _loading) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    widget.service.markChatRead(widget.peerId);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.service.activeChat.hide(this);
    _msgCtrl.dispose();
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

  void _send() {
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
      bool ok;
      ok = widget.service.sendMessage(
        widget.peerId,
        text,
        replyToMessageId: _replyingTo?.msgId,
      );
      if (ok) {
        _msgCtrl.clear();
        if (_replyingTo != null) {
          setState(() => _replyingTo = null);
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.service.lastSendError ?? 'Failed to queue message',
            ),
          ),
        );
      }
      return;
    }

    final queuedFiles = <_AttachedFile>[];
    String? sendError;
    for (var i = 0; i < _attachedFiles.length; i++) {
      final ok = widget.service.sendFile(
        widget.peerId,
        text,
        _attachedFiles[i].path,
        replyToMessageId: _replyingTo?.msgId,
      );
      if (ok) {
        queuedFiles.add(_attachedFiles[i]);
      } else {
        sendError ??= widget.service.lastSendError;
      }
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(sendError ?? '${queuedFiles.length} file(s) queued'),
        ),
      );
      if (queuedFiles.isNotEmpty) {
        final allQueued = queuedFiles.length == _attachedFiles.length;
        if (allQueued) _msgCtrl.clear();
        setState(() {
          _attachedFiles.removeWhere(queuedFiles.contains);
          if (allQueued) _replyingTo = null;
        });
      }
    }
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
      setState(() => _replyingTo = null);
    }
    if (!ok && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Failed to send sticker')));
    }
    return ok;
  }

  String _messagePreview(ChatMessage message) {
    return message.preview;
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
    setState(() => _replyingTo = message);
    _msgFocus.requestFocus();
  }

  List<_ForwardTarget> _forwardTargets() {
    final groups = widget.service.getGroups();
    final refreshedPeers = widget.service.getPeers();
    final peers = refreshedPeers.isEmpty
        ? widget.service.peers
        : refreshedPeers;
    final groupIds = groups.map((group) => group.uid).toSet();
    final targets = <_ForwardTarget>[
      _ForwardTarget(
        id: savedMessagesChatId,
        name: widget.service.savedMessagesName,
        isGroup: false,
      ),
      ...groups.map(
        (group) =>
            _ForwardTarget(id: group.uid, name: group.name, isGroup: true),
      ),
      ...peers
          .where((peer) => !groupIds.contains(peer.displayLogin))
          .map(
            (peer) => _ForwardTarget(
              id: peer.key,
              name: peer.displayName,
              isGroup: false,
            ),
          ),
    ];
    final seen = <String>{};
    return targets.where((target) => seen.add(target.id)).toList();
  }

  Future<_ForwardTarget?> _chooseForwardTarget() {
    final targets = _forwardTargets();
    return showModalBottomSheet<_ForwardTarget>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(
                  'Forward to',
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
              ),
              if (targets.isEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: Text('No conversations available'),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: targets.length,
                    itemBuilder: (_, index) {
                      final target = targets[index];
                      return ListTile(
                        leading: CircleAvatar(
                          child: Icon(
                            target.id == savedMessagesChatId
                                ? Icons.bookmark
                                : target.isGroup
                                ? Icons.group
                                : Icons.person,
                          ),
                        ),
                        title: Text(target.name),
                        onTap: () => Navigator.pop(sheetContext, target),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _forwardMessage(ChatMessage message) async {
    final target = await _chooseForwardTarget();
    if (target == null || !mounted) return;

    final parsed = FormattedMessageText.parse(message.text);
    final body = parsed.body;
    final author = parsed.forwardedFrom ?? _messageAuthorForFormatting(message);
    final formattedText = FormattedMessageText.forward(
      author: author,
      body: body,
    );
    final filePaths = message.files
        .map((file) => file.resolveLocalPath(widget.service.filePaths))
        .whereType<String>()
        .where((path) => File(path).existsSync())
        .toList();

    var sent = false;
    if (filePaths.isEmpty) {
      if (body.isNotEmpty) {
        sent = widget.service.sendMessage(target.id, formattedText);
      }
    } else {
      for (var i = 0; i < filePaths.length; i++) {
        final attachmentText = i == 0
            ? formattedText
            : FormattedMessageText.forward(
                author: author,
                body: '[Attachment]',
              );
        sent =
            widget.service.sendFile(target.id, attachmentText, filePaths[i]) ||
            sent;
      }
    }

    if (!mounted) return;
    final missingFiles = filePaths.length < message.files.length;
    final text = sent
        ? missingFiles
              ? 'Message forwarded; unavailable attachments were skipped'
              : 'Message forwarded'
        : message.files.isNotEmpty
        ? 'Attachment is not available for forwarding'
        : 'Failed to forward message';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _showMessageMenu(ChatMessage message, Offset position) async {
    final body = FormattedMessageText.parse(message.text).body;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final action = await showMenu<_MessageAction>(
      context: context,
      position: RelativeRect.fromRect(
        overlay.globalToLocal(position) & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        if (message.from == widget.service.currentUsername &&
            !message.isHidden &&
            message.msgId.isNotEmpty)
          const PopupMenuItem(
            value: _MessageAction.edit,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.edit_outlined),
              title: Text('Редактировать'),
            ),
          ),
        if (body.trim().isNotEmpty)
          const PopupMenuItem(
            value: _MessageAction.copy,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.copy_outlined),
              title: Text('Скопировать текст'),
            ),
          ),
        if (message.sendFailed) ...[
          const PopupMenuItem(
            value: _MessageAction.delete,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.delete_outline),
              title: Text('Удалить'),
            ),
          ),
          const PopupMenuItem(
            value: _MessageAction.retry,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.refresh),
              title: Text('Переотправить'),
            ),
          ),
        ] else ...[
          const PopupMenuItem(
            value: _MessageAction.reply,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.reply),
              title: Text('Reply'),
            ),
          ),
          const PopupMenuItem(
            value: _MessageAction.forward,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.forward),
              title: Text('Forward'),
            ),
          ),
          if (body.trim().isNotEmpty)
            const PopupMenuItem(
              value: _MessageAction.createSticker,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.add_reaction_outlined),
                title: Text('Создать стикер из сообщения'),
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
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('Текст скопирован')));
        } catch (_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Не удалось скопировать текст')),
          );
        }
      case _MessageAction.createSticker:
        await _createStickerFromMessage(message);
      case _MessageAction.delete:
        if (widget.service.deleteFailedMessage(widget.peerId, message.msgId)) {
          _removeMessage(message.msgId);
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Не удалось удалить сообщение')),
          );
        }
      case _MessageAction.retry:
        final updated = widget.service.retryMessage(message.msgId);
        if (updated != null) {
          _appendMessage(updated);
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Не удалось переотправить сообщение')),
          );
        }
      case null:
        break;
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
    final result = await FilePicker.pickFiles(allowMultiple: true);
    if (result == null || result.files.isEmpty) return;
    setState(() {
      for (final f in result.files) {
        if (f.path != null) {
          _attachedFiles.add(_AttachedFile(path: f.path!, name: f.name));
        }
      }
    });
  }

  void _removeFile(int index) {
    setState(() => _attachedFiles.removeAt(index));
  }

  void _invite() {
    showDialog(
      context: context,
      builder: (ctx) =>
          _InviteDialog(service: widget.service, groupUid: widget.peerId),
    );
  }

  String _peerNameForDisplay(String identity) {
    final username = widget.service.currentUsername;
    final userId = widget.service.currentUserId;
    if (identity == username ||
        identity == userId ||
        (username != null && identity.startsWith('$username:'))) {
      return 'You';
    }
    return _peerLoginForDisplay(
      widget.service.peers,
      identity,
      preferredKey: widget.isGroup ? null : widget.peerId,
    );
  }

  String _formatTime(DateTime dt) {
    final localTime = dt.toLocal();
    final h = localTime.hour.toString().padLeft(2, '0');
    final m = localTime.minute.toString().padLeft(2, '0');
    return '$h:$m';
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
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openFile(FileMeta file) async {
    final path = file.resolveLocalPath(widget.service.filePaths);
    if (path == null || path.isEmpty || !await File(path).exists()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('File is not available yet')),
        );
      }
      return;
    }

    final opened = await PlatformService.openFile(path);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No app could open this file')),
      );
    }
  }

  void _onEvent(AppEvent e) {
    if (e is PeersEvent) {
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
    _markReadIfVisible();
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
      if (_loading || _loadingMore) {
        final pending = _pendingMessageEdits[message.msgId];
        if (pending == null || message.shouldReplace(pending)) {
          _pendingMessageEdits[message.msgId] = message;
        }
      }
      return;
    }
    setState(() {
      _msgs.add(message);
      _loadedOlderCount++;
      _msgs.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    });
    _scrollToBottom();
  }

  void _removeMessage(String msgId) {
    if (!mounted) return;
    setState(() {
      _deletedMessageIds.add(msgId);
      final previousCount = _msgs.length;
      _msgs.removeWhere((message) => message.msgId == msgId);
      _loadedOlderCount -= previousCount - _msgs.length;
      if (_replyingTo?.msgId == msgId) _replyingTo = null;
    });
  }

  Future<void> _appendLegacyEventIfCurrent(ChatMessage eventMessage) async {
    if (eventMessage.msgId.isEmpty) return;
    final latest = await widget.service.getMessagesPaginated(
      widget.peerId,
      limit: _pageSize,
      offset: 0,
    );
    if (!mounted) return;
    final matching = latest.where(
      (message) => message.msgId == eventMessage.msgId,
    );
    if (matching.isNotEmpty) _appendMessage(matching.first);
  }

  void _onScroll() {
    if (_scrollCtrl.position.extentAfter <= 100 &&
        !_loadingMore &&
        !_allLoaded &&
        _msgs.isNotEmpty) {
      _loadMore();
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
    _pendingMessageEdits.clear();
    _msgs = [...legacy, ...byId.values]
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  }

  Future<void> _loadInitial() async {
    setState(() => _loading = true);
    final msgs = await widget.service.getMessagesPaginated(
      widget.peerId,
      limit: _pageSize,
      offset: 0,
    );
    if (!mounted) return;
    setState(() {
      _mergeHistory(msgs);
      _loadedOlderCount = _msgs.length;
      _allLoaded = msgs.length < _pageSize;
      _loading = false;
    });
    _markReadIfVisible();
    // The reversed list starts at the newest message on its first layout.
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _allLoaded) return;
    setState(() => _loadingMore = true);
    final olderMsgs = await widget.service.getMessagesPaginated(
      widget.peerId,
      limit: _pageSize,
      offset: _loadedOlderCount,
    );
    if (!mounted) return;
    setState(() {
      _mergeHistory(olderMsgs);
      _loadedOlderCount = _msgs.length;
      if (olderMsgs.length < _pageSize) {
        _allLoaded = true;
      }
      _loadingMore = false;
    });
    // Older rows extend the far end of the reversed list, preserving the offset.
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    bool isMe(String from) {
      final username = widget.service.currentUsername;
      final userId = widget.service.currentUserId;
      return from == username ||
          from == userId ||
          (username != null && from.startsWith('$username:'));
    }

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
              style: const TextStyle(fontSize: 16),
            ),
            if (widget.isGroup)
              Text(
                'Group',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        centerTitle: false,
        bottom: MuninnConnectionIndicator(service: widget.service),
        actions: [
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
              tooltip: 'Invite to group',
              onPressed: _invite,
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _msgs.isEmpty
                  ? _emptyChat(theme)
                  : ListView.builder(
                      controller: _scrollCtrl,
                      // Anchor the latest message to the composer, including
                      // while the keyboard or a multiline input resizes it.
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                      itemCount: _msgs.length + (_loadingMore ? 1 : 0),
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
                        final own = m.sendFailed || isMe(m.from);
                        final startsDay =
                            idx == 0 ||
                            !DateUtils.isSameDay(
                              _msgs[idx - 1].timestamp.toLocal(),
                              m.timestamp.toLocal(),
                            );
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (startsDay)
                              ChatDateSeparator(timestamp: m.timestamp),
                            _interactiveMessage(m, own, theme, colorScheme),
                          ],
                        );
                      },
                    ),
            ),
            if (_attachedFiles.isNotEmpty) _attachedFilesBar(colorScheme),
            _inputBar(colorScheme),
          ],
        ),
      ),
    );
  }

  Widget _emptyChat(ThemeData theme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.chat_bubble_outline, size: 64, color: Colors.grey[400]),
          const SizedBox(height: 12),
          Text(
            'No messages yet',
            style: TextStyle(color: Colors.grey[500], fontSize: 16),
          ),
          const SizedBox(height: 4),
          Text(
            'Send a message to start the conversation',
            style: TextStyle(color: Colors.grey[400], fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _messageBubble(
    ChatMessage m,
    bool own,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final formatted = FormattedMessageText.parse(m.text);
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
                _peerNameForDisplay(m.from),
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
                                  'Forwarded from ${_peerNameForDisplay(author)}',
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
                          final filePath = f.resolveLocalPath(
                            widget.service.filePaths,
                          );
                          if (isImage && filePath != null) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: GestureDetector(
                                onTap: () => _openFile(f),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight:
                                          MediaQuery.sizeOf(context).height *
                                          0.6,
                                    ),
                                    child: Image.file(
                                      File(filePath),
                                      width:
                                          MediaQuery.sizeOf(context).width *
                                          0.6,
                                      fit: BoxFit.contain,
                                      errorBuilder: (_, _, _) =>
                                          _buildFileRow(f, own, colorScheme),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }
                          return _buildFileRow(f, own, colorScheme);
                        }),
                      if (formatted.body.isNotEmpty)
                        Padding(
                          padding: EdgeInsets.only(
                            top: m.files.isNotEmpty ? 4 : 0,
                          ),
                          child: MessageMarkdownText(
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
                      Text(
                        '${m.editedAt != null ? 'edited · ' : ''}${_formatTime(m.timestamp)}',
                        style: TextStyle(
                          fontSize: 10,
                          color: own
                              ? colorScheme.onPrimary.withValues(alpha: 0.7)
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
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
                  markup: markup,
                  enabled: !own && !m.sendFailed && m.msgId.isNotEmpty,
                  onPressed: (row, column) {
                    if (!widget.service.sendCallback(
                      m.msgId,
                      row,
                      column,
                      expectedRevision: m.revision,
                      expectedRevisionId: m.revisionId,
                    )) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Не удалось отправить нажатие кнопки'),
                        ),
                      );
                    }
                  },
                ),
              ),
            ),
          if (m.sendFailed)
            Padding(
              padding: const EdgeInsets.only(top: 3, right: 12, bottom: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.error_outline, size: 14, color: colorScheme.error),
                  const SizedBox(width: 4),
                  Text(
                    'Не отправлено',
                    style: TextStyle(fontSize: 12, color: colorScheme.error),
                  ),
                ],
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
    Widget child = _messageBubble(message, own, theme, colorScheme);
    if (message.isGroupInvitation) return child;
    final platform = theme.platform;

    if (message.sendFailed) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => _showMessageMenu(message, details.globalPosition),
        onSecondaryTapUp: (details) =>
            _showMessageMenu(message, details.globalPosition),
        onLongPressStart: (details) =>
            _showMessageMenu(message, details.globalPosition),
        child: IgnorePointer(child: child),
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

    return child;
  }

  Widget _attachedFilesBar(ColorScheme colorScheme) {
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
        itemCount: _attachedFiles.length,
        itemBuilder: (_, i) {
          final f = _attachedFiles[i];
          return Padding(
            padding: const EdgeInsets.only(right: 6, top: 8, bottom: 8),
            child: InputChip(
              avatar: const Icon(Icons.insert_drive_file, size: 16),
              label: Text(f.name, style: const TextStyle(fontSize: 13)),
              deleteIcon: const Icon(Icons.close, size: 16),
              onDeleted: () => _removeFile(i),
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
                          _peerNameForDisplay(message.from),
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
                    tooltip: 'Cancel reply',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _replyingTo = null),
                  ),
                ],
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              IconButton(
                icon: const Icon(Icons.attach_file),
                tooltip: 'Attach file',
                onPressed: _pickFile,
              ),
              IconButton(
                icon: const Icon(Icons.emoji_emotions_outlined),
                tooltip: 'Stickers',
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
                                editableTextState: editableTextState,
                              ),
                          maxLines: 5,
                          minLines: 1,
                          keyboardType: TextInputType.multiline,
                          textInputAction: sendOnEnter
                              ? TextInputAction.send
                              : TextInputAction.newline,
                          decoration: InputDecoration(
                            hintText: 'Type a message...',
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
                child: FilledButton(
                  onPressed: _send,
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
            ],
          ),
        ],
      ),
    );
  }
}

class _AttachedFile {
  final String path;
  final String name;
  _AttachedFile({required this.path, required this.name});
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
  final VoidCallback? onConnectionConfigured;
  const SettingsScreen({
    super.key,
    required this.service,
    this.openUpdates = false,
    this.initialUpdateCheck,
  }) : onConnectionConfigured = null;

  const SettingsScreen.connectionSetup({
    super.key,
    required this.service,
    required VoidCallback onComplete,
  }) : onConnectionConfigured = onComplete,
       openUpdates = false,
       initialUpdateCheck = null;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late TextEditingController _uCtrl;
  final _serverCtrl = TextEditingController();
  late List<String> _servers;
  late Map<String, MuninnIceConfig> _iceProfiles;
  String _activeServer = '';
  String? _serverError;
  String _ttl = '1w';
  bool _saving = false;
  _SettingsSection? _section;
  UpdateCheck? _updateCheck;
  bool get _connectionSetup => widget.onConnectionConfigured != null;
  String _t(String en, String ru) =>
      widget.service.appearanceSettings.text(en, ru);

  @override
  void initState() {
    super.initState();
    final c = widget.service.config;
    _uCtrl = TextEditingController(text: c.username);
    _servers = c.allMuninnServers;
    _iceProfiles = Map.of(c.muninnIce);
    _activeServer = c.muninnAddr;
    _ttl = c.chunkTtl;
    if (_connectionSetup) {
      _section = _SettingsSection.connection;
    } else if (widget.openUpdates) {
      _section = _SettingsSection.updates;
    }
    _updateCheck = widget.initialUpdateCheck;
  }

  void _showUpdates(UpdateCheck? check) {
    setState(() {
      _section = _SettingsSection.updates;
      _updateCheck = check;
    });
  }

  @override
  void dispose() {
    _uCtrl.dispose();
    _serverCtrl.dispose();
    super.dispose();
  }

  void _generateReloginKey() {
    final sig = widget.service.generateReloginSignature();
    if (sig == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Failed to generate key')));
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Relogin key'),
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
                const Text(
                  'Scan this code on the device that should use this identity.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Show text key'),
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
            child: const Text('OK'),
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

  bool get _canScanQr => Platform.isAndroid;

  Future<void> _scanReloginKey() async {
    if (!_canScanQr) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('QR scanning is not supported on this platform'),
        ),
      );
      return;
    }

    final signature = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const _ReloginQrScannerScreen()),
    );
    if (!mounted || signature == null || signature.trim().isEmpty) return;

    final ok = widget.service.applyReloginSignature(signature.trim());
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? 'Key applied' : 'Failed to apply key')),
    );
  }

  void _applyReloginKey() {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Apply relogin key'),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText: 'Paste relogin key here...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final ok = widget.service.applyReloginSignature(ctrl.text.trim());
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(ok ? 'Key applied' : 'Failed to apply key'),
                ),
              );
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
  }

  bool _addServer() {
    final address = AppConfig.normalizeMuninnAddr(_serverCtrl.text);
    String? error;
    if (!AppConfig.isValidMuninnAddr(address)) {
      error =
          'Enter an http(s) URL without a path, credentials, query or fragment';
    } else if (_servers.contains(address)) {
      error = 'This server is already in the list';
    } else if (_servers.length >= AppConfig.maxMuninnServers) {
      error = 'You can add up to ${AppConfig.maxMuninnServers} servers';
    }
    setState(() {
      _serverError = error;
      if (error == null) {
        _servers.add(address);
        _serverCtrl.clear();
      }
    });
    return error == null;
  }

  Future<void> _editServer(String server) async {
    final result = await showDialog<MuninnServerEdit>(
      context: context,
      builder: (_) => MuninnIceDialog(
        server: server,
        config: _iceProfiles[server] ?? MuninnIceConfig(),
        existingServers: _servers,
      ),
    );
    if (mounted && result != null) {
      setState(() {
        _servers[_servers.indexOf(server)] = result.address;
        _iceProfiles.remove(server);
        _iceProfiles[result.address] = result.ice;
        _serverError = null;
      });
    }
  }

  Future<void> _editRnsNetwork() async {
    final store = await RnsSettingsStore.open();
    final initial = await store.load();
    if (!mounted) return;
    final progress = ValueNotifier<String>('Connecting to Reticulum…');
    RnsConnector? connector;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (routeContext) => RnsSetupScreen(
            initial: initial,
            progress: progress,
            onCancel: () {
              progress.value =
                  'Cancelling search and restoring the previous connection…';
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
    if (mounted) {
      setState(() {
        final current = widget.service.config;
        _servers = current.allMuninnServers;
        _iceProfiles = Map.of(current.muninnIce);
        _activeServer = current.muninnAddr;
      });
    }
  }

  Future<void> _save() async {
    final connection = _section == _SettingsSection.connection;
    if (connection && _serverCtrl.text.trim().isNotEmpty && !_addServer()) {
      return;
    }
    if (connection && _servers.isEmpty) {
      setState(() => _serverError = 'Add at least one Muninn server');
      return;
    }
    final current = widget.service.config;
    final updated = AppConfig(
      username: _section == _SettingsSection.profile
          ? _uCtrl.text.trim()
          : current.username,
      muninnAddr: current.muninnAddr,
      chunkTtl: _section == _SettingsSection.storage ? _ttl : current.chunkTtl,
      dbPath: current.dbPath,
      rnsConfig: current.rnsConfig,
      muninnServers: current.muninnServers,
      muninnIce: connection ? _iceProfiles : current.muninnIce,
    );
    if (connection) updated.setMuninnServers(_servers);
    setState(() => _saving = true);
    try {
      final ok = updated.isRns
          ? await widget.service.saveRnsConfig(updated)
          : widget.service.saveConfig(updated);
      if (!mounted) return;
      if (ok) {
        if (_connectionSetup) {
          widget.onConnectionConfigured!();
          return;
        }
        final saved = widget.service.config;
        setState(() {
          _servers = saved.allMuninnServers;
          _iceProfiles = Map.of(saved.muninnIce);
          _activeServer = saved.muninnAddr;
        });
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? _t('Saved', 'Сохранено')
                : _t('Failed to save', 'Не удалось сохранить'),
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_t('Failed to save', 'Не удалось сохранить'))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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
        if (_connectionSetup) {
          return PopScope(
            canPop: !_saving,
            child: Scaffold(
              appBar: AppBar(
                automaticallyImplyLeading: false,
                title: Text(_t('Connect to Muninn', 'Подключение к Muninn')),
                bottom: MuninnConnectionIndicator(service: widget.service),
              ),
              body: SafeArea(
                top: false,
                child: AbsorbPointer(
                  absorbing: _saving,
                  child: _sectionBody(_SettingsSection.connection),
                ),
              ),
            ),
          );
        }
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
              _sectionHeader('Account', Icons.person, colorScheme),
              const SizedBox(height: 8),
              TextField(
                controller: _uCtrl,
                decoration: const InputDecoration(
                  labelText: 'Username',
                  border: OutlineInputBorder(),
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
              _sectionHeader('Relogin', Icons.key, colorScheme),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _generateReloginKey,
                      icon: const Icon(Icons.key, size: 18),
                      label: const Text('Generate key'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _applyReloginKey,
                      icon: const Icon(Icons.vpn_key, size: 18),
                      label: const Text('Apply key'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _scanReloginKey,
                  icon: const Icon(Icons.qr_code_scanner, size: 18),
                  label: const Text('Scan relogin QR code'),
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save_outlined),
                label: Text(
                  _saving
                      ? _t('Saving…', 'Сохранение…')
                      : _t('Save', 'Сохранить'),
                ),
              ),
            ],
            if (section == _SettingsSection.connection) ...[
              if (_connectionSetup) ...[
                Text(
                  _t(
                    'Set up your Muninn connection, then choose a login or scan a relogin QR code.',
                    'Настройте подключение к Muninn, затем введите логин или отсканируйте QR-код релогина.',
                  ),
                ),
                const SizedBox(height: 24),
              ],
              if (!widget.service.config.isRns) ...[
                _sectionHeader(
                  'Muninn servers',
                  Icons.dns_outlined,
                  colorScheme,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Huginn selects the fastest available server at startup and when '
                  'reconnecting. Save to apply changes.',
                ),
                const SizedBox(height: 8),
                for (final server in _servers)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      server == _activeServer
                          ? Icons.check_circle_outline
                          : Icons.dns_outlined,
                    ),
                    title: Text(server),
                    onTap: () => _editServer(server),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (server == _activeServer)
                          const Text('Active server'),
                        Text(
                          'STUN: ${_iceProfiles[server]?.stunUrls.length ?? 0} · '
                          'TURN: ${_iceProfiles[server]?.turnUrls.length ?? 0}',
                        ),
                      ],
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Edit server',
                          icon: const Icon(Icons.tune),
                          onPressed: () => _editServer(server),
                        ),
                        IconButton(
                          tooltip: 'Remove server',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => setState(() {
                            _servers.remove(server);
                            _iceProfiles.remove(server);
                            _serverError = null;
                          }),
                        ),
                      ],
                    ),
                  ),
                TextField(
                  controller: _serverCtrl,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: 'New Muninn server',
                    hintText: 'https://muninn.example.org',
                    errorText: _serverError,
                    errorMaxLines: 3,
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _addServer(),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _addServer,
                  icon: const Icon(Icons.add),
                  label: const Text('Add server'),
                ),
                const SizedBox(height: 24),
              ],
              ...[
                _sectionHeader('Reticulum', Icons.hub_outlined, colorScheme),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('RNS network'),
                  subtitle: Text(
                    widget.service.config.isRns
                        ? _activeServer
                        : 'Connect through Reticulum',
                  ),
                  trailing: const Icon(Icons.settings_ethernet),
                  onTap: _saving ? null : _editRnsNetwork,
                ),
                const SizedBox(height: 24),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: Icon(
                  _connectionSetup ? Icons.arrow_forward : Icons.save_outlined,
                ),
                label: Text(
                  _saving
                      ? _t('Saving…', 'Сохранение…')
                      : _connectionSetup
                      ? _t('Continue', 'Продолжить')
                      : _t('Save', 'Сохранить'),
                ),
              ),
            ],
            if (section == _SettingsSection.general) ...[
              MessageInputSettingsTile(
                settings: widget.service.messageInputSettings,
              ),
            ],
            if (section == _SettingsSection.updates)
              AppUpdatesSection(
                initialCheck: _updateCheck,
                checkOnOpen: widget.openUpdates,
              ),
            if (section == _SettingsSection.notifications) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.notifications_outlined),
                title: Text(
                  _t('Notification settings', 'Настройки уведомлений'),
                ),
                subtitle: Text(
                  _t(
                    'Manage alerts and sounds in system settings',
                    'Управление уведомлениями и звуками в настройках системы',
                  ),
                ),
                trailing: const Icon(Icons.open_in_new),
                onTap: Platform.isMacOS || Platform.isAndroid
                    ? PlatformService.openNotificationSettings
                    : null,
              ),
            ],
            if (section == _SettingsSection.storage) ...[
              StorageSettingsPanel(service: widget.service),
              const SizedBox(height: 24),
              DropdownButtonFormField<String>(
                initialValue: _ttl,
                decoration: const InputDecoration(
                  labelText: 'Chunk TTL',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: '1d', child: Text('1 day')),
                  DropdownMenuItem(value: '1w', child: Text('1 week')),
                  DropdownMenuItem(value: '1m', child: Text('1 month')),
                ],
                onChanged: (v) => setState(() => _ttl = v!),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save_outlined),
                label: Text(
                  _saving
                      ? _t('Saving…', 'Сохранение…')
                      : _t('Save', 'Сохранить'),
                ),
              ),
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

class _ReloginQrScannerScreen extends StatefulWidget {
  const _ReloginQrScannerScreen();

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
    await _controller.stop();
    if (mounted) Navigator.of(context).pop(value);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Scan relogin QR code')),
      body: SafeArea(
        top: false,
        child: Stack(
          fit: StackFit.expand,
          children: [
            MobileScanner(controller: _controller, onDetect: _onDetect),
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
            const Positioned(
              left: 24,
              right: 24,
              bottom: 32,
              child: Text(
                'Point the camera at a Huginn relogin QR code',
                textAlign: TextAlign.center,
                style: TextStyle(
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
  late final _controller = TextEditingController(text: widget.message.text);
  String? _error;
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Редактировать сообщение'),
    content: SizedBox(
      width: 480,
      child: TextField(
        controller: _controller,
        autofocus: true,
        minLines: 3,
        maxLines: 10,
        decoration: InputDecoration(
          labelText: 'Текст сообщения',
          errorText: _error,
          errorMaxLines: 3,
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () {
          if (_controller.text == widget.message.text) {
            Navigator.pop(context);
            return;
          }
          final updated = widget.service.editMessage(
            widget.message,
            _controller.text,
          );
          if (updated != null) {
            Navigator.pop(context, updated);
          } else {
            setState(
              () => _error =
                  widget.service.lastSendError ??
                  'Не удалось изменить сообщение',
            );
          }
        },
        child: const Text('Сохранить'),
      ),
    ],
  );
}
