import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/services/notification_preferences.dart';
import 'package:huginn_messenger/src/services/notification_service.dart';
import 'package:huginn_messenger/src/widgets/notification_settings_panel.dart';

class _MemoryDatabase extends FrontendDatabase {
  final values = <String, Map<String, String>>{};
  bool failRead = false;
  bool failWrite = false;
  @override
  Future<Map<String, String>> readCache(String scope) async {
    if (failRead) throw StateError('unavailable');
    return Map.of(values[scope] ?? {});
  }

  @override
  Future<void> writeCache(String scope, Map<String, String> data) async {
    if (failWrite) throw StateError('unavailable');
    (values[scope] ??= {}).addAll(data);
  }
}

void main() {
  late _MemoryDatabase database;
  late NotificationPreferences preferences;
  setUp(() {
    database = _MemoryDatabase();
    preferences = NotificationPreferences(database);
  });

  Future<void> show(WidgetTester tester, TargetPlatform platform) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: Scaffold(
          body: NotificationSettingsPanel(
            preferences: preferences,
            text: (en, ru) => en,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('iOS explains the limitation and offers no inactive actions', (
    tester,
  ) async {
    await show(tester, TargetPlatform.iOS);
    expect(NotificationService.supportsMessages(TargetPlatform.iOS), isFalse);
    expect(
      find.textContaining('System notifications are unavailable'),
      findsOneWidget,
    );
    expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
    expect(find.byIcon(Icons.open_in_new), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
  });

  testWidgets('Linux gives directions and can hide previews across restarts', (
    tester,
  ) async {
    await show(tester, TargetPlatform.linux);
    expect(find.textContaining('Linux desktop settings'), findsOneWidget);
    expect(find.byIcon(Icons.open_in_new), findsNothing);
    expect(
      tester
          .widget<ListTile>(
            find.widgetWithText(ListTile, 'Notification settings'),
          )
          .onTap,
      isNull,
    );
    expect(preferences.showPreviews, isTrue);
    await tester.tap(find.text('Show message text'));
    await tester.pumpAndSettle();
    expect(preferences.showPreviews, isFalse);
    final reopened = NotificationPreferences(database);
    expect(await reopened.load(), isTrue);
    expect(reopened.showPreviews, isFalse);
    database.failWrite = true;
    await tester.tap(find.text('Show message text'));
    await tester.pumpAndSettle();
    expect(preferences.showPreviews, isFalse);
    expect(find.text('Could not save notification settings.'), findsOneWidget);
  });

  testWidgets('Android and macOS keep the link to system settings', (
    tester,
  ) async {
    for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
      await show(tester, platform);
      expect(find.byIcon(Icons.open_in_new), findsOneWidget);
      expect(
        tester
            .widget<ListTile>(
              find.widgetWithText(ListTile, 'Notification settings'),
            )
            .onTap,
        isNotNull,
      );
    }
  });

  testWidgets('a settings read failure never exposes a preview', (
    tester,
  ) async {
    database.failRead = true;
    await show(tester, TargetPlatform.macOS);
    expect(preferences.showPreviews, isFalse);
    expect(find.textContaining('Message text is hidden'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
      isNull,
    );
    database.failRead = false;
    expect(await preferences.load(), isTrue);
    expect(preferences.showPreviews, isTrue);
  });
}
