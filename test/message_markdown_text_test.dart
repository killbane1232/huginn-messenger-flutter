import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/services/appearance_settings.dart';
import 'package:huginn_messenger/src/services/frontend_database.dart';
import 'package:huginn_messenger/src/widgets/message_markdown_text.dart';
import 'package:huginn_messenger/src/widgets/message_formatting.dart';

void main() {
  Future<void> show(
    WidgetTester tester,
    String text, {
    double width = 300,
    Brightness brightness = Brightness.light,
    double scale = 1,
    Future<bool> Function(String)? onOpenLink,
    MessageTranslation? translate,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: SingleChildScrollView(
            child: Center(
              child: SizedBox(
                width: width,
                child: MessageMarkdownText(
                  text: text,
                  onOpenLink: onOpenLink,
                  translate: translate,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  List<TextSpan> spans(WidgetTester tester) {
    final found = <TextSpan>[];
    void visit(InlineSpan span) {
      if (span is TextSpan) {
        found.add(span);
        span.children?.forEach(visit);
      }
    }

    for (final text in tester.widgetList<Text>(
      find.descendant(
        of: find.byType(MessageMarkdownText),
        matching: find.byType(Text),
      ),
    )) {
      if (text.textSpan != null) visit(text.textSpan!);
    }
    return found;
  }

  for (final language in ['en', 'ru']) {
    testWidgets(
      'spoiler controls, code actions and link feedback use $language',
      (tester) async {
        final settings = AppearanceSettings(FrontendDatabase())
          ..language = language;
        addTearDown(settings.dispose);
        final t = settings.text;
        final semantics = tester.ensureSemantics();
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (_) async => null,
        );
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        final reveal = t('Show spoiler', 'Показать спойлер');
        final hide = t('Hide spoiler', 'Скрыть спойлер');
        final copy = t('Copy code', 'Скопировать код');
        await show(
          tester,
          '||secret||\n```\nx\n```\nUse `value`',
          translate: t,
        );
        expect(find.bySemanticsLabel(reveal), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('secret')), findsNothing);
        await tester.tap(find.byTooltip(reveal));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel(RegExp(hide)), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('secret')), findsOneWidget);
        await tester.tap(find.byTooltip(hide));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel(reveal), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('secret')), findsNothing);
        expect(find.text(t('Code', 'Код')), findsOneWidget);
        expect(find.text(t('Copy', 'Копировать')), findsOneWidget);
        final inline = spans(tester).firstWhere((span) => span.text == 'value');
        expect(inline.semanticsLabel, contains(copy));
        semantics.dispose();
        await tester.tap(find.byTooltip(copy));
        await tester.pump();
        expect(find.text(t('Copied', 'Скопировано')), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        (inline.recognizer as dynamic).onTap();
        await tester.pumpAndSettle();
        expect(find.text(t('Code copied', 'Код скопирован')), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await show(
          tester,
          '[Site](https://example.com)',
          translate: t,
          onOpenLink: (_) async => false,
        );
        await tester.tap(find.text('Site'));
        await tester.pumpAndSettle();
        expect(
          find.text(t('Could not open link', 'Не удалось открыть ссылку')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'clipboard failures use $language for code blocks and inline code',
      (tester) async {
        final settings = AppearanceSettings(FrontendDatabase())
          ..language = language;
        addTearDown(settings.dispose);
        final t = settings.text;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            throw PlatformException(code: 'unavailable');
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        for (final block in [true, false]) {
          await show(
            tester,
            block ? '```\nvalue\n```' : '`value`',
            translate: t,
          );
          if (block) {
            await tester.tap(find.byTooltip(t('Copy code', 'Скопировать код')));
          } else {
            final inline = spans(
              tester,
            ).firstWhere((span) => span.text == 'value');
            (inline.recognizer as dynamic).onTap();
          }
          await tester.pumpAndSettle();
          expect(
            find.text(t('Could not copy code', 'Не удалось скопировать код')),
            findsOneWidget,
          );
          await tester.pumpWidget(const SizedBox());
        }
      },
    );
  }

  testWidgets('renders nested styles instead of Markdown punctuation', (
    tester,
  ) async {
    await show(tester, '**bold __both__** __italic__ ~~<u>decorated</u>~~');
    final text = spans(tester);
    expect(
      text.firstWhere((s) => s.text == 'bold ').style?.fontWeight,
      FontWeight.w700,
    );
    final both = text.firstWhere((s) => s.text == 'both').style!;
    expect(both.fontWeight, FontWeight.w700);
    expect(both.fontStyle, FontStyle.italic);
    final decoration = text
        .firstWhere((s) => s.text == 'decorated')
        .style!
        .decoration!;
    expect(decoration.contains(TextDecoration.lineThrough), isTrue);
    expect(decoration.contains(TextDecoration.underline), isTrue);
    final decoratedStyle = text.firstWhere((s) => s.text == 'decorated').style!;
    expect(decoratedStyle.decorationColor, decoratedStyle.color);
  });

  testWidgets('spoilers hide their semantics and reveal only after a tap', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await show(tester, 'Before ||секрет|| after');
    expect(find.bySemanticsLabel('секрет'), findsNothing);
    expect(find.bySemanticsLabel('Показать спойлер'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('секрет')).style?.color,
      Colors.transparent,
    );
    await tester.tap(find.byTooltip('Показать спойлер'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Показать спойлер'), findsNothing);
    expect(find.text('секрет'), findsOneWidget);
    await show(tester, 'Before ||новый секрет|| after');
    expect(find.byTooltip('Показать спойлер'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('новый секрет')).style?.color,
      Colors.transparent,
    );
    semantics.dispose();
  });

  testWidgets('copying fenced and inline code preserves exact contents', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await show(tester, '```dart\n  **literal**\n\t||secret||\n```');
    await tester.tap(find.byTooltip('Скопировать код'));
    await tester.pump();
    expect(copied, '  **literal**\n\t||secret||');
    expect(find.text('Скопировано'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await show(tester, 'Use `copy me` here');
    final code = spans(tester).firstWhere((s) => s.text == 'copy me');
    (code.recognizer as dynamic).onTap();
    await tester.pump();
    expect(copied, 'copy me');
  });

  testWidgets('a link opens the original URL on tap', (tester) async {
    String? opened;
    await show(
      tester,
      '[Open website](https://example.com/path)',
      onOpenLink: (url) async {
        opened = url;
        return true;
      },
    );
    await tester.tap(find.text('Open website'));
    await tester.pump();
    expect(opened, 'https://example.com/path');
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'long blocks fit a narrow $brightness bubble at large text scale',
      (tester) async {
        await show(
          tester,
          '> **Quote**\n> ${'long quote ' * 10}\n```dart\n${'long_code_' * 50}\n```\n||${'secret ' * 20}||\n- ${'item ' * 15}',
          width: 220,
          brightness: brightness,
          scale: 1.6,
        );
        expect(tester.takeException(), isNull);
        final codeScroll = tester.widget<SingleChildScrollView>(
          find.byWidgetPredicate(
            (widget) =>
                widget is SingleChildScrollView &&
                widget.scrollDirection == Axis.horizontal,
          ),
        );
        expect(codeScroll.scrollDirection, Axis.horizontal);
        await tester.ensureVisible(find.byTooltip('Показать спойлер'));
        await tester.tap(
          find.byTooltip('Показать спойлер'),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );
  }

  test(
    'formatting wraps and unwraps a Unicode selection and inserts at cursor',
    () {
      final controller = TextEditingController(text: 'Hello 😀 world');
      addTearDown(controller.dispose);
      controller.selection = const TextSelection(
        baseOffset: 6,
        extentOffset: 8,
      );
      MessageFormat.bold.apply(controller);
      expect(controller.text, 'Hello **😀** world');
      expect(controller.selection.textInside(controller.text), '😀');
      MessageFormat.bold.apply(controller);
      expect(controller.text, 'Hello 😀 world');
      controller.selection = TextSelection.collapsed(
        offset: controller.text.length,
      );
      MessageFormat.spoiler.apply(controller);
      expect(controller.text, 'Hello 😀 world||||');
      expect(controller.selection.start, controller.text.length - 2);
    },
  );

  for (final language in ['en', 'ru']) {
    testWidgets(
      'composer shortcuts and $language menu format the current selection',
      (tester) async {
        final settings = AppearanceSettings(FrontendDatabase())
          ..language = language;
        addTearDown(settings.dispose);
        final t = settings.text;
        final controller = TextEditingController(text: 'Hello');
        final focus = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focus.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MessageFormattingShortcuts(
                controller: controller,
                child: TextField(
                  controller: controller,
                  focusNode: focus,
                  contextMenuBuilder: (context, editableTextState) =>
                      MessageFormattingContextMenu(
                        editableTextState: editableTextState,
                        translate: t,
                      ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byType(TextField));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Форматирование'), findsNothing);
        final editable = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        editable.showToolbar();
        await tester.pumpAndSettle();
        for (final format in MessageFormat.values) {
          expect(find.text(t(format.englishLabel, format.label)), findsNothing);
        }
        editable.hideToolbar();
        controller.selection = const TextSelection(
          baseOffset: 0,
          extentOffset: 5,
        );
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        expect(controller.text, '**Hello**');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        expect(controller.text, '**__Hello__**');
        await tester.pumpAndSettle();
        editable.showToolbar();
        await tester.pumpAndSettle();
        expect(find.text(t('Copy', 'Копировать')), findsOneWidget);
        expect(find.text(t('Cut', 'Вырезать')), findsOneWidget);
        for (final format in MessageFormat.values) {
          expect(
            find.text(t(format.englishLabel, format.label)),
            findsOneWidget,
          );
        }
        await tester.tap(find.text(t('Underline', 'Подчёркнутый')));
        await tester.pumpAndSettle();
        expect(controller.text, '**__<u>Hello</u>__**');
        expect(controller.selection.textInside(controller.text), 'Hello');
        expect(find.byType(MessageFormattingContextMenu), findsNothing);
        expect(focus.hasFocus, isTrue);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'selecting read-only code shows only translated $language selection actions',
      (tester) async {
        final settings = AppearanceSettings(FrontendDatabase())
          ..language = language;
        addTearDown(settings.dispose);
        final t = settings.text;
        await show(tester, '```\nabc def\n```', translate: t);
        await tester.tap(find.byType(SelectableText));
        await tester.pumpAndSettle();
        final editable = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        editable.widget.controller.selection = const TextSelection(
          baseOffset: 0,
          extentOffset: 3,
        );
        await tester.pumpAndSettle();
        editable.showToolbar();
        await tester.pumpAndSettle();
        Finder action(String label) => find.descendant(
          of: find.byType(MessageFormattingContextMenu),
          matching: find.text(label),
        );
        expect(action(t('Copy', 'Копировать')), findsOneWidget);
        expect(action(t('Select all', 'Выделить всё')), findsOneWidget);
        expect(action(t('Cut', 'Вырезать')), findsNothing);
        expect(action(t('Bold', 'Жирный')), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  }
}
