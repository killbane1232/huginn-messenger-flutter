import 'package:flutter/foundation.dart';

/// The chat on the current route while the application is in the foreground.
class ActiveChat extends ChangeNotifier {
  Object? _owner;
  String? _chatId;

  String? get chatId => _chatId;

  void show(Object owner, String chatId) {
    _owner = owner;
    if (_chatId == chatId) return;
    _chatId = chatId;
    notifyListeners();
  }

  void hide(Object owner) {
    // An outgoing route must not clear the chat that replaced it.
    if (!identical(_owner, owner)) return;
    _owner = null;
    _chatId = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _owner = null;
    _chatId = null;
    super.dispose();
  }
}
