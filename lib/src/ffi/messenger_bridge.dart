import 'dart:isolate';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import '../models/config.dart';
import '../models/history_page.dart';
import '../models/chat_message.dart';

DynamicLibrary _load() {
  if (Platform.isIOS) {
    // The Go c-archive is statically linked into the iOS runner.
    return DynamicLibrary.process();
  }
  if (Platform.isMacOS) {
    // Also allow native Flutter tests to load the freshly built framework.
    final override = Platform.environment['HUGINN_LIBRARY_PATH'];
    if (override != null && override.isNotEmpty) {
      return DynamicLibrary.open(override);
    }
    final contents = File(Platform.resolvedExecutable).parent.parent.path;
    return DynamicLibrary.open(
      '$contents/Frameworks/huginn_messenger.framework/huginn_messenger',
    );
  }
  if (Platform.isAndroid || Platform.isLinux) {
    return DynamicLibrary.open('libhuginn_messenger.so');
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open('huginn_messenger.dll');
  }
  throw UnsupportedError('Unsupported platform: ${Platform.operatingSystem}');
}

final DynamicLibrary _lib = _load();

// The exported handle is C.long in every bridge entry point, including
// send, retry and callback registration. Long is 32 bits on armv7 and x86.
typedef _CreateNative = Long Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _CreateDart = int Function(Pointer<Utf8>, Pointer<Utf8>);

typedef _TwoStrNative = Pointer<Utf8> Function(Long, Pointer<Utf8>);
typedef _TwoStrDart = Pointer<Utf8> Function(int, Pointer<Utf8>);

typedef _ThreeStrNative =
    Pointer<Utf8> Function(Long, Pointer<Utf8>, Pointer<Utf8>);
typedef _ThreeStrDart =
    Pointer<Utf8> Function(int, Pointer<Utf8>, Pointer<Utf8>);

typedef _DestroyNative = Void Function(Long);
typedef _DestroyDart = void Function(int);

typedef _StrFnNative = Pointer<Utf8> Function(Long);
typedef _StrFnDart = Pointer<Utf8> Function(int);

typedef _StrStrNative = Pointer<Utf8> Function(Long, Pointer<Utf8>);
typedef _StrStrDart = Pointer<Utf8> Function(int, Pointer<Utf8>);

typedef _ThreeIntStrNative =
    Pointer<Utf8> Function(Long, Pointer<Utf8>, Int32, Int32);
typedef _ThreeIntStrDart = Pointer<Utf8> Function(int, Pointer<Utf8>, int, int);

typedef _SendNative =
    Pointer<Utf8> Function(Long, Pointer<Utf8>, Pointer<Utf8>, Int32);
typedef _SendDart =
    Pointer<Utf8> Function(int, Pointer<Utf8>, Pointer<Utf8>, int);

typedef _SendFileNative =
    Pointer<Utf8> Function(
      Long,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Int32,
    );
typedef _SendFileDart =
    Pointer<Utf8> Function(
      int,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      int,
    );

typedef _ConfigSaveNative = Pointer<Utf8> Function(Long, Pointer<Utf8>);
typedef _ConfigSaveDart = Pointer<Utf8> Function(int, Pointer<Utf8>);

typedef _EventNative = Pointer<Utf8> Function(Long, Int32);
typedef _EventDart = Pointer<Utf8> Function(int, int);

typedef _OnlineNative = Int32 Function(Long, Pointer<Utf8>);
typedef _OnlineDart = int Function(int, Pointer<Utf8>);

typedef _FreeStrNative = Void Function(Pointer<Utf8>);
typedef _FreeStrDart = void Function(Pointer<Utf8>);

final _create = _lib.lookupFunction<_CreateNative, _CreateDart>(
  'messenger_create_with_config',
);
final _destroy = _lib.lookupFunction<_DestroyNative, _DestroyDart>(
  'messenger_destroy',
);
final _getMe = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_get_me',
);
final _getPeers = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_get_peers',
);
final _getHiddenChats = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_get_hidden_chats',
);
final _deleteChat = _lib.lookupFunction<_StrStrNative, _StrStrDart>(
  'messenger_delete_chat',
);
final _getMessages = _lib.lookupFunction<_StrStrNative, _StrStrDart>(
  'messenger_get_messages',
);
final _getMessagesPaginated = _lib
    .lookupFunction<_ThreeIntStrNative, _ThreeIntStrDart>(
      'messenger_get_messages_paginated',
    );
final _editMessage = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_edit_message',
);
final _sendMessageJson = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_send_message_json',
);
final _sendCallback = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_send_callback_json',
);
final _sendMessage = _lib.lookupFunction<_SendNative, _SendDart>(
  'messenger_send_message',
);
final _sendFile = _lib.lookupFunction<_SendFileNative, _SendFileDart>(
  'messenger_send_file',
);
final _retryMessage = _lib.lookupFunction<_StrStrNative, _StrStrDart>(
  'messenger_retry_message',
);
final _deleteFailedMessage = _lib.lookupFunction<_StrStrNative, _StrStrDart>(
  'messenger_delete_failed_message',
);
final _getConfig = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_get_config',
);
final _saveConfig = _lib.lookupFunction<_ConfigSaveNative, _ConfigSaveDart>(
  'messenger_save_config',
);
final _getEvent = _lib.lookupFunction<_EventNative, _EventDart>(
  'messenger_get_event',
);
final _isOnline = _lib.lookupFunction<_OnlineNative, _OnlineDart>(
  'messenger_is_peer_online',
);
final _freeStr = _lib.lookupFunction<_FreeStrNative, _FreeStrDart>(
  'messenger_free_string',
);
final _createGroup = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_create_group',
);
final _getGroups = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_get_groups',
);
final _inviteToGroup = _lib.lookupFunction<_ThreeStrNative, _ThreeStrDart>(
  'messenger_invite_to_group',
);
final _genRelogin = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_generate_relogin_signature',
);
final _applyRelogin = _lib.lookupFunction<_ConfigSaveNative, _ConfigSaveDart>(
  'messenger_apply_relogin_signature',
);
final _setDownloadsDir = _lib
    .lookupFunction<_ConfigSaveNative, _ConfigSaveDart>(
      'messenger_set_downloads_dir',
    );
final _getFileDownloads = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_get_file_downloads',
);
final _cancelFileDownload = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_cancel_file_download',
);

String _readAndFree(Pointer<Utf8> ptr) {
  final s = ptr.toDartString();
  _freeStr(ptr);
  return s;
}

int messengerCreate(
  String username,
  String muninnAddr,
  String dbPath,
  String chunkTtl, {
  required String rnsConfig,
}) {
  if (!AppConfig.isValidMuninnAddr(muninnAddr) || rnsConfig.trim().isEmpty) {
    throw ArgumentError(
      'An RNS destination and configuration path are required.',
    );
  }
  final config = jsonEncode({
    // The Android process can outlive its Flutter engine. Reclaim only this
    // database's previous native core when the Dart handle was lost.
    'replace_existing': true,
    'auto_accept_group_invites': false,
    'username': username,
    'muninn': AppConfig.normalizeMuninnAddr(muninnAddr),
    // The setup screen selects one directory, including after a server change.
    'muninn_servers': <String>[],
    'chunk_ttl': chunkTtl,
    'rns_config': rnsConfig,
  }).toNativeUtf8();
  final db = dbPath.toNativeUtf8();
  try {
    return _create(config, db);
  } finally {
    calloc.free(config);
    calloc.free(db);
  }
}

void messengerDestroy(int handle) => _destroy(handle);

String messengerGetMe(int handle) => _readAndFree(_getMe(handle));

String messengerGetPeers(int handle) => _readAndFree(_getPeers(handle));

String messengerGetHiddenChats(int handle) =>
    _readAndFree(_getHiddenChats(handle));

String messengerDeleteChat(int handle, String chatId) {
  final id = chatId.toNativeUtf8();
  try {
    return _readAndFree(_deleteChat(handle, id));
  } finally {
    calloc.free(id);
  }
}

final _getHistoryPage = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_get_history_page',
);

String _queryJson(_TwoStrDart query, int handle, Map<String, Object> input) {
  final request = jsonEncode(input).toNativeUtf8();
  try {
    return _readAndFree(query(handle, request));
  } finally {
    calloc.free(request);
  }
}

Future<HistoryPage> messengerGetHistoryPage(
  int handle,
  String chatId, {
  required int limit,
  String? before,
}) => Isolate.run(() {
  final response = _queryJson(_getHistoryPage, handle, {
    'chat_id': chatId,
    'limit': limit,
    'before': ?before,
  });
  return HistoryPage.decode(response, before: before);
});

final _getChatPreviews = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_get_chat_previews',
);

Future<Map<String, ChatMessage>> messengerGetChatPreviews(
  int handle,
  Set<String> chatIds,
) => Isolate.run(() {
  final response = _queryJson(_getChatPreviews, handle, {
    'chat_ids': chatIds.toList(),
  });
  return HistoryPage.decodePreviews(response, chatIds);
});

String messengerGetMessages(int handle, String peerId) {
  final p = peerId.toNativeUtf8();
  final r = _readAndFree(_getMessages(handle, p));
  calloc.free(p);
  return r;
}

String messengerGetMessagesPaginated(
  int handle,
  String peerId,
  int limit,
  int offset,
) {
  final p = peerId.toNativeUtf8();
  final r = _readAndFree(_getMessagesPaginated(handle, p, limit, offset));
  calloc.free(p);
  return r;
}

String messengerSendMessage(int handle, String to, String text, int ttl) {
  final t = to.toNativeUtf8();
  final x = text.toNativeUtf8();
  final r = _readAndFree(_sendMessage(handle, t, x, ttl));
  calloc.free(t);
  calloc.free(x);
  return r;
}

String messengerSendMessageJson(int handle, String request) {
  final value = request.toNativeUtf8();
  try {
    return _readAndFree(_sendMessageJson(handle, value));
  } finally {
    calloc.free(value);
  }
}

Future<String> messengerSendAttachmentAsync(int handle, String request) =>
    Isolate.run(() => messengerSendMessageJson(handle, request));

Future<String> messengerRetryMessageAsync(int handle, String messageId) =>
    Isolate.run(() => messengerRetryMessage(handle, messageId));

String messengerSendFile(
  int handle,
  String to,
  String text,
  String filePath,
  int ttl,
) {
  final t = to.toNativeUtf8();
  final x = text.toNativeUtf8();
  final f = filePath.toNativeUtf8();
  final r = _readAndFree(_sendFile(handle, t, x, f, ttl));
  calloc.free(t);
  calloc.free(x);
  calloc.free(f);
  return r;
}

String messengerGetConfig(int handle) => _readAndFree(_getConfig(handle));

String messengerRetryMessage(int handle, String msgId) {
  final id = msgId.toNativeUtf8();
  try {
    return _readAndFree(_retryMessage(handle, id));
  } finally {
    calloc.free(id);
  }
}

String messengerDeleteFailedMessage(int handle, String msgId) {
  final id = msgId.toNativeUtf8();
  try {
    return _readAndFree(_deleteFailedMessage(handle, id));
  } finally {
    calloc.free(id);
  }
}

String messengerSaveConfig(int handle, String json) {
  final j = json.toNativeUtf8();
  final r = _readAndFree(_saveConfig(handle, j));
  calloc.free(j);
  return r;
}

String messengerGetEvent(int handle, int timeoutMs) =>
    _readAndFree(_getEvent(handle, timeoutMs));

bool messengerIsPeerOnline(int handle, String peerId) {
  final p = peerId.toNativeUtf8();
  final r = _isOnline(handle, p) != 0;
  calloc.free(p);
  return r;
}

String messengerCreateGroup(int handle, String name) {
  final n = name.toNativeUtf8();
  final r = _readAndFree(_createGroup(handle, n));
  calloc.free(n);
  return r;
}

final _getGroupInvitations = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_get_group_invitations',
);
final _respondGroupInvitation = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Long, Pointer<Utf8>, Int),
      Pointer<Utf8> Function(int, Pointer<Utf8>, int)
    >('messenger_respond_group_invitation');

String messengerGetGroupInvitations(int handle) =>
    _readAndFree(_getGroupInvitations(handle));

String messengerRespondGroupInvitation(
  int handle,
  String messageId,
  bool accept,
) {
  final id = messageId.toNativeUtf8();
  try {
    return _readAndFree(_respondGroupInvitation(handle, id, accept ? 1 : 0));
  } finally {
    malloc.free(id);
  }
}

String messengerGetGroups(int handle) => _readAndFree(_getGroups(handle));

String messengerInviteToGroup(int handle, String groupUid, String userId) {
  final g = groupUid.toNativeUtf8();
  final u = userId.toNativeUtf8();
  final r = _readAndFree(_inviteToGroup(handle, g, u));
  calloc.free(g);
  calloc.free(u);
  return r;
}

String messengerGenerateReloginSignature(int handle) =>
    _readAndFree(_genRelogin(handle));

String messengerApplyReloginSignature(int handle, String signature) {
  final s = signature.toNativeUtf8();
  try {
    return _readAndFree(_applyRelogin(handle, s));
  } finally {
    calloc.free(s);
  }
}

/// The remote peer may take minutes to return a signed account snapshot.
/// Only a success flag crosses back to the UI, never the native error text.
Future<bool> messengerApplyReloginSignatureAsync(
  int handle,
  String signature,
) => Isolate.run(() {
  final result = jsonDecode(messengerApplyReloginSignature(handle, signature));
  return result is Map && result['status'] == 'ok';
});

String messengerSetDownloadsDir(int handle, String dir) {
  final d = dir.toNativeUtf8();
  final r = _readAndFree(_setDownloadsDir(handle, d));
  calloc.free(d);
  return r;
}

String messengerGetFileDownloads(int handle) =>
    _readAndFree(_getFileDownloads(handle));

final _retryFileDownload = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_retry_file_download',
);

Future<String> messengerRetryFileDownload(int handle, String fileId) =>
    Isolate.run(() {
      final id = fileId.toNativeUtf8();
      try {
        return _readAndFree(_retryFileDownload(handle, id));
      } finally {
        calloc.free(id);
      }
    });

String messengerCancelFileDownload(int handle, String fileId) {
  final id = fileId.toNativeUtf8();
  try {
    return _readAndFree(_cancelFileDownload(handle, id));
  } finally {
    calloc.free(id);
  }
}

// Native startup can wait for an RNS route. Keep the platform UI thread free.
Future<int> messengerCreateAsync(
  String username,
  String muninnAddr,
  String dbPath,
  String chunkTtl, {
  required String rnsConfig,
}) => Isolate.run(
  () => messengerCreate(
    username,
    muninnAddr,
    dbPath,
    chunkTtl,
    rnsConfig: rnsConfig,
  ),
);

Future<void> messengerDestroyAsync(int handle) =>
    Isolate.run(() => messengerDestroy(handle));

final _getPersonalFileStorage = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_get_personal_file_storage',
);
final _clearPersonalFileChunks = _lib
    .lookupFunction<_TwoStrNative, _TwoStrDart>(
      'messenger_clear_personal_file_chunks',
    );
final _deletePersonalDownloads = _lib
    .lookupFunction<_TwoStrNative, _TwoStrDart>(
      'messenger_delete_personal_downloads',
    );

Future<String> messengerGetPersonalFileStorage(int handle) =>
    Isolate.run(() => _readAndFree(_getPersonalFileStorage(handle)));

Future<String> messengerClearPersonalFileChunks(int handle, String selection) =>
    Isolate.run(() {
      final ids = selection.toNativeUtf8();
      try {
        return _readAndFree(_clearPersonalFileChunks(handle, ids));
      } finally {
        calloc.free(ids);
      }
    });

Future<String> messengerDeletePersonalDownloads(int handle, String selection) =>
    Isolate.run(() {
      final ids = selection.toNativeUtf8();
      try {
        return _readAndFree(_deletePersonalDownloads(handle, ids));
      } finally {
        calloc.free(ids);
      }
    });

// Registration/unregistration is serialized with native callback invocation.
// Listener calls only carry a wake hint, so no native allocation crosses threads.
typedef _EventWakeNative = Void Function();
typedef _SetEventCallbackNative = Void Function(Long, Pointer<Void>);
typedef _SetEventCallbackDart = void Function(int, Pointer<Void>);
final _setEventCallback = _lib
    .lookupFunction<_SetEventCallbackNative, _SetEventCallbackDart>(
      'messenger_set_event_callback',
    );
final _wakeConnections = _lib.lookupFunction<_DestroyNative, _DestroyDart>(
  'messenger_wake_connections',
);
final _pendingNotifications = _lib.lookupFunction<_StrFnNative, _StrFnDart>(
  'messenger_pending_notifications',
);
final _ackNotification = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_ack_notification',
);

void Function() messengerListenEvents(int handle, void Function() onWake) {
  var active = true;
  final listener = NativeCallable<_EventWakeNative>.listener(() {
    if (active) onWake();
  });
  _setEventCallback(handle, listener.nativeFunction.cast<Void>());
  return () {
    if (!active) return;
    active = false;
    _setEventCallback(handle, nullptr);
    listener.close();
  };
}

void messengerWakeConnections(int handle) => _wakeConnections(handle);
String messengerPendingNotifications(int handle) =>
    _readAndFree(_pendingNotifications(handle));
final _ackNotifications = _lib.lookupFunction<_TwoStrNative, _TwoStrDart>(
  'messenger_ack_notifications',
);

Future<void> messengerAckNotifications(int handle, List<String> ids) =>
    Isolate.run(() {
      final response = _queryJson(_ackNotifications, handle, {
        'message_ids': ids,
      });
      if (jsonDecode(response)['status'] != 'ok') {
        throw StateError('Could not acknowledge notifications');
      }
    });

String messengerAckNotification(int handle, String id) {
  final value = id.toNativeUtf8();
  try {
    return _readAndFree(_ackNotification(handle, value));
  } finally {
    calloc.free(value);
  }
}

String messengerSendCallback(int handle, String request) {
  final value = request.toNativeUtf8();
  try {
    return _readAndFree(_sendCallback(handle, value));
  } finally {
    calloc.free(value);
  }
}

String messengerEditMessage(int handle, String request) {
  final value = request.toNativeUtf8();
  try {
    return _readAndFree(_editMessage(handle, value));
  } finally {
    calloc.free(value);
  }
}

final _setPeerName = _lib.lookupFunction<_ThreeStrNative, _ThreeStrDart>(
  'messenger_set_peer_name',
);

String messengerSetPeerName(int handle, String peerKey, String name) {
  final keyPtr = peerKey.toNativeUtf8();
  final namePtr = name.toNativeUtf8();
  try {
    return _readAndFree(_setPeerName(handle, keyPtr, namePtr));
  } finally {
    calloc.free(keyPtr);
    calloc.free(namePtr);
  }
}
