import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/connection_lifecycle.dart';
import 'package:huginn_messenger/src/services/messenger_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('resume reports the full background interval only once', () {
    var now = DateTime(2026);
    final resumes = <Duration>[];
    final observer = ConnectionLifecycle(
      now: () => now,
      onResume: (away) async => resumes.add(away),
    );
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
    observer.didChangeAppLifecycleState(AppLifecycleState.inactive);
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(resumes, isEmpty);

    observer.didChangeAppLifecycleState(AppLifecycleState.hidden);
    now = now.add(const Duration(seconds: 10));
    observer.didChangeAppLifecycleState(AppLifecycleState.paused);
    now = now.add(const Duration(minutes: 5));
    observer.didChangeAppLifecycleState(AppLifecycleState.inactive);
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(resumes, [const Duration(minutes: 5, seconds: 10)]);
  });

  test(
    'manual connection waits for recovery and survives its failure',
    () async {
      final service = MessengerService();
      addTearDown(service.dispose);
      final release = Completer<void>();
      final order = <String>[];
      final recovery = service.runConnectionChange(() async {
        order.add('recovery');
        await release.future;
        throw StateError('offline');
      });
      final failed = expectLater(recovery, throwsStateError);
      final manual = service.runConnectionChange(() async {
        order.add('manual');
        return true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(order, ['recovery']);
      release.complete();
      await failed;
      expect(await manual, isTrue);
      expect(order, ['recovery', 'manual']);
    },
  );
}
