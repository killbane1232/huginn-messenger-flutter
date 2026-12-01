import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/chat_message.dart';
import 'package:huginn_messenger/src/models/message_markdown.dart';

void main() {
  test('Telegram delimiters support nesting without consuming identifiers', () {
    final nodes = MessageMarkdown.parseInline(
      '**bold __italic__** ~~old~~ <u>under</u> ||secret|| user_name',
    );
    expect(nodes.first.kind, MessageInlineKind.bold);
    expect(nodes.first.children.last.kind, MessageInlineKind.italic);
    expect(
      nodes.where((n) => n.kind == MessageInlineKind.strike),
      hasLength(1),
    );
    expect(
      nodes.where((n) => n.kind == MessageInlineKind.underline),
      hasLength(1),
    );
    expect(
      nodes.where((n) => n.kind == MessageInlineKind.spoiler),
      hasLength(1),
    );
    expect(nodes.last.text, ' user_name');
  });

  test('escaped and unclosed delimiters stay literal', () {
    for (final source in [
      '**unfinished',
      '__unfinished',
      '||unfinished',
      '```dart\nhello',
      '<b>HTML</b>',
    ]) {
      expect(MessageMarkdown.parse(source).plainText(), source);
    }
    expect(
      MessageMarkdown.parse(
        r'\*\*plain\*\* \|\|visible\|\| C:\tmp',
      ).plainText(),
      r'**plain** ||visible|| C:\tmp',
    );
  });

  test('code is opaque and preserves spacing, Unicode and punctuation', () {
    final document = MessageMarkdown.parse(
      'Before\n```dart\n  **not bold**\n\t||не спойлер||\n```\nAfter',
    );
    expect(document.blocks.map((b) => b.kind), [
      MessageBlockKind.paragraph,
      MessageBlockKind.code,
      MessageBlockKind.paragraph,
    ]);
    expect(document.blocks[1].language, 'dart');
    expect(document.blocks[1].text, '  **not bold**\n\t||не спойлер||');
    final nested = MessageMarkdown.parseInline('**before `**` after**').single;
    expect(nested.kind, MessageInlineKind.bold);
    expect(nested.children[1].kind, MessageInlineKind.code);
    expect(nested.plainText(), 'before ** after');
    expect(
      MessageMarkdown.parse('```one line```').blocks.single.kind,
      MessageBlockKind.code,
    );
    expect(
      MessageMarkdown.parseInline('x ```**literal**``` y')[1].kind,
      MessageInlineKind.code,
    );
  });

  test('quotes, headings, lists and line breaks keep their content', () {
    final document = MessageMarkdown.parse(
      '# Title\r\n> **Quote**\r\n> next\r\n\r\n- first\r\n2. second\r\nBody\r\nnext',
    );
    expect(document.blocks.map((b) => b.kind), [
      MessageBlockKind.heading,
      MessageBlockKind.quote,
      MessageBlockKind.listItem,
      MessageBlockKind.listItem,
      MessageBlockKind.paragraph,
    ]);
    expect(document.blocks[1].plainText(), 'Quote\nnext');
    expect(document.blocks[3].marker, '2.');
    expect(document.blocks.last.text, 'Body\nnext');
  });

  test('only web and mail links become interactive', () {
    final nodes = MessageMarkdown.parseInline(
      '[site](https://example.com/a_(b)) https://example.com. [bad](javascript:alert(1))',
    );
    final links = nodes.where((n) => n.kind == MessageInlineKind.link).toList();
    expect(links.map((n) => n.url), [
      'https://example.com/a_(b)',
      'https://example.com',
    ]);
    expect(links.first.plainText(), 'site');
    for (final url in [
      'file:///tmp/test',
      'javascript:alert(1)',
      'data:text/html,test',
      'https:',
      'relative',
    ]) {
      expect(MessageMarkdown.isSafeLink(url), isFalse);
    }
    expect(MessageMarkdown.isSafeLink('mailto:hello@example.com'), isTrue);
  });

  test('previews strip formatting and hide spoilers, including replies', () {
    expect(
      FormattedMessageText.makePreview('**Hello** __world__ ||secret||'),
      'Hello world [Спойлер]',
    );
    expect(
      FormattedMessageText.makePreview('```dart\nprint(1);\n```'),
      'print(1);',
    );
    final reply = FormattedMessageText.encodeReply(
      author: 'Alice',
      preview: '||secret||',
      body: '**Answer**',
    );
    expect(FormattedMessageText.parse(reply).reply?.preview, '[Спойлер]');
    expect(FormattedMessageText.makePreview(reply), 'Answer');
    expect(
      MessageMarkdown.parse('`||literal||`').plainText(hideSpoilers: true),
      '||literal||',
    );
  });
}
