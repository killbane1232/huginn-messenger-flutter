import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/services/account_login.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';

import 'support/offline_rns.dart';

class _StoppedAfterSave extends MessengerService {
  @override
  AppConfig config = AppConfig(
    username: 'alice',
    muninnAddr: 'rns://0123456789abcdef0123456789abcdef',
    rnsConfig: '/test/rns',
    dbPath: '/test/db',
  );
  bool ready = true;
  @override
  bool get isReady => ready;
  final attempts = <(String?, String, String?)>[];

  @override
  Future<bool> setUsername(String username) async {
    if (!ready) return super.setUsername(username);
    config.username = username;
    ready = false;
    throw StateError('failed restart');
  }

  @override
  Future<bool> saveRnsConfig(AppConfig updated) async {
    if (!ready) return super.saveRnsConfig(updated);
    config = updated;
    ready = false;
    return false;
  }

  @override
  Future<bool> init({
    String? username,
    required String muninnAddr,
    String? dbPath,
    String chunkTtl = '1w',
    required String rnsConfig,
    bool? useAutoInterface,
  }) async {
    attempts.add((username, chunkTtl, dbPath));
    ready = true;
    return true;
  }
}

class _Native extends MessengerService {
  _Native({required super.frontendDatabase});
  bool failRestart = false;
  int starts = 0;
  final transferStarted = Completer<void>();
  final importCommitted = Completer<bool>();
  int imports = 0;

  @override
  Future<bool> requestAccountTransfer(int handle, String signature) {
    if (signature == 'malformed') {
      return super.requestAccountTransfer(handle, signature);
    }
    imports++;
    transferStarted.complete();
    return importCommitted.future;
  }

  @override
  Future<bool> init({
    String? username,
    required String muninnAddr,
    String? dbPath,
    String chunkTtl = '1w',
    required String rnsConfig,
    bool? useAutoInterface,
  }) async {
    starts++;
    if (failRestart) {
      failRestart = false;
      return false;
    }
    return super.init(
      username: username,
      muninnAddr: muninnAddr,
      dbPath: dbPath,
      chunkTtl: chunkTtl,
      rnsConfig: rnsConfig,
      useAutoInterface: useAutoInterface,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'setup survives restart independently of a legacy login, scoped to the account',
    () async {
      final dir = await Directory.systemTemp.createTemp('login-status-');
      addTearDown(() => dir.delete(recursive: true));
      final db = FrontendDatabase(path: '${dir.path}/frontend.sqlite');
      const uuid = '550e8400-e29b-41d4-a716-446655440000';
      final initial = AccountSetup(db);
      await initial.open('first', uuid);
      expect(initial.needsLogin(uuid), isTrue);
      await initial.open('first', uuid, imported: true);
      final reopened = AccountSetup(db);
      await reopened.open('first', uuid);
      expect(reopened.needsLogin(uuid), isFalse);
      await reopened.open('second', uuid);
      expect(reopened.needsLogin(uuid), isTrue);
      await reopened.open('legacy', 'Alice');
      expect(reopened.needsLogin('Alice'), isFalse);
    },
  );

  test(
    'native rejection keeps the handle, delayed import is exclusive and recovers after a failed restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('account-transfer-');
      final fixture = await OfflineRns.create(dir);
      final service = _Native(
        frontendDatabase: FrontendDatabase(path: '${dir.path}/frontend.sqlite'),
      );
      addTearDown(() async {
        await service.stopCore();
        service.dispose();
        await service.flushFrontendCache();
        await dir.delete(recursive: true);
      });
      expect(await fixture.start(service, '${dir.path}/core.db'), isTrue);
      expect(service.needsLoginSetup, isTrue);
      final handle = service.runtimeGeneration;
      final original = service.account.value;
      expect(
        await service.applyReloginSignature('malformed'),
        AccountTransferResult.failed,
      );
      expect(service.runtimeGeneration, handle);
      expect(service.account.value, same(original));
      expect(
        await service.setUsername('550e8400-e29b-41d4-a716-446655440000'),
        isFalse,
      );
      expect(await service.setUsername('  '), isFalse);
      expect(service.starts, 1);
      final pending = service.applyReloginSignature('delayed');
      await service.transferStarted.future;
      expect(service.isReady, isFalse);
      expect(
        await service.applyReloginSignature('again'),
        AccountTransferResult.failed,
      );
      expect(await service.recoverRnsConnection(), isFalse);
      service.failRestart = true;
      service.importCommitted.complete(true);
      expect(await pending, AccountTransferResult.reconnect);
      expect(service.isReady, isFalse);
      expect(await service.recoverRnsConnection(), isTrue);
      expect(service.imports, 1);
      expect(service.runtimeGeneration, isNot(handle));
      expect(service.needsLoginSetup, isFalse);
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'disposing while waiting for a peer does not resurrect the account',
    () async {
      final dir = await Directory.systemTemp.createTemp('account-dispose-');
      final fixture = await OfflineRns.create(dir);
      final service = _Native(
        frontendDatabase: FrontendDatabase(path: '${dir.path}/frontend.sqlite'),
      );
      addTearDown(() async {
        await service.flushFrontendCache();
        await dir.delete(recursive: true);
      });
      expect(await fixture.start(service, '${dir.path}/core.db'), isTrue);
      final pending = service.applyReloginSignature('delayed');
      await service.transferStarted.future;
      service.dispose();
      service.importCommitted.complete(true);
      expect(await pending, AccountTransferResult.failed);
      expect(service.starts, 1);
      expect(service.isReady, isFalse);
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
    timeout: const Timeout(Duration(minutes: 2)),
  );

  for (final ru in [false, true]) {
    testWidgets(
      'first login validates the same trimmed names as profile, ru=$ru',
      (tester) async {
        final service = _StoppedAfterSave();
        service.appearanceSettings.language = ru ? 'ru' : 'en';
        addTearDown(service.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: FirstLoginScreen(service: service, onComplete: () {}),
          ),
        );
        final input = find.byType(TextField);
        for (final name in ['  ', '550E8400-E29B-41D4-A716-446655440000']) {
          await tester.enterText(input, name);
          await tester.tap(find.text(ru ? 'Продолжить' : 'Continue'));
          await tester.pumpAndSettle();
          expect(service.config.username, 'alice');
          expect(
            find.text(
              name.trim().isEmpty
                  ? (ru ? 'Введите логин' : 'Enter a login')
                  : (ru
                        ? 'Логин не может быть UUID'
                        : 'Login cannot be a UUID'),
            ),
            findsOneWidget,
          );
        }
        expect(find.text(ru ? 'Ввести ключ' : 'Apply key'), findsOneWidget);
      },
    );
    final retry = ru ? 'Подключиться и повторить' : 'Reconnect and retry';
    testWidgets(
      'first login keeps input and reconnects after a failed restart, ru=$ru',
      (tester) async {
        final service = _StoppedAfterSave();
        service.appearanceSettings.language = ru ? 'ru' : 'en';
        addTearDown(service.dispose);
        var completed = false;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (_, rebuild) => completed
                  ? const SizedBox()
                  : FirstLoginScreen(
                      service: service,
                      onComplete: () => rebuild(() => completed = true),
                    ),
            ),
          ),
        );
        final input = find.byType(TextField);
        await tester.enterText(input, 'bob');
        await tester.tap(find.text(ru ? 'Продолжить' : 'Continue'));
        await tester.pumpAndSettle();
        expect(completed, isFalse);
        expect(service.isReady, isFalse);
        expect(tester.widget<TextField>(input).controller!.text, 'bob');
        expect(
          find.textContaining(ru ? 'Логин остался' : 'Your login is still'),
          findsOneWidget,
        );
        await tester.tap(find.text(retry));
        await tester.pumpAndSettle();
        expect(completed, isTrue);
        expect(service.attempts, [('bob', '1w', '/test/db')]);
      },
    );

    testWidgets(
      'TTL retry keeps the selected value and recovers without closing settings, ru=$ru',
      (tester) async {
        final service = _StoppedAfterSave();
        service.appearanceSettings.language = ru ? 'ru' : 'en';
        addTearDown(service.dispose);
        await tester.pumpWidget(
          MaterialApp(home: SettingsScreen(service: service)),
        );
        final storage = find.byKey(const ValueKey('settings-storage'));
        await tester.ensureVisible(storage);
        await tester.tap(storage);
        await tester.pumpAndSettle();
        final field = find.byType(DropdownButtonFormField<String>);
        await tester.ensureVisible(field);
        await tester.tap(field);
        await tester.pumpAndSettle();
        final day = ru ? '1 день' : '1 day';
        await tester.tap(find.text(day).last);
        await tester.pumpAndSettle();
        final save = find.text(ru ? 'Сохранить' : 'Save');
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(service.isReady, isFalse);
        expect(service.config.chunkTtl, '1d');
        expect(
          find.textContaining(
            ru ? 'Изменения остались' : 'Your changes are still',
          ),
          findsOneWidget,
        );
        expect(tester.state<FormFieldState<String>>(field).value, '1d');
        await tester.ensureVisible(find.text(retry));
        await tester.tap(find.text(retry));
        await tester.pumpAndSettle();
        expect(find.text(ru ? 'Сохранено' : 'Saved'), findsOneWidget);
        expect(service.attempts, [('alice', '1d', '/test/db')]);
        expect(find.text(retry), findsNothing);
      },
    );
  }

  test(
    'retry waits behind the existing connection change without re-entering the queue',
    () async {
      final service = _StoppedAfterSave()..ready = false;
      addTearDown(service.dispose);
      final gate = Completer<void>();
      final first = service.runConnectionChange(() => gate.future);
      final retry = service.setUsername('alice');
      await Future<void>.delayed(Duration.zero);
      expect(service.attempts, isEmpty);
      gate.complete();
      await first;
      expect(await retry.timeout(const Duration(seconds: 2)), isTrue);
      expect(service.attempts, hasLength(1));
    },
  );

  test(
    'SQLite login and TTL saves recover after a failed core start and allow revised input',
    () async {
      final dir = await Directory.systemTemp.createTemp('config-retry-');
      final fixture = await OfflineRns.create(dir);
      final service = _Native(
        frontendDatabase: FrontendDatabase(path: '${dir.path}/frontend.sqlite'),
      );
      addTearDown(() async {
        service.dispose();
        await service.flushFrontendCache();
        await dir.delete(recursive: true);
      });
      expect(await fixture.start(service, '${dir.path}/core.db'), isTrue);
      final id = service.currentUserId;
      service.failRestart = true;
      expect(await service.setUsername('bob'), isFalse);
      expect(service.isReady, isFalse);
      final afterLogin = service.starts;
      expect(await service.setUsername('bob'), isTrue);
      expect(service.starts, afterLogin + 1);
      expect(service.currentUsername, 'bob');
      final saved = service.config;
      final ttl = AppConfig(
        username: saved.username,
        chunkTtl: '1d',
        muninnAddr: saved.muninnAddr,
        dbPath: saved.dbPath,
        rnsConfig: saved.rnsConfig,
      );
      service.failRestart = true;
      expect(await service.saveRnsConfig(ttl), isFalse);
      expect(service.isReady, isFalse);
      final afterTtl = service.starts;
      expect(await service.saveRnsConfig(ttl), isTrue);
      expect(service.starts, afterTtl + 1);
      expect(service.config.chunkTtl, '1d');
      service.failRestart = true;
      expect(await service.setUsername('first-attempt'), isFalse);
      expect(await service.setUsername('changed-after-failure'), isTrue);
      expect(service.currentUsername, 'changed-after-failure');
      expect(service.currentUserId, id);
      expect(service.config.chunkTtl, '1d');
    },
    skip: Platform.environment['HUGINN_NATIVE_TESTS'] != '1',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
