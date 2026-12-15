import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:uuid/uuid.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/peer.dart';
import '../models/peer_link.dart';
import '../models/chat_message.dart';
import '../models/history_page.dart';
import '../models/config.dart';
import '../models/app_event.dart';
import '../models/rns_settings.dart';
import '../models/group_chat.dart';
import '../models/saved_messages.dart';
import '../models/file_download.dart';
import '../models/file_storage.dart';
import '../models/send_result.dart';
import '../ffi/messenger_bridge.dart' as bridge;
import 'event_poller.dart';
import 'active_chat.dart';
import 'account_login.dart';
import 'chat_draft.dart';
import 'frontend_cache.dart';
import 'chat_folder_library.dart';
import 'frontend_database.dart';
import 'sticker_library.dart';
import 'rns_multicast.dart';
import 'rns_settings_store.dart';
import 'message_input_settings.dart';
import 'notification_preferences.dart';
import 'appearance_settings.dart';

const _uuid = Uuid();

class MessengerService {
  MessengerService({
    StickerLibrary? stickers,
    FrontendDatabase? frontendDatabase,
    ChatFolderLibrary? chatFolders,
  }) : frontendDatabase = frontendDatabase ?? FrontendDatabase(),
       _providedChatFolders = chatFolders,
       _providedStickers = stickers;

  final FrontendDatabase frontendDatabase;
  final activeChat = ActiveChat();
  final _account = ValueNotifier<Object>(Object());
  ValueListenable<Object> get account => _account;
  (String?, String?, String?, int)? _identity;

  /// Use an opaque token for routes and async reads. Never put signing keys
  /// or account names into widget diagnostics.
  void refreshAccount() {
    final identity = (
      currentPeerKey,
      currentUserId,
      currentUsername,
      runtimeGeneration,
    );
    if (_identity == identity) return;
    _identity = identity;
    _account.value = Object();
    drafts.accountChanged();
  }

  final drafts = ChatDrafts();
  ChatDraft chatDraft(String chatId) => drafts.forChat(this, chatId);
  Future<bool> canReadDraftFile(DraftFile file) => file.canRead();
  late final AppearanceSettings appearanceSettings = AppearanceSettings(
    frontendDatabase,
  );
  late final MessageInputSettings messageInputSettings = MessageInputSettings(
    frontendDatabase,
  );
  late final notificationPreferences = NotificationPreferences(
    frontendDatabase,
  );
  final StickerLibrary? _providedStickers;
  late final StickerLibrary stickers =
      _providedStickers ?? StickerLibrary(store: frontendDatabase);
  late final FrontendCache _cache = FrontendCache(frontendDatabase);
  final ChatFolderLibrary? _providedChatFolders;
  late final ChatFolderLibrary chatFolders =
      _providedChatFolders ??
      ChatFolderLibrary(store: DatabaseChatFolderStore(frontendDatabase));
  int _handle = 0;
  bool _disposed = false;
  bool _transferringAccount = false;
  late final _accountSetup = AccountSetup(frontendDatabase);
  bool get needsLoginSetup => _accountSetup.needsLogin(currentUsername);
  Future<SendResult>? _activeAttachment;
  bool _useAutoInterface = false;
  RnsSettingsStore? _rnsStore;
  String? _currentUserId;
  String? _currentPeerKey;
  String? _currentUsername;
  String? _dbPath;
  String? _lastSendError;
  SendResult? _lastMessageResult;
  SendResult? get lastMessageResult => _lastMessageResult;
  MuninnConnectionState _muninnConnectionState =
      MuninnConnectionState.disconnected;
  void Function()? _stopEventListening;
  Future<void> _connectionChanges = Future<void>.value();
  int _pendingConnectionChanges = 0;
  final _eventCtrl = StreamController<AppEvent>.broadcast();
  final _peersCtrl = StreamController<List<Peer>>.broadcast();
  AppConfig _config = AppConfig();
  List<Peer> get _lastPeers => _cache.peers;
  set _lastPeers(List<Peer> value) => _cache.peers = value;
  Set<String> get _hiddenChatIds => _cache.hiddenChats;
  Map<String, String> get _filePaths => _cache.filePaths;
  Set<String> get _deletedMessageIds => _cache.deletedMessages;
  Map<String, ChatMessage> get messagePreviews =>
      Map.unmodifiable(_cache.previews);
  Future<void> flushFrontendCache() => _cache.flush();
  Object? get frontendCacheError => _cache.lastError;

  int get runtimeGeneration => _handle;
  bool wasMessageNotified(String key) => _cache.notifiedMessages.contains(key);
  void Function()? onNotificationWake;
  void wakeConnections() {
    if (isReady) bridge.messengerWakeConnections(_handle);
  }

  List<ChatMessage> pendingNotifications() {
    if (!isReady) return [];
    final data = jsonDecode(bridge.messengerPendingNotifications(_handle));
    if (data is! List) throw StateError('Could not read notification inbox');
    return data
        .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  void acknowledgeNotification(String id) {
    if (!bridge.messengerAckNotification(_handle, id).contains('"ok"')) {
      throw StateError('Could not acknowledge notification');
    }
  }

  bool get isReady => _handle > 0;
  String? get currentUserId => _currentUserId;
  String? get currentPeerKey => _currentPeerKey;
  String? get currentUsername => _currentUsername;
  String? get lastSendError => _lastSendError;
  String get savedMessagesName =>
      appearanceSettings.text('Saved Messages', 'Избранное');
  MuninnConnectionState get muninnConnectionState => _muninnConnectionState;
  Stream<AppEvent> get events => _eventCtrl.stream;
  Stream<List<Peer>> get peersStream => _peersCtrl.stream;
  AppConfig get config {
    if (isReady) _loadConfig();
    return _config;
  }

  List<Peer> get peers => _lastPeers;
  Map<String, String> get filePaths => _filePaths;

  Set<String> getHiddenChatIds() {
    if (_handle <= 0) return Set.unmodifiable(_hiddenChatIds);
    try {
      final hidden =
          (jsonDecode(bridge.messengerGetHiddenChats(_handle)) as List)
              .cast<String>()
              .toSet();
      _hiddenChatIds
        ..clear()
        ..addAll(hidden);
      for (final id in hidden) {
        forgetMessagePreview(id);
        markChatRead(id);
      }
      _cache.saveHidden();
    } catch (_) {
      // Keep the last known state if the native store is temporarily unavailable.
    }
    return Set.unmodifiable(_hiddenChatIds);
  }

  bool deleteChat(String chatId) {
    if (chatId == savedMessagesChatId) return false;
    if (_handle <= 0 || chatId.isEmpty) return false;
    try {
      final result =
          jsonDecode(bridge.messengerDeleteChat(_handle, chatId))
              as Map<String, dynamic>;
      if (result['status'] != 'ok') return false;
      _hiddenChatIds.add(chatId);
      chatDraft(chatId).clear();
      forgetMessagePreview(chatId);
      markChatRead(chatId);
      _cache.saveHidden();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<GroupChat?> createGroup(String name) async {
    if (_handle <= 0) return null;
    final r = bridge.messengerCreateGroup(_handle, name);
    try {
      final data = jsonDecode(r) as Map<String, dynamic>;
      if (data.containsKey('error')) return null;
      final group = GroupChat.fromJson(data);
      getGroups();
      return group;
    } catch (_) {
      return null;
    }
  }

  List<GroupChat> getGroups() {
    if (_handle <= 0) return List.unmodifiable(_cache.groups);
    final r = bridge.messengerGetGroups(_handle);
    try {
      _cache.groups = (jsonDecode(r) as List)
          .map((e) => GroupChat.fromJson(e as Map<String, dynamic>))
          .toList();
      _cache.saveGroups();
      return List.unmodifiable(_cache.groups);
    } catch (_) {
      return List.unmodifiable(_cache.groups);
    }
  }

  List<Peer> getPeers() {
    if (_handle <= 0) return List.unmodifiable(_lastPeers);
    final r = bridge.messengerGetPeers(_handle);
    try {
      _lastPeers = (jsonDecode(r) as List)
          .map((e) => Peer.fromJson(e as Map<String, dynamic>))
          .toList();
      _cache.savePeers();
      return List.unmodifiable(_lastPeers);
    } catch (_) {
      return List.unmodifiable(_lastPeers);
    }
  }

  bool setPeerName(String peerKey, String name) {
    if (!isReady) return false;
    try {
      final result = jsonDecode(
        bridge.messengerSetPeerName(_handle, peerKey, name),
      );
      if (result['status'] != 'ok') return false;
      loadPeers();
      _eventCtrl.add(PeersEvent(_lastPeers));
      return true;
    } catch (_) {
      return false;
    }
  }

  List<ChatMessage> getGroupInvitations() {
    if (_handle <= 0) return const [];
    final data = jsonDecode(bridge.messengerGetGroupInvitations(_handle));
    if (data is! List) return const [];
    return data
        .whereType<Map<String, dynamic>>()
        .map(ChatMessage.fromJson)
        .where((m) => m.groupInvitation?.status == 'pending')
        .toList();
  }

  ChatMessage respondGroupInvitation(String messageId, {required bool accept}) {
    if (!isReady || messageId.isEmpty) throw StateError('invalid_request');
    final response =
        jsonDecode(
              bridge.messengerRespondGroupInvitation(
                _handle,
                messageId,
                accept,
              ),
            )
            as Map<String, dynamic>;
    if (response['error'] case final String error) throw StateError(error);
    final message = ChatMessage.fromJson(response);
    if (message.msgId != messageId ||
        message.groupInvitation?.status != (accept ? 'accepted' : 'declined')) {
      throw StateError('invitation_storage');
    }
    if (accept) getGroups();
    rememberMessagePreview(message.chatId, message);
    return message;
  }

  bool inviteToGroup(String groupUid, String userId) {
    if (_handle <= 0) return false;
    final r = bridge.messengerInviteToGroup(_handle, groupUid, userId);
    final response = jsonDecode(r);
    return response is Map &&
        response['status'] == 'ok' &&
        response['error'] == null;
  }

  String? generateReloginSignature() {
    if (_handle <= 0) return null;
    final r = bridge.messengerGenerateReloginSignature(_handle);
    try {
      final data = jsonDecode(r) as Map<String, dynamic>;
      if (data.containsKey('error')) return null;
      return data['signature'] as String?;
    } catch (_) {
      return null;
    }
  }

  @protected
  Future<bool> requestAccountTransfer(int handle, String signature) =>
      bridge.messengerApplyReloginSignatureAsync(handle, signature);

  Future<AccountTransferResult> applyReloginSignature(String signature) {
    final key = signature.trim();
    if (key.isEmpty ||
        key.contains('\x00') ||
        !isReady ||
        _disposed ||
        _activeAttachment != null ||
        _pendingConnectionChanges > 0) {
      return Future.value(AccountTransferResult.failed);
    }
    return runConnectionChange(() async {
      final saved = config;
      if (!await _prepareRnsConfig(saved.rnsConfig, saved.muninnAddr) ||
          !isReady ||
          _disposed ||
          _activeAttachment != null) {
        return AccountTransferResult.failed;
      }

      // Hand exclusive use of the handle to the worker. In particular, a
      // synchronous read or dispose must not wait behind native profile locks.
      _stopEventListening?.call();
      _stopEventListening = null;
      final handle = _handle;
      _handle = 0;
      _transferringAccount = true;
      bool imported;
      try {
        imported = await requestAccountTransfer(handle, key);
      } catch (_) {
        imported = false;
      } finally {
        _transferringAccount = false;
      }
      if (_disposed) {
        await bridge.messengerDestroyAsync(handle);
        return AccountTransferResult.failed;
      }
      _handle = handle;
      if (!imported) {
        _startPolling();
        _poll();
        return AccountTransferResult.failed;
      }

      // The import has committed. Even if restarting fails, never expose
      // the previous profile or ask the user to apply a second transfer.
      _loadMe();
      _config.username = _currentUsername ?? '';
      _loadConfig();
      final importedConfig = _config;
      final scope = _cacheScope;
      _cache.reset(scope);
      refreshAccount();
      unawaited(chatFolders.open(scope));
      try {
        await Future.wait([
          stopCore(),
          _accountSetup.open(scope, _currentUsername, imported: true),
        ]);
        if (!_disposed && await _startSavedCore(importedConfig)) {
          return AccountTransferResult.restored;
        }
      } catch (_) {
        // The committed profile remains available for a connection retry.
      }
      return AccountTransferResult.reconnect;
    });
  }

  /// Only the setup flow owns generated configs. An explicit path passed to
  /// init by another caller must never trigger creation of an empty template.
  Future<bool> initFromStore(
    RnsSettingsStore store,
    RnsSettings settings, {
    String? dbPath,
  }) async {
    final ok = await init(
      muninnAddr: settings.address,
      dbPath: dbPath,
      rnsConfig: store.configPath,
      useAutoInterface: settings.usesAuto,
    );
    if (ok) _rnsStore = store;
    return ok;
  }

  Future<bool> _prepareRnsConfig(String path, String address) async {
    if (await File(path).exists()) return true;
    final store = _rnsStore;
    if (store == null ||
        path != store.configPath ||
        path != _config.rnsConfig ||
        address != _config.muninnAddr) {
      return false;
    }
    try {
      // Rebuild only our missing generated file, never a directory, dangling
      // link, uncommitted candidate or a path from another connection.
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return false;
      }
      final saved = await store.load();
      if (saved == null || saved.address != address) return false;
      await store.writeConfig(saved);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> init({
    String? username,
    required String muninnAddr,
    String? dbPath,
    String chunkTtl = '1w',
    required String rnsConfig,
    bool? useAutoInterface,
  }) async {
    if (_disposed || _transferringAccount) return false;
    if (isReady) return true;
    muninnAddr = AppConfig.normalizeMuninnAddr(muninnAddr);
    if (!AppConfig.isValidMuninnAddr(muninnAddr) ||
        rnsConfig.trim().isEmpty ||
        !await File(rnsConfig).exists()) {
      return false;
    }
    _setMuninnConnectionState(MuninnConnectionState.connecting);
    username ??= _uuid.v4();
    dbPath ??= await _defaultDbPath();
    _dbPath = dbPath;
    try {
      await frontendDatabase.initialize();
      await messageInputSettings.load();
      await appearanceSettings.load();
    } catch (_) {
      _setMuninnConnectionState(MuninnConnectionState.disconnected);
      return false;
    }
    _useAutoInterface = useAutoInterface ?? _useAutoInterface;
    await RnsMulticast.setEnabled(_useAutoInterface);
    try {
      _handle = await bridge.messengerCreateAsync(
        username,
        muninnAddr,
        dbPath,
        chunkTtl,
        rnsConfig: rnsConfig,
      );
    } catch (_) {
      await RnsMulticast.setEnabled(false);
      _setMuninnConnectionState(MuninnConnectionState.disconnected);
      rethrow;
    }
    if (_handle <= 0) {
      await RnsMulticast.setEnabled(false);
      _setMuninnConnectionState(MuninnConnectionState.disconnected);
      return false;
    }
    if (_disposed) {
      await stopCore();
      return false;
    }
    final previousId = _loadMe();
    _loadConfig();
    try {
      final endpoint = _currentUserId;
      if (endpoint == null ||
          endpoint.isEmpty ||
          (_currentPeerKey ?? '').isEmpty) {
        throw StateError('Missing account identity');
      }
      // Prefer the last endpoint cache over its older UUID snapshot.
      final login = _currentUsername;
      if (login != null && login.isNotEmpty) {
        await frontendDatabase.migrateCache(
          FrontendCache.scopeFor(dbPath, endpoint, login),
          _cacheScope,
        );
      }
      // The core returns the old UUID only for the same signing identity.
      if (previousId != null &&
          previousId.isNotEmpty &&
          login != null &&
          login.isNotEmpty) {
        await frontendDatabase.migrateCache(
          FrontendCache.scopeFor(dbPath, previousId, login),
          _cacheScope,
        );
      }
      await _cache.open(_cacheScope);
      await _accountSetup.open(_cacheScope, _currentUsername);
    } catch (_) {
      await stopCore();
      _setMuninnConnectionState(MuninnConnectionState.disconnected);
      return false;
    }
    if (_disposed) return false;
    refreshAccount();
    await chatFolders.open(_cacheScope);
    if (_disposed) return false;
    getHiddenChatIds();
    getGroups();
    loadPeers();
    _startPolling();
    return true;
  }

  /// Reticulum owns process-wide state: await shutdown before creating a core.
  Future<void> stopCore() async {
    _stopEventListening?.call();
    _stopEventListening = null;

    final handle = _handle;
    _handle = 0;
    if (handle > 0) {
      await _activeAttachment;
      await bridge.messengerDestroyAsync(handle);
    }
    await RnsMulticast.setEnabled(false);
    _setMuninnConnectionState(MuninnConnectionState.disconnected);
  }

  /// Serialize complete connection attempts, including config writes and rollback.
  Future<T> runConnectionChange<T>(Future<T> Function() action) {
    _pendingConnectionChanges++;
    final result = _connectionChanges.then((_) => action());
    _connectionChanges = result.then<void>(
      (_) => _pendingConnectionChanges--,
      onError: (Object error, StackTrace stack) {
        _pendingConnectionChanges--;
      },
    );
    return result;
  }

  Future<bool> recoverRnsConnection() {
    // A settings search owns the core until it either commits or rolls back.
    if (_pendingConnectionChanges > 0 ||
        !_config.hasRnsConnection ||
        _dbPath == null) {
      return Future.value(false);
    }
    return runConnectionChange(() async {
      final saved = config;
      if (isReady &&
          !await _prepareRnsConfig(saved.rnsConfig, saved.muninnAddr)) {
        return false;
      }
      await stopCore();
      return _startSavedCore(saved);
    });
  }

  /// Called only from inside a connection change. Re-entering the public
  /// recovery queue from a save would wait on the save itself.
  Future<bool> _startSavedCore(AppConfig saved) async {
    if (!saved.hasRnsConnection || saved.username.trim().isEmpty) return false;
    try {
      if (_rnsStore != null &&
          !await _prepareRnsConfig(saved.rnsConfig, saved.muninnAddr)) {
        return false;
      }
      return await init(
        username: saved.username,
        muninnAddr: saved.muninnAddr,
        dbPath: _dbPath ?? saved.dbPath,
        chunkTtl: saved.chunkTtl,
        rnsConfig: saved.rnsConfig,
        useAutoInterface: _useAutoInterface,
      );
    } catch (_) {
      return false;
    }
  }

  Future<bool> saveRnsConfig(AppConfig updated) =>
      runConnectionChange(() => _saveRnsConfig(updated));

  Future<bool> _saveRnsConfig(AppConfig updated) async {
    if (!updated.hasRnsConnection || updated.username.trim().isEmpty) {
      return false;
    }
    // A previous attempt may already have committed SQLite before startup
    // failed. Reopen that database before deciding whether another write is
    // needed. A user can also change the form while the core is stopped.
    if (!isReady && (!await _startSavedCore(config) || !isReady)) return false;
    final active = config;
    if (updated.username != active.username &&
        loginError(updated.username) != null) {
      return false;
    }
    if (active.username == updated.username &&
        active.chunkTtl == updated.chunkTtl &&
        active.muninnAddr == updated.muninnAddr &&
        active.rnsConfig == updated.rnsConfig) {
      return true;
    }
    if (!await _prepareRnsConfig(updated.rnsConfig, updated.muninnAddr)) {
      return false;
    }
    final result = bridge.messengerSaveConfig(
      _handle,
      jsonEncode(updated.toJson()),
    );
    if (!result.contains('"ok"')) return false;
    _config = updated;
    await stopCore();
    return _startSavedCore(updated);
  }

  Future<String> _defaultDbPath() async {
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      final dir = await getApplicationDocumentsDirectory();
      return '${dir.path}/huginn.db';
    }
    return 'huginn.db';
  }

  void dispose() {
    _disposed = true;
    unawaited(RnsMulticast.setEnabled(false));
    _account.dispose();
    activeChat.dispose();
    drafts.dispose();
    stickers.dispose();
    chatFolders.dispose();
    messageInputSettings.dispose();
    appearanceSettings.dispose();
    _cache.dispose();
    _stopEventListening?.call();
    _stopEventListening = null;
    if (_handle > 0) {
      final handle = _handle;
      _handle = 0;
      final active = _activeAttachment;
      if (active == null) {
        bridge.messengerDestroy(handle);
      } else {
        unawaited(active.then((_) => bridge.messengerDestroyAsync(handle)));
      }
    }
    _eventCtrl.close();
    _peersCtrl.close();
  }

  void _startPolling() {
    final handle = _handle;
    _stopEventListening = bridge.messengerListenEvents(handle, () {
      if (_handle == handle) _poll();
    });
  }

  void _setMuninnConnectionState(MuninnConnectionState state) {
    if (_disposed || _muninnConnectionState == state) return;
    _muninnConnectionState = state;
    _eventCtrl.add(MuninnConnectionEvent(state));
  }

  void _poll() {
    if (_handle <= 0) return;
    final handle = _handle;
    final count = drainNativeEvents(
      readEvent: (timeoutMs) => bridge.messengerGetEvent(_handle, timeoutMs),
      onEvent: _handleEvent,
    );
    if (count == maxEventsPerPoll) {
      scheduleMicrotask(() {
        if (_handle == handle) _poll();
      });
    }
    onNotificationWake?.call();
  }

  void _handleEvent(String json) {
    try {
      final data = jsonDecode(json) as Map<String, dynamic>;
      final type = data['type'] as String?;
      final raw = data['data'];
      if (type == 'muninn_connection' && raw != null) {
        final state = (raw as Map<String, dynamic>)['state'] as String;
        _setMuninnConnectionState(MuninnConnectionState.values.byName(state));
      } else if (type == 'peers' && raw != null) {
        final list = (raw as List)
            .map((e) => Peer.fromJson(e as Map<String, dynamic>))
            .toList();
        _lastPeers = list;
        _cache.savePeers();
        _peersCtrl.add(list);
        _eventCtrl.add(PeersEvent(list));
      } else if ((type == 'message' || type == 'message_edited') &&
          raw != null) {
        final msg = ChatMessage.fromJson(raw as Map<String, dynamic>);
        if (!msg.isHidden && !_deletedMessageIds.contains(msg.msgId)) {
          _rememberFilePaths([msg]);
          if (msg.chatId.isNotEmpty) {
            if (type != 'message_edited' && _hiddenChatIds.remove(msg.chatId)) {
              _cache.saveHidden();
            }
            rememberMessagePreview(msg.chatId, msg);
          }
          if (type != 'message_edited') markMessageUnread(msg);
          _eventCtrl.add(MessageEvent(msg, edited: type == 'message_edited'));
        }
      } else if (type == 'file_ready' && raw != null) {
        final m = raw as Map<String, dynamic>;
        final fileId = m['file_id'] as String? ?? '';
        final filePath = m['file_path'] as String? ?? '';
        final filename = m['filename'] as String? ?? '';
        final senderId = m['sender_id'] as String? ?? '';
        if (fileId.isNotEmpty && filePath.isNotEmpty) {
          _filePaths[fileId] = filePath;
          _cache.saveFilePaths();
          _eventCtrl.add(
            FileReadyEvent(
              fileId: fileId,
              filePath: filePath,
              filename: filename,
              senderId: senderId,
            ),
          );
        }
      }
    } catch (_) {}
  }

  String? _loadMe() {
    _currentUserId = null;
    _currentPeerKey = null;
    _currentUsername = null;
    if (_handle <= 0) return null;
    final json = bridge.messengerGetMe(_handle);
    if (json.isNotEmpty) {
      try {
        final data = jsonDecode(json) as Map<String, dynamic>;
        _currentUserId = data['id'] as String?;
        _currentPeerKey = data['peer_key'] as String?;
        _currentUsername = data['username'] as String?;
        return data['legacy_peer_id'] as String?;
      } catch (_) {}
    }
    return null;
  }

  void _loadConfig() {
    if (_handle <= 0) return;
    final json = bridge.messengerGetConfig(_handle);
    if (json.isNotEmpty) {
      try {
        _config = AppConfig.fromJson(jsonDecode(json) as Map<String, dynamic>);
      } catch (_) {}
    }
  }

  void loadPeers() {
    if (_handle <= 0) return;
    final json = bridge.messengerGetPeers(_handle);
    if (json.isNotEmpty) {
      try {
        _lastPeers = (jsonDecode(json) as List)
            .map((e) => Peer.fromJson(e as Map<String, dynamic>))
            .toList();
        _cache.savePeers();
        _peersCtrl.add(_lastPeers);
      } catch (_) {}
    }
  }

  void refreshPeers() => loadPeers();

  List<Peer> searchPeers(String query) {
    final value = query.trim();
    final local = peers;
    final link = PeerLink.tryParse(value);
    if (link != null) {
      for (final peer in local) {
        if (peer.key == link.peerKey) return [peer];
      }
      // The exact identity from a shared link can open a chat immediately.
      // The core resolves its delivery keys/endpoints when sending a message.
      return [Peer(login: link.login, signatureKey: link.signatureKey)];
    }
    final needle = value.toLowerCase();
    return local
        .where(
          (peer) =>
              peer.key.toLowerCase().contains(needle) ||
              peer.displayName.toLowerCase().contains(needle),
        )
        .toList();
  }

  /// Results are applied by the owner after checking for newer events, chat
  /// deletion or an account switch while SQLite was working.
  Future<Map<String, ChatMessage>> getChatPreviews(
    Iterable<String> chatIds,
  ) async {
    final ids = chatIds.toSet();
    if (ids.isEmpty) return {};
    final handle = _handle;
    if (handle <= 0) throw const HistoryReadException();
    final messages = await bridge.messengerGetChatPreviews(handle, ids);
    if (handle != _handle) throw const HistoryReadException();
    return messages;
  }

  Future<HistoryPage> getHistoryPage(
    String chatId, {
    int limit = 64,
    String? before,
  }) async {
    final handle = _handle;
    if (handle <= 0) throw const HistoryReadException();
    final page = await bridge.messengerGetHistoryPage(
      handle,
      chatId,
      limit: limit,
      before: before,
    );
    if (handle != _handle) throw const HistoryReadException();
    _rememberFilePaths(page.messages, history: true);
    return page;
  }

  Future<List<ChatMessage>> getMessages(String peerId) async {
    if (_handle <= 0) throw const HistoryReadException();
    final messages = HistoryPage.decodeList(
      bridge.messengerGetMessages(_handle, peerId),
    );
    _rememberFilePaths(messages, history: true);
    return messages;
  }

  /// Retained for clients using the old API. Interactive history uses cursors.
  Future<List<ChatMessage>> getMessagesPaginated(
    String peerId, {
    int limit = 64,
    int offset = 0,
  }) async {
    if (_handle <= 0) throw const HistoryReadException();
    final list = HistoryPage.decodeList(
      bridge.messengerGetMessagesPaginated(_handle, peerId, limit, offset),
    );
    _rememberFilePaths(list, history: true);
    if (offset == 0) {
      if (list.isEmpty) {
        forgetMessagePreview(peerId);
      } else {
        rememberMessagePreview(peerId, list.first);
      }
    }
    return list.reversed.toList();
  }

  /// Keep the established text contract: true when the draft was saved to
  /// history. Use lastMessageResult to distinguish queueing from a saved error.
  bool sendMessage(
    String to,
    String text, {
    int ttl = 0,
    String? replyToMessageId,
  }) {
    _lastMessageResult = null;
    if (_handle <= 0) {
      _lastSendError = 'Messenger is not ready';
      return false;
    }
    final r = replyToMessageId == null
        ? bridge.messengerSendMessage(_handle, to, text, ttl)
        : bridge.messengerSendMessageJson(
            _handle,
            jsonEncode({
              'chat_id': to,
              'text': text,
              'ttl_seconds': ttl,
              'reply_parameters': {'message_id': replyToMessageId},
            }),
          );
    final result = _lastMessageResult = SendResult.fromResponse(r);
    _lastSendError = result.saved ? null : result.error;
    return result.saved;
  }

  ChatMessage? editMessage(ChatMessage original, String text) {
    if (_handle <= 0) {
      _lastSendError = 'Messenger is not ready';
      return null;
    }
    final response = bridge.messengerEditMessage(
      _handle,
      jsonEncode({
        'message_id': original.msgId,
        'chat_id': original.chatId,
        'text': text,
        'expected_revision': original.revision,
        'expected_revision_id': original.revisionId,
      }),
    );
    if (!_acceptSendResult(response)) return null;
    final data = jsonDecode(response) as Map<String, dynamic>;
    final message = ChatMessage.fromJson(
      data['message'] as Map<String, dynamic>,
    );
    rememberMessagePreview(message.chatId, message);
    _eventCtrl.add(MessageEvent(message, edited: true));
    return message;
  }

  bool sendCallback(
    String messageId,
    int row,
    int column, {
    int? expectedRevision,
    String expectedRevisionId = '',
  }) {
    if (_handle <= 0) {
      _lastSendError = 'Messenger is not ready';
      return false;
    }
    return _acceptSendResult(
      bridge.messengerSendCallback(
        _handle,
        jsonEncode({
          'message_id': messageId,
          'row': row,
          'column': column,
          'expected_revision': ?expectedRevision,
          'expected_revision_id': expectedRevisionId,
        }),
      ),
    );
  }

  /// Use an isolate for native file I/O, encryption and persistence. Allow
  /// at most one file operation per core, including manual retries.
  /// [ttl] applies to the message chunks only. File retention is set by the core.
  Future<SendResult> sendAttachment(
    String to,
    String text,
    String filePath, {
    int ttl = 0,
    String? replyToMessageId,
  }) => _prepareAttachment(
    (handle) => bridge.messengerSendAttachmentAsync(
      handle,
      jsonEncode({
        'chat_id': to,
        'text': text,
        'files': [filePath],
        'ttl_seconds': ttl,
        if (replyToMessageId != null)
          'reply_parameters': {'message_id': replyToMessageId},
      }),
    ),
  );

  Future<SendResult> retryAttachment(String messageId) => _prepareAttachment(
    (handle) => bridge.messengerRetryMessageAsync(handle, messageId),
  );

  Future<SendResult> _prepareAttachment(
    Future<String> Function(int) run,
  ) async {
    if (!isReady) return const SendResult.rejected('Messenger is not ready');
    if (_activeAttachment != null) {
      return const SendResult.rejected('Another attachment is being prepared');
    }
    final handle = _handle;
    Future<SendResult> prepare() async {
      try {
        return SendResult.fromResponse(await run(handle));
      } catch (_) {
        return const SendResult.rejected('Could not prepare attachment');
      }
    }

    try {
      final pending = _activeAttachment = prepare();
      final result = await pending;
      if (_handle == handle) {
        _lastSendError = result.queued ? null : result.error;
        final msg = result.message;
        if (msg != null && msg.chatId.isNotEmpty) {
          rememberMessagePreview(msg.chatId, msg);
        }
      }
      return result;
    } finally {
      _activeAttachment = null;
    }
  }

  /// Legacy synchronous API. Like [sendAttachment], [ttl] only affects the
  /// message chunks. Interactive clients should call [sendAttachment].
  bool sendFile(
    String to,
    String text,
    String filePath, {
    int ttl = 0,
    String? replyToMessageId,
  }) {
    if (_handle <= 0) {
      _lastSendError = 'Messenger is not ready';
      return false;
    }
    final r = replyToMessageId == null
        ? bridge.messengerSendFile(_handle, to, text, filePath, ttl)
        : bridge.messengerSendMessageJson(
            _handle,
            jsonEncode({
              'chat_id': to,
              'text': text,
              'files': [filePath],
              'ttl_seconds': ttl,
              'reply_parameters': {'message_id': replyToMessageId},
            }),
          );
    final result = SendResult.fromResponse(r);
    _lastSendError = result.queued ? null : result.error;
    return result.queued;
  }

  bool _acceptSendResult(String response) {
    try {
      final result = jsonDecode(response) as Map<String, dynamic>;
      if (result['status'] == 'ok') {
        _lastSendError = null;
        return true;
      }
      _lastSendError = result['error'] as String? ?? 'Failed to queue message';
    } catch (_) {
      _lastSendError = 'Invalid response while queuing message';
    }
    return false;
  }

  ChatMessage? retryMessage(String msgId) {
    if (!isReady) return null;
    final response = bridge.messengerRetryMessage(_handle, msgId);
    if (!_acceptSendResult(response)) return null;
    final result = jsonDecode(response) as Map<String, dynamic>;
    final message = ChatMessage.fromJson(
      result['message'] as Map<String, dynamic>,
    );
    if (message.chatId.isNotEmpty) {
      rememberMessagePreview(message.chatId, message);
    }
    return message;
  }

  bool deleteFailedMessage(String chatId, String msgId) {
    if (!isReady) return false;
    final response = bridge.messengerDeleteFailedMessage(_handle, msgId);
    final result = jsonDecode(response) as Map<String, dynamic>;
    if (result['status'] != 'ok') return false;
    _deletedMessageIds.add(msgId);
    _cache.saveDeleted();
    forgetMessagePreview(chatId);
    _eventCtrl.add(MessageDeletedEvent(chatId, msgId));
    return true;
  }

  bool isOnline(String peerId) {
    if (_handle <= 0) return false;
    return bridge.messengerIsPeerOnline(_handle, peerId);
  }

  bool setDownloadsDir(String path) {
    if (_handle <= 0) return false;
    final r = bridge.messengerSetDownloadsDir(_handle, path);
    return r.contains('"ok"');
  }

  Future<StoredFile?> storedFile(String id) async {
    if (id.isEmpty) return null;
    final files = await getPersonalFileStorage();
    return files.where((file) => file.fileId == id).firstOrNull;
  }

  /// A received path can disappear or be reassigned to a different file.
  /// Consult native storage before every open, export or forward.
  Future<String?> localFilePath(FileMeta file, {StoredFile? stored}) async {
    var path = file.filePath;
    if (file.fileId.isNotEmpty) {
      stored ??= await storedFile(file.fileId);
      if (stored == null || stored.fileId != file.fileId) return null;
      if (stored.status == DownloadStatus.ready ||
          stored.status == DownloadStatus.original) {
        if (stored.localPath.isNotEmpty) path = stored.localPath;
      } else {
        return null;
      }
    }
    return path.isNotEmpty && await File(path).exists() ? path : null;
  }

  Future<List<FileDownload>> getFileDownloads() async {
    if (!isReady) throw StateError('Messenger is not ready');
    final data = jsonDecode(bridge.messengerGetFileDownloads(_handle));
    if (data is! List) throw StateError('Failed to load downloads');
    return data
        .map((item) => FileDownload.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  Future<void> cancelFileDownload(String fileId) async {
    if (!isReady) throw StateError('Messenger is not ready');
    final data =
        jsonDecode(bridge.messengerCancelFileDownload(_handle, fileId))
            as Map<String, dynamic>;
    if (data['status'] != 'ok') {
      throw StateError('Failed to cancel download');
    }
  }

  Future<void> retryFileDownload(String fileId) async {
    if (!isReady || fileId.isEmpty) throw StateError('File is unavailable');
    final response = jsonDecode(
      await bridge.messengerRetryFileDownload(_handle, fileId),
    );
    if (response is! Map || response['status'] != 'ok') {
      throw StateError('Could not restart download');
    }
  }

  Future<List<StoredFile>> getPersonalFileStorage() async {
    if (!isReady) throw StateError('Messenger is not ready');
    final data = jsonDecode(
      await bridge.messengerGetPersonalFileStorage(_handle),
    );
    if (data is! List) throw StateError('Could not load storage');
    return data
        .map((item) => StoredFile.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  Future<void> clearPersonalFileChunks(List<String> fileIds) async {
    if (!isReady) throw StateError('Messenger is not ready');
    final data =
        jsonDecode(
              await bridge.messengerClearPersonalFileChunks(
                _handle,
                jsonEncode(fileIds),
              ),
            )
            as Map<String, dynamic>;
    if (data['status'] != 'ok') {
      throw StateError('Could not clear selected chunks');
    }
  }

  Future<void> deletePersonalDownloads(List<String> fileIds) async {
    if (!isReady) throw StateError('Messenger is not ready');
    final generation = runtimeGeneration;
    final selected = {
      for (final id in fileIds)
        if (_filePaths.containsKey(id)) id: _filePaths[id]!,
    };
    var success = false;
    try {
      final data =
          jsonDecode(
                await bridge.messengerDeletePersonalDownloads(
                  _handle,
                  jsonEncode(fileIds),
                ),
              )
              as Map<String, dynamic>;
      if (data['status'] != 'ok') {
        throw StateError('Could not delete selected downloads');
      }
      success = true;
    } finally {
      // Reconcile only the selected IDs, including partial failures. Never
      // scan the entire account synchronously or remove an existing original.
      final removed = <String, String>{};
      for (final entry in selected.entries) {
        if (generation != runtimeGeneration) break;
        if (!success && await File(entry.value).exists()) continue;
        if (generation == runtimeGeneration &&
            _filePaths[entry.key] == entry.value) {
          removed[entry.key] = _filePaths.remove(entry.key)!;
        }
      }
      if (runtimeGeneration == generation && removed.isNotEmpty) {
        _eventCtrl.add(FilesRemovedEvent(removed));
        _cache.saveFilePaths();
        await _cache.flush();
      }
    }
  }

  Future<bool> setUsername(String username) => runConnectionChange(() {
    if (loginError(username) != null) return Future.value(false);
    final current = config;
    return _saveRnsConfig(
      AppConfig(
        username: username.trim(),
        muninnAddr: current.muninnAddr,
        chunkTtl: current.chunkTtl,
        dbPath: current.dbPath,
        rnsConfig: current.rnsConfig,
      ),
    );
  });

  String get _cacheScope => FrontendCache.scopeFor(
    _dbPath!,
    _currentPeerKey ?? '',
    _currentUsername ?? '',
  );

  bool hasUnreadMessages(String chatId) => _cache.unreadChats.contains(chatId);

  /// Signed messages always identify the account. A bare login is safe for
  /// old records only when it does not also identify a local contact.
  bool isOwnMessage(ChatMessage message) {
    final key = message.authorKey;
    if (key.isNotEmpty) return key == currentPeerKey;
    if (message.sendFailed || message.chatId == savedMessagesChatId) {
      return true;
    }
    return isOwnIdentity(message.from, chatId: message.chatId);
  }

  bool isOwnIdentity(String identity, {String? chatId}) {
    if (identity.isEmpty) return false;
    if (identity == currentPeerKey || identity == currentUserId) return true;
    if (identity != currentUsername) return false;
    if (chatId != currentPeerKey &&
        chatId != null &&
        chatId.startsWith('$identity:')) {
      return false;
    }
    return !peers.any(
      (peer) => peer.key != currentPeerKey && peer.displayLogin == identity,
    );
  }

  /// Track live arrivals only; loading history or previews must not mark a chat.
  void markMessageUnread(ChatMessage message) {
    if (message.isHidden) return;
    if (message.chatId.isEmpty ||
        wasMessageNotified(message.msgId) ||
        message.chatId == savedMessagesChatId ||
        message.from.isEmpty ||
        isOwnMessage(message) ||
        _hiddenChatIds.contains(message.chatId) ||
        _deletedMessageIds.contains(message.msgId)) {
      return;
    }
    if (_cache.unreadChats.add(message.chatId)) {
      _cache.saveUnread();
      _eventCtrl.add(ChatReadStateChangedEvent(message.chatId));
    }
  }

  Future<void> acknowledgeNotifications(List<String> ids) =>
      bridge.messengerAckNotifications(_handle, ids);

  /// Confirm only IDs read successfully on the visible route. They may be
  /// behind a full page of deferred alerts, or already in a dispatcher snapshot.
  Future<void> acknowledgeReadMessages(
    String chatId,
    Iterable<ChatMessage> messages,
  ) async {
    if (!isReady) return;
    final ids = {
      for (final m in messages)
        if (!m.isHidden &&
            !isOwnMessage(m) &&
            m.msgId.isNotEmpty &&
            (m.chatId.isEmpty || m.chatId == chatId))
          m.msgId,
    };
    if (ids.isEmpty) return;
    final generation = runtimeGeneration;
    _rememberNotifications(ids);
    try {
      await acknowledgeNotifications(ids.toList());
    } catch (_) {
      // The next inbox drain can retry each persisted read ID without
      // displaying it or restoring its unread badge.
      if (runtimeGeneration == generation) onNotificationWake?.call();
    }
  }

  void markChatRead(String chatId) {
    if (_cache.unreadChats.remove(chatId)) {
      _cache.saveUnread();
      _eventCtrl.add(ChatReadStateChangedEvent(chatId));
    }
  }

  void rememberMessagePreview(String chatId, ChatMessage message) {
    if (message.isHidden) return;
    if (_hiddenChatIds.contains(chatId) ||
        _deletedMessageIds.contains(message.msgId)) {
      return;
    }
    final previous = _cache.previews[chatId];
    if (previous != null &&
        message.msgId.isNotEmpty &&
        previous.msgId == message.msgId &&
        !message.shouldReplace(previous)) {
      return;
    }
    if (previous != null && ChatMessage.compareHistory(message, previous) < 0) {
      return;
    }
    _cache.previews[chatId] = message;
    _cache.savePreview(chatId);
  }

  void forgetMessagePreview(String chatId) {
    if (_cache.previews.remove(chatId) != null) {
      _cache.savePreview(chatId);
    }
  }

  void _rememberFilePaths(
    Iterable<ChatMessage> messages, {
    bool history = false,
  }) {
    var changed = false;
    for (final message in messages) {
      for (final file in message.files) {
        if (file.fileId.isNotEmpty && file.filePath.isNotEmpty) {
          if (_filePaths[file.fileId] != file.filePath) {
            _filePaths[file.fileId] = file.filePath;
            changed = true;
          }
        } else if (history && _filePaths.remove(file.fileId) != null) {
          // History is resolved by the core. A missing path invalidates an
          // old thumbnail, even if another download now has the same name.
          changed = true;
        }
      }
    }
    if (changed) _cache.saveFilePaths();
  }

  bool markMessageForNotification(String key) {
    if (wasMessageNotified(key)) return false;
    _rememberNotifications([key]);
    return true;
  }

  void _rememberNotifications(Iterable<String> keys) {
    final notified = _cache.notifiedMessages;
    final additions = keys.where((key) => !notified.contains(key)).toList();
    if (additions.isEmpty) return;
    notified.addAll(additions);
    if (notified.length > 256) notified.removeRange(0, notified.length - 256);
    _cache.saveNotifications();
  }
}
