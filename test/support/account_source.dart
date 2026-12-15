import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/account_login.dart';
import 'package:huginn_messenger/src/services/messenger_service.dart';

/// One native Reticulum runtime per process. The source owns a separate
/// identity, database and socket and speaks only to the loopback fixture.
Future<void> checkAccountTransfer(
  MessengerService service,
  Directory root,
  String config,
  String destination,
) async {
  final dir = await Directory('${root.path}/account-source').create();
  await File(config).copy('${dir.path}/config');
  final source = await Process.start('python3', [
    File('test/support/account_source.py').absolute.path,
    destination,
  ], workingDirectory: dir.path);
  final errors = source.stderr.drain<void>();
  const prefix = 'TRANSFER:';
  final key = Completer<String>();
  final output = source.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        (line) {
          if (line.startsWith(prefix) && !key.isCompleted) {
            key.complete(line.substring(prefix.length));
          }
        },
        onDone: () {
          if (!key.isCompleted) {
            key.completeError(StateError('Source exited before issuing a key'));
          }
        },
      );
  try {
    final signature = await key.future.timeout(const Duration(seconds: 40));
    final oldKey = service.currentPeerKey;
    final endpoint = service.currentUserId;
    var ticks = 0;
    final timer = Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => ticks++,
    );
    try {
      expect(
        await service.applyReloginSignature(signature),
        AccountTransferResult.restored,
      );
    } finally {
      timer.cancel();
    }
    expect(
      ticks,
      greaterThan(1),
      reason: 'UI isolate must keep processing timers',
    );
    expect(service.currentUsername, 'fixture-source');
    expect(service.currentPeerKey != oldKey, isTrue);
    expect(service.currentUserId == endpoint, isTrue);
    expect(service.needsLoginSetup, isFalse);
    expect(
      service.getGroups().map((g) => g.name),
      contains('Source account group'),
    );
    expect(
      service.getGroups().map((g) => g.name),
      isNot(contains('After engine recreation')),
    );
    expect(await service.recoverRnsConnection(), isTrue);
    expect(service.currentUsername, 'fixture-source');
    expect(
      service.getGroups().map((g) => g.name),
      contains('Source account group'),
    );
  } finally {
    await source.stdin.close();
    await source.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        source.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    await output.cancel();
    await errors;
  }
}
