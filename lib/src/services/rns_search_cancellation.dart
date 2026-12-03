import 'dart:async';

class RnsSearchCancelled implements Exception {
  const RnsSearchCancelled();
  @override
  String toString() => 'Connection search cancelled.';
}

/// Network waits can stop immediately; native core creation must finish before
/// shutdown because Go owns process-wide RNS state.
class RnsSearchCancellation {
  final _cancelled = Completer<void>();
  bool get isCancelled => _cancelled.isCompleted;

  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }

  void check() {
    if (isCancelled) throw const RnsSearchCancelled();
  }

  Future<T> wait<T>(Future<T> operation) => Future.any([
    operation,
    _cancelled.future.then<T>((_) => throw const RnsSearchCancelled()),
  ]);
}
