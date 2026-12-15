import 'peer.dart';
import 'chat_message.dart';

sealed class AppEvent {
  final String type;
  AppEvent(this.type);
}

class PeersEvent extends AppEvent {
  final List<Peer> peers;
  PeersEvent(this.peers) : super('peers');
}

enum MuninnConnectionState { disconnected, connecting, connected }

class MuninnConnectionEvent extends AppEvent {
  final MuninnConnectionState state;
  MuninnConnectionEvent(this.state) : super('muninn_connection');
}

class MessageEvent extends AppEvent {
  final ChatMessage message;
  final bool edited;
  MessageEvent(this.message, {this.edited = false})
    : super(edited ? 'message_edited' : 'message');
}

class ChatReadStateChangedEvent extends AppEvent {
  final String chatId;
  ChatReadStateChangedEvent(this.chatId) : super('chat_read_state_changed');
}

class MessageDeletedEvent extends AppEvent {
  final String chatId;
  final String msgId;
  MessageDeletedEvent(this.chatId, this.msgId) : super('message_deleted');
}

class FileReadyEvent extends AppEvent {
  final String fileId;
  final String filePath;
  final String filename;
  final String senderId;
  FileReadyEvent({
    required this.fileId,
    required this.filePath,
    required this.filename,
    required this.senderId,
  }) : super('file_ready');
}

/// A removed copy must disappear from an already-open chat as well as history.
class FilesRemovedEvent extends AppEvent {
  final Map<String, String> paths;
  FilesRemovedEvent(this.paths) : super('files_removed');
}
