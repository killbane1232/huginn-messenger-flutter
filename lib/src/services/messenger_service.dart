import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'package:path_provider/path_provider.dart';
import '../models/peer.dart';
import '../models/peer_link.dart';
import '../models/chat_message.dart';
import '../models/config.dart';
import '../models/muninn_ice_config.dart';
import '../models/app_event.dart';
import '../models/group_chat.dart';
import '../models/saved_messages.dart';
import '../models/file_download.dart';
import '../models/file_storage.dart';
import '../ffi/messenger_bridge.dart' as bridge;
import 'event_poller.dart';
import 'active_chat.dart';
import 'frontend_cache.dart';
import 'chat_folder_library.dart';
import 'frontend_database.dart';
import 'sticker_library.dart';
import 'rns_multicast.dart';
import 'message_input_settings.dart';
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
  late final AppearanceSettings appearanceSettings = AppearanceSettings(
    frontendDatabase,
  );
  late final MessageInputSettings messageInputSettings = MessageInputSettings(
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
  bool _useAutoInterface = false;
  String? _currentUserId;
  String? _currentPeerKey;
  String? _currentUsername;
  String? _dbPath;
  String? _lastSendError;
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
        _cache.previews.remove(id);
        markChatRead(id);
      }
      _cache.save();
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
      _cache.previews.remove(chatId);
      markChatRead(chatId);
      _cache.save();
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
      _cache.save();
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
      _cache.save();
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

  bool inviteToGroup(String groupUid, String userId) {
    if (_handle <= 0) return false;
    final r = bridge.messengerInviteToGroup(_handle, groupUid, userId);
    return r.contains('"ok"');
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

  bool applyReloginSignature(String signature) {
    if (_handle <= 0) return false;
    final r = bridge.messengerApplyReloginSignature(_handle, signature);
    if (!r.contains('"ok"')) return false;
    return _recreate(_currentUsername ?? _config.username, resetCache: true);
  }

  Future<bool> init({
    String? username,
    String muninnAddr = '',
    String? dbPath,
    String chunkTtl = '1w',
    List<String>? muninnServers,
    Map<String, MuninnIceConfig>? muninnIce,
    String? rnsConfig,
    bool? useAutoInterface,
  }) async {
    if (isReady) return true;
    muninnAddr = AppConfig.normalizeMuninnAddr(muninnAddr);
    if (muninnAddr.isNotEmpty && !AppConfig.isValidMuninnAddr(muninnAddr)) {
      return false;
    }
    if (muninnServers != null) {
      final candidates = AppConfig(
        muninnAddr: muninnAddr,
        muninnServers: muninnServers,
      ).allMuninnServers;
      if (candidates.isEmpty ||
          candidates.length > AppConfig.maxMuninnServers ||
          !candidates.every(AppConfig.isValidMuninnAddr)) {
        return false;
      }
    }
    if (muninnIce != null &&
        muninnIce.values.any((ice) => ice.validationError != null)) {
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
        muninnServers: muninnServers,
        muninnIce: muninnIce?.map(
          (server, ice) => MapEntry(server, ice.toJson()),
        ),
      );
    } catch (_) {
      await RnsMulticast.setEnabled(false);
      _setMuninnConnectionState(MuninnConnectionState.disconnected);
      rethrow;
    }
    // Omitted servers ask the core to load SQLite settings. On first launch,
    // pass the complete bundled list before selection and registration.
    if (_handle == bridge.messengerMuninnAddressRequired &&
        muninnAddr.isEmpty &&
        muninnServers == null) {
      try {
        final data = await rootBundle.loadString('assets/config.json');
        final initialConfig = AppConfig.fromJson(
          jsonDecode(data) as Map<String, dynamic>,
        );
        final candidates = initialConfig.allMuninnServers;
        if (candidates.isEmpty ||
            candidates.length > AppConfig.maxMuninnServers ||
            !candidates.every(AppConfig.isValidMuninnAddr)) {
          _setMuninnConnectionState(MuninnConnectionState.disconnected);
          return false;
        }
        initialConfig.setMuninnServers(candidates);
        muninnAddr = initialConfig.muninnAddr;
        muninnServers = initialConfig.muninnServers;
        muninnIce = initialConfig.muninnIce;
        if (muninnIce.values.any((ice) => ice.validationError != null)) {
          _setMuninnConnectionState(MuninnConnectionState.disconnected);
          return false;
        }
      } catch (_) {
        _setMuninnConnectionState(MuninnConnectionState.disconnected);
        return false;
      }
      _handle = await bridge.messengerCreateAsync(
        username,
        muninnAddr,
        dbPath,
        chunkTtl,
        muninnServers: muninnServers,
        muninnIce: muninnIce.map(
          (server, ice) => MapEntry(server, ice.toJson()),
        ),
      );
    }
    if (_handle <= 0) {
      await RnsMulticast.setEnabled(false);
      _setMuninnConnectionState(MuninnConnectionState.disconnected);
      return false;
    }
    _loadMe();
    _loadConfig();
    try {
      await _cache.open(_cacheScope);
    } catch (_) {
      await stopCore();
      _setMuninnConnectionState(MuninnConnectionState.disconnected);
      return false;
    }
    await chatFolders.open(_cacheScope);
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
    if (handle > 0) await bridge.messengerDestroyAsync(handle);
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
    if (_pendingConnectionChanges > 0 || !_config.isRns || _dbPath == null) {
      return Future.value(false);
    }
    return runConnectionChange(() async {
      final saved = config;
      final auto = _useAutoInterface;
      await stopCore();
      return init(
        username: saved.username,
        muninnAddr: saved.muninnAddr,
        muninnServers: saved.muninnServers,
        muninnIce: saved.muninnIce,
        chunkTtl: saved.chunkTtl,
        dbPath: _dbPath,
        rnsConfig: saved.rnsConfig,
        useAutoInterface: auto,
      );
    });
  }

  /// Keep the full native config, including peer ID, when trying another transport.
  String snapshotConnection() => bridge.messengerGetConfig(_handle);

  Future<bool> restoreConnection(String snapshot) async {
    final previous = AppConfig.fromJson(
      jsonDecode(snapshot) as Map<String, dynamic>,
    );
    final path = _dbPath;
    await stopCore();
    if (!await init(
      username: previous.username,
      muninnAddr: previous.muninnAddr,
      muninnServers: previous.muninnServers,
      muninnIce: previous.muninnIce,
      chunkTtl: previous.chunkTtl,
      dbPath: path,
      rnsConfig: previous.rnsConfig,
      useAutoInterface: false,
    )) {
      return false;
    }
    if (!bridge.messengerSaveConfig(_handle, snapshot).contains('"ok"')) {
      return false;
    }
    await stopCore();
    return init(dbPath: path, useAutoInterface: false);
  }

  Future<bool> saveRnsConfig(AppConfig updated) =>
      runConnectionChange(() => _saveRnsConfig(updated));

  Future<bool> _saveRnsConfig(AppConfig updated) async {
    if (!isReady ||
        !updated.isRns ||
        updated.rnsConfig.isEmpty ||
        updated.username.trim().isEmpty ||
        !updated.allMuninnServers.every(AppConfig.isValidMuninnAddr)) {
      return false;
    }
    final result = bridge.messengerSaveConfig(
      _handle,
      jsonEncode(updated.toJson()),
    );
    if (!result.contains('"ok"')) return false;
    _config = updated;
    await stopCore();
    return init(
      username: updated.username,
      muninnAddr: updated.muninnAddr,
      dbPath: _dbPath,
      chunkTtl: updated.chunkTtl,
      muninnServers: updated.muninnServers,
      rnsConfig: updated.rnsConfig,
    );
  }

  Future<String> _defaultDbPath() async {
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      final dir = await getApplicationDocumentsDirectory();
      return '${dir.path}/huginn.db';
    }
    return 'huginn.db';
  }

  void dispose() {
    unawaited(RnsMulticast.setEnabled(false));
    activeChat.dispose();
    stickers.dispose();
    chatFolders.dispose();
    messageInputSettings.dispose();
    appearanceSettings.dispose();
    _cache.dispose();
    _stopEventListening?.call();
    _stopEventListening = null;
    if (_handle > 0) {
      bridge.messengerDestroy(_handle);
      _handle = 0;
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
    if (_muninnConnectionState == state) return;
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
        _cache.save();
        _peersCtrl.add(list);
        _eventCtrl.add(PeersEvent(list));
      } else if ((type == 'message' || type == 'message_edited') &&
          raw != null) {
        final msg = ChatMessage.fromJson(raw as Map<String, dynamic>);
        if (!msg.isHidden && !_deletedMessageIds.contains(msg.msgId)) {
          _rememberFilePaths([msg]);
          if (msg.chatId.isNotEmpty) {
            if (type != 'message_edited') _hiddenChatIds.remove(msg.chatId);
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
          _cache.save();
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

  void _loadMe() {
    if (_handle <= 0) return;
    final json = bridge.messengerGetMe(_handle);
    if (json.isNotEmpty) {
      try {
        final data = jsonDecode(json) as Map<String, dynamic>;
        _currentUserId = data['id'] as String?;
        _currentPeerKey = data['peer_key'] as String?;
        _currentUsername = data['username'] as String?;
      } catch (_) {}
    }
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
        _cache.save();
        _peersCtrl.add(_lastPeers);
      } catch (_) {}
    }
  }

  void refreshPeers() => loadPeers();

  List<Peer> searchPeers(String query) {
    final value = query.trim();
    final local = getPeers();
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

  Future<List<ChatMessage>> getMessages(String peerId) async {
    if (_handle <= 0) return [];
    final json = bridge.messengerGetMessages(_handle, peerId);
    if (json.isEmpty) return [];
    try {
      final messages = (jsonDecode(json) as List)
          .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
          .where((message) => !message.isHidden)
          .toList();
      _rememberFilePaths(messages);
      return messages;
    } catch (_) {
      return [];
    }
  }

  Future<List<ChatMessage>> getMessagesPaginated(
    String peerId, {
    int limit = 64,
    int offset = 0,
  }) async {
    if (_handle <= 0) return [];
    final json = bridge.messengerGetMessagesPaginated(
      _handle,
      peerId,
      limit,
      offset,
    );
    if (json.isEmpty) return [];
    try {
      final list = (jsonDecode(json) as List)
          .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
          .where((message) => !message.isHidden)
          .toList();
      _rememberFilePaths(list);
      if (offset == 0) {
        if (list.isEmpty) {
          forgetMessagePreview(peerId);
        } else {
          rememberMessagePreview(peerId, list.first);
        }
      }
      return list.reversed.toList();
    } catch (_) {
      return [];
    }
  }

  bool sendMessage(
    String to,
    String text, {
    int ttl = 0,
    String? replyToMessageId,
  }) {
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
    return _acceptSendResult(r);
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
    return _acceptSendResult(r);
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
    } finally {
      // Also reconcile partial failures, without losing original sent files.
      _filePaths.removeWhere((_, path) => !File(path).existsSync());
      _cache.save();
      await _cache.flush();
    }
  }

  bool saveConfig(AppConfig newConfig) {
    if (_handle <= 0) return false;
    final candidates = newConfig.allMuninnServers;
    if (candidates.isEmpty ||
        candidates.length > AppConfig.maxMuninnServers ||
        !candidates.every(AppConfig.isValidMuninnAddr)) {
      return false;
    }
    newConfig.setMuninnServers(candidates);
    if (newConfig.muninnIce.values.any((ice) => ice.validationError != null)) {
      return false;
    }
    newConfig.muninnIce = newConfig.muninnIce.map(
      (server, ice) => MapEntry(server, ice.normalized()),
    );
    final previousConfig = config;
    final previous = previousConfig.allMuninnServers.toSet();
    final needsReconnect =
        newConfig.rnsConfig != previousConfig.rnsConfig ||
        newConfig.username != _currentUsername ||
        previous.length != candidates.length ||
        !previous.containsAll(candidates) ||
        candidates.any(
          (server) => !newConfig
              .iceFor(server)
              .sameSettingsAs(previousConfig.iceFor(server)),
        );
    final r = bridge.messengerSaveConfig(
      _handle,
      jsonEncode(newConfig.toJson()),
    );
    if (r.contains('"ok"')) {
      _config = newConfig;
      if (needsReconnect) return _recreate(newConfig.username);
      _loadConfig();
      return true;
    }
    return false;
  }

  Future<bool> setUsername(String username) async {
    if (_handle <= 0 || _dbPath == null) return false;
    _loadConfig();
    final newConfig = AppConfig(
      username: username,
      muninnAddr: _config.muninnAddr,
      chunkTtl: _config.chunkTtl,
      dbPath: _config.dbPath,
      rnsConfig: _config.rnsConfig,
      muninnServers: _config.muninnServers,
      muninnIce: _config.muninnIce,
    );
    return newConfig.isRns ? saveRnsConfig(newConfig) : saveConfig(newConfig);
  }

  bool _recreate(String username, {bool resetCache = false}) {
    if (_handle <= 0 || _dbPath == null || username.isEmpty) return false;
    _stopEventListening?.call();
    _stopEventListening = null;
    _setMuninnConnectionState(MuninnConnectionState.connecting);
    bridge.messengerDestroy(_handle);
    _handle = bridge.messengerCreate(
      username,
      _config.muninnAddr,
      _dbPath!,
      _config.chunkTtl,
      rnsConfig: _config.rnsConfig,
      muninnServers: _config.muninnServers,
      muninnIce: _config.muninnIce.map(
        (server, ice) => MapEntry(server, ice.toJson()),
      ),
    );
    if (_handle <= 0) {
      _setMuninnConnectionState(MuninnConnectionState.disconnected);
      return false;
    }
    _currentUserId = null;
    _currentPeerKey = null;
    _loadMe();
    _loadConfig();
    if (resetCache || _cache.scope != _cacheScope) {
      _cache.reset(_cacheScope);
      unawaited(chatFolders.open(_cacheScope));
    }
    getHiddenChatIds();
    getGroups();
    loadPeers();
    _startPolling();
    return true;
  }

  String get _cacheScope => FrontendCache.scopeFor(
    _dbPath!,
    _currentUserId ?? '',
    _currentUsername ?? '',
  );

  bool hasUnreadMessages(String chatId) => _cache.unreadChats.contains(chatId);

  /// Track live arrivals only; loading history or previews must not mark a chat.
  void markMessageUnread(ChatMessage message) {
    if (message.isHidden) return;
    final username = currentUsername;
    if (message.chatId.isEmpty ||
        message.chatId == savedMessagesChatId ||
        message.from.isEmpty ||
        message.from == currentUserId ||
        message.from == username ||
        (username != null && message.from.startsWith('$username:')) ||
        _hiddenChatIds.contains(message.chatId) ||
        _deletedMessageIds.contains(message.msgId)) {
      return;
    }
    if (_cache.unreadChats.add(message.chatId)) {
      _cache.save();
      _eventCtrl.add(ChatReadStateChangedEvent(message.chatId));
    }
  }

  void markChatRead(String chatId) {
    if (_cache.unreadChats.remove(chatId)) {
      _cache.save();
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
    if (previous != null && message.timestamp.isBefore(previous.timestamp)) {
      return;
    }
    _cache.previews[chatId] = message;
    _cache.save();
  }

  void forgetMessagePreview(String chatId) {
    _cache.previews.remove(chatId);
    _cache.save();
  }

  void _rememberFilePaths(Iterable<ChatMessage> messages) {
    var changed = false;
    for (final message in messages) {
      for (final file in message.files) {
        if (file.fileId.isNotEmpty && file.filePath.isNotEmpty) {
          _filePaths[file.fileId] = file.filePath;
          changed = true;
        }
      }
    }
    if (changed) _cache.save();
  }

  bool markMessageForNotification(String key) {
    final notified = _cache.notifiedMessages;
    if (notified.contains(key)) return false;
    notified.add(key);
    if (notified.length > 256) notified.removeAt(0);
    _cache.save();
    return true;
  }
}
