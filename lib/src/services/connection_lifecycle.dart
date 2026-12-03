import 'dart:async';

import 'package:flutter/widgets.dart';

/// A lost socket may still look connected when the platform resumes Dart.
class ConnectionLifecycle with WidgetsBindingObserver {
  ConnectionLifecycle({required this.onResume, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final Future<void> Function(Duration away) onResume;
  final DateTime Function() _now;
  DateTime? _backgroundAt;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _backgroundAt ??= _now();
    } else if (state == AppLifecycleState.resumed) {
      final backgroundAt = _backgroundAt;
      _backgroundAt = null;
      if (backgroundAt != null) {
        unawaited(onResume(_now().difference(backgroundAt)));
      }
    }
  }
}
