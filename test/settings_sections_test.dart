import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/main.dart';
import 'package:huginn_messenger/src/services/account_login.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/appearance_settings.dart';

class MemorySettingsDatabase extends FrontendDatabase {
  final values = <String, Map<String, String>>{};
  @override
  Future<Map<String, String>> readCache(String scope) async =>
      Map.of(values[scope] ?? {});
  @override
  Future<void> writeCache(String scope, Map<String, String> data) async =>
      (values[scope] ??= {}).addAll(data);
}

class SettingsTestService extends MessengerService {
  SettingsTestService() : super(frontendDatabase: MemorySettingsDatabase());
  AppConfig value = AppConfig(
    username: 'alice',
    muninnAddr: 'rns://0123456789abcdef0123456789abcdef',
    chunkTtl: '1m',
  );
  @override
  AppConfig get config => value;
  @override
  String get currentPeerKey => '${value.username}:key';

  @override
  Future<AccountTransferResult> applyReloginSignature(String signature) async {
    if (signature != 'token') return AccountTransferResult.failed;
    value = AppConfig(username: 'bob', chunkTtl: '1d');
    return AccountTransferResult.restored;
  }

  @override
  Future<bool> saveRnsConfig(AppConfig config) async {
    value = config;
    return true;
  }
}

void main() {
  late SettingsTestService service;
  setUp(() => service = SettingsTestService());
  tearDown(() => service.dispose());

  Future<void> show(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await service.appearanceSettings.load();
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: service.appearanceSettings,
        builder: (context, _) => MaterialApp(
          theme: service.appearanceSettings.theme(Brightness.light),
          darkTheme: service.appearanceSettings.theme(Brightness.dark),
          themeMode: service.appearanceSettings.themeMode,
          home: SettingsScreen(service: service),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, String section) async {
    final tile = find.byKey(ValueKey('settings-$section'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }

  testWidgets('restored profile owns the username editor and message TTL', (
    tester,
  ) async {
    await show(tester, const Size(390, 844));
    await select(tester, 'profile');
    final username = find.widgetWithText(TextField, 'Username');
    final original = tester.widget<TextField>(username).controller;
    await tester.enterText(username, 'unfinished');
    for (final token in ['bad', 'token']) {
      await tester.ensureVisible(find.text('Apply key'));
      await tester.tap(find.text('Apply key'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        token,
      );
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      if (token == 'bad') {
        expect(
          find.textContaining('Could not restore the account'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
      final updated = tester.widget<TextField>(username).controller!;
      expect(updated.text, token == 'bad' ? 'unfinished' : 'bob');
      expect(identical(original, updated), token == 'bad');
    }
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(service.value.username, 'bob');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await select(tester, 'storage');
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(service.value.chunkTtl, '1d');
  });

  for (final ru in [false, true]) {
    testWidgets('profile rejects UUID and blank names before saving, ru=$ru', (
      tester,
    ) async {
      await service.appearanceSettings.update(locale: ru ? 'ru' : 'en');
      await show(tester, const Size(390, 844));
      await select(tester, 'profile');
      final username = find.widgetWithText(
        TextField,
        ru ? 'Логин' : 'Username',
      );
      final save = find.text(ru ? 'Сохранить' : 'Save');
      for (final invalid in ['  ', '550E8400-E29B-41D4-A716-446655440000']) {
        await tester.enterText(username, invalid);
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(
          find.text(
            invalid.trim().isEmpty
                ? (ru ? 'Введите логин' : 'Enter a login')
                : (ru ? 'Логин не может быть UUID' : 'Login cannot be a UUID'),
          ),
          findsOneWidget,
        );
        expect(service.value.username, 'alice');
      }
      await tester.enterText(username, '  Алиса  ');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(service.value.username, 'Алиса');
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'phone shows categories, profile saves independently, back returns to menu',
    (tester) async {
      await show(tester, const Size(390, 844));
      for (final section in [
        'profile',
        'connection',
        'general',
        'updates',
        'notifications',
        'storage',
        'appearance',
        'language',
        'stickers',
        'folders',
      ]) {
        expect(find.byKey(ValueKey('settings-$section')), findsOneWidget);
      }
      for (final excluded in [
        'Proxy',
        'Privacy and Security',
        'Active Sessions',
      ]) {
        expect(find.text(excluded), findsNothing);
      }
      await select(tester, 'profile');
      await tester.enterText(find.widgetWithText(TextField, 'Username'), 'bob');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(service.value.username, 'bob');
      expect(service.value.chunkTtl, '1m');
      expect(
        service.value.muninnAddr,
        'rns://0123456789abcdef0123456789abcdef',
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await select(tester, 'storage');
      expect(find.text('File chunks'), findsOneWidget);
      expect(find.text('Downloaded files'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Username'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final russian in [false, true]) {
    testWidgets(
      'storage distinguishes fixed file retention and editable message TTL, ru=$russian',
      (tester) async {
        await service.appearanceSettings.update(locale: russian ? 'ru' : 'en');
        await show(
          tester,
          russian ? const Size(350, 690) : const Size(1120, 800),
        );
        await select(tester, 'storage');
        final period = find.textContaining(russian ? '365 дней' : '365 days');
        expect(period, findsOneWidget);
        expect(
          find.textContaining(russian ? '«Избранном»' : 'Saved Messages'),
          findsOneWidget,
        );
        final dropdown = find.byType(DropdownButtonFormField<String>);
        expect(dropdown, findsOneWidget);
        await tester.ensureVisible(dropdown);
        expect(
          find.text(
            russian ? 'Срок хранения частей сообщений' : 'Message chunk TTL',
          ),
          findsOneWidget,
        );
        expect(find.text(russian ? '1 месяц' : '1 month'), findsOneWidget);
        await tester.tap(dropdown);
        await tester.pumpAndSettle();
        expect(find.text(russian ? '1 неделя' : '1 week'), findsWidgets);
        await tester.tap(find.text(russian ? '1 день' : '1 day').last);
        await tester.pumpAndSettle();
        final save = find.text(russian ? 'Сохранить' : 'Save');
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(service.value.chunkTtl, '1d');
        expect(period, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('desktop changes live theme, menu color and selected language', (
    tester,
  ) async {
    await show(tester, const Size(1120, 800));
    await select(tester, 'appearance');
    await tester.tap(find.byKey(const ValueKey('theme-dark')));
    await tester.pumpAndSettle();
    expect(
      Theme.of(
        tester.element(find.byKey(const ValueKey('theme-dark'))),
      ).brightness,
      Brightness.dark,
    );
    await tester.tap(find.byKey(const ValueKey('accent-5')));
    await tester.pumpAndSettle();
    expect(service.appearanceSettings.accent, AppearanceSettings.accents.last);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(service.appearanceSettings.colorfulMenu, isFalse);
    await select(tester, 'language');
    expect(find.text('Русский'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('language-ru')));
    await tester.pumpAndSettle();
    expect(find.text('Настройки'), findsOneWidget);
    expect(find.text('Соединение'), findsOneWidget);
    expect(service.appearanceSettings.language, 'ru');
    await select(tester, 'appearance');
    expect(find.text('Тёмная'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
