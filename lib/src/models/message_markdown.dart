import 'peer_link.dart';

enum MessageInlineKind {
  text,
  bold,
  italic,
  strike,
  underline,
  code,
  spoiler,
  link,
}

class MessageInline {
  final MessageInlineKind kind;
  final String text;
  final List<MessageInline> children;
  final String? url;

  const MessageInline(
    this.kind,
    this.text, {
    this.children = const [],
    this.url,
  });

  String plainText({
    bool hideSpoilers = false,
    String spoilerLabel = '[Спойлер]',
  }) {
    if (hideSpoilers && kind == MessageInlineKind.spoiler) return spoilerLabel;
    return children.isEmpty
        ? text
        : children
              .map(
                (child) => child.plainText(
                  hideSpoilers: hideSpoilers,
                  spoilerLabel: spoilerLabel,
                ),
              )
              .join();
  }
}

enum MessageBlockKind { paragraph, quote, code, heading, listItem }

class MessageBlock {
  final MessageBlockKind kind;
  final String text;
  final String language;
  final String marker;
  final int level;
  final List<MessageInline> inlines;

  MessageBlock(
    this.kind,
    this.text, {
    this.language = '',
    this.marker = '',
    this.level = 0,
  }) : inlines = kind == MessageBlockKind.code
           ? const []
           : MessageMarkdown.parseInline(text);

  String plainText({
    bool hideSpoilers = false,
    String spoilerLabel = '[Спойлер]',
  }) => kind == MessageBlockKind.code
      ? text
      : inlines
            .map(
              (span) => span.plainText(
                hideSpoilers: hideSpoilers,
                spoilerLabel: spoilerLabel,
              ),
            )
            .join();
}

/// A small, literal-by-default chat dialect. Unlike CommonMark, __ is italic.
/// Code is opaque, escaped delimiters stay literal, and arbitrary HTML is text.
class MessageMarkdown {
  final List<MessageBlock> blocks;

  const MessageMarkdown._(this.blocks);

  factory MessageMarkdown.parse(String source) {
    final lines = source.replaceAll('\r\n', '\n').split('\n');
    final blocks = <MessageBlock>[];
    final paragraph = <String>[];
    void flush() {
      final text = paragraph.join('\n').replaceAll(RegExp(r'\n+$'), '');
      if (text.isNotEmpty) {
        blocks.add(MessageBlock(MessageBlockKind.paragraph, text));
      }
      paragraph.clear();
    }

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final fence = RegExp(r'^\s*(`{3,})(.*)$').firstMatch(line);
      if (fence != null) {
        final marker = fence[1]!;
        final rest = fence[2]!;
        if (rest.endsWith(marker) && rest.length > marker.length) {
          flush();
          blocks.add(
            MessageBlock(
              MessageBlockKind.code,
              rest.substring(0, rest.length - marker.length),
            ),
          );
          continue;
        }
        // Only consume a fence if it closes; incomplete messages remain readable.
        var end = i + 1;
        while (end < lines.length && lines[end].trim() != marker) {
          end++;
        }
        if (end < lines.length) {
          flush();
          blocks.add(
            MessageBlock(
              MessageBlockKind.code,
              lines.sublist(i + 1, end).join('\n'),
              language: rest.trim(),
            ),
          );
          i = end;
          continue;
        }
      }
      if (RegExp(r'^>\s?').hasMatch(line)) {
        flush();
        final quote = <String>[];
        while (i < lines.length && lines[i].startsWith('>')) {
          quote.add(lines[i].replaceFirst(RegExp(r'^> ?'), ''));
          i++;
        }
        i--;
        blocks.add(MessageBlock(MessageBlockKind.quote, quote.join('\n')));
        continue;
      }
      final heading = RegExp(r'^(#{1,6})\s+(.+)$').firstMatch(line);
      final list = RegExp(
        r'^\s*(?:([-+*])|(\d+[.)]))\s+(.+)$',
      ).firstMatch(line);
      if (heading != null || list != null) {
        flush();
        blocks.add(
          heading != null
              ? MessageBlock(
                  MessageBlockKind.heading,
                  heading[2]!,
                  level: heading[1]!.length,
                )
              : MessageBlock(
                  MessageBlockKind.listItem,
                  list![3]!,
                  marker: list[2] ?? '•',
                ),
        );
        continue;
      }
      if (line.isNotEmpty || paragraph.isNotEmpty) paragraph.add(line);
    }
    flush();
    return MessageMarkdown._(blocks);
  }

  String plainText({
    bool hideSpoilers = false,
    String spoilerLabel = '[Спойлер]',
  }) => blocks
      .map(
        (block) => block.plainText(
          hideSpoilers: hideSpoilers,
          spoilerLabel: spoilerLabel,
        ),
      )
      .join('\n');

  static const _delimiters = {
    '**': MessageInlineKind.bold,
    '__': MessageInlineKind.italic,
    '~~': MessageInlineKind.strike,
    '||': MessageInlineKind.spoiler,
    '<u>': MessageInlineKind.underline,
  };
  static final _bareLink = RegExp(
    r'(?:https?://|huginn://)[^\s<>]+',
    caseSensitive: false,
  );
  static final _escapable = RegExp(r'[\\`*_~|\[\]()<>#+.!-]');

  static bool isSafeLink(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null) return false;
    return ((uri.scheme == 'https' || uri.scheme == 'http') &&
            uri.host.isNotEmpty) ||
        (uri.scheme == 'mailto' && uri.path.isNotEmpty);
  }

  static bool _isMessageLink(String value) =>
      isSafeLink(value) || PeerLink.tryParse(value) != null;

  static List<MessageInline> parseInline(String source, [int depth = 0]) {
    if (depth >= 12) return [MessageInline(MessageInlineKind.text, source)];
    final result = <MessageInline>[];
    var plain = StringBuffer();
    void flush() {
      if (plain.isNotEmpty) {
        result.add(MessageInline(MessageInlineKind.text, plain.toString()));
        plain = StringBuffer();
      }
    }

    var i = 0;
    while (i < source.length) {
      if (source[i] == r'\' &&
          i + 1 < source.length &&
          _escapable.hasMatch(source[i + 1])) {
        plain.write(source[i + 1]);
        i += 2;
        continue;
      }
      if (source[i] == '`') {
        var length = 1;
        while (i + length < source.length && source[i + length] == '`') {
          length++;
        }
        final marker = '`' * length;
        final end = _closingCode(source, marker, i + length);
        if (end > i + length) {
          flush();
          result.add(
            MessageInline(
              MessageInlineKind.code,
              source.substring(i + length, end),
            ),
          );
          i = end + length;
          continue;
        }
        plain.write(marker);
        i += length;
        continue;
      }
      if (source[i] == '[') {
        final labelEnd = _closing(source, '](', i + 1);
        if (labelEnd >= 0) {
          var end = labelEnd + 2;
          var parentheses = 1;
          while (end < source.length) {
            if (source[end] == '(') parentheses++;
            if (source[end] == ')' && --parentheses == 0) break;
            end++;
          }
          if (end < source.length) {
            final url = source.substring(labelEnd + 2, end);
            if (_isMessageLink(url)) {
              flush();
              final label = source.substring(i + 1, labelEnd);
              result.add(
                MessageInline(
                  MessageInlineKind.link,
                  label,
                  children: parseInline(label, depth + 1),
                  url: url,
                ),
              );
              i = end + 1;
              continue;
            }
          }
        }
      }
      final link = _bareLink.matchAsPrefix(source, i);
      if (link != null) {
        var url = link[0]!.replaceFirst(RegExp(r'[.,!?:;]+$'), '');
        while (url.endsWith(')') &&
            ')'.allMatches(url).length > '('.allMatches(url).length) {
          url = url.substring(0, url.length - 1);
        }
        // A closing format marker is not part of an auto-detected URL.
        for (final marker in ['**', '__', '~~', '||']) {
          if (url.endsWith(marker)) {
            url = url.substring(0, url.length - marker.length);
          }
        }
        if (_isMessageLink(url)) {
          flush();
          result.add(MessageInline(MessageInlineKind.link, url, url: url));
          i += url.length;
          continue;
        }
      }
      var matched = false;
      for (final entry in _delimiters.entries) {
        if (!source.startsWith(entry.key, i)) continue;
        final close = entry.key == '<u>' ? '</u>' : entry.key;
        final start = i + entry.key.length;
        final end = _closing(source, close, start);
        if (end <= start) continue;
        flush();
        final text = source.substring(start, end);
        result.add(
          MessageInline(
            entry.value,
            text,
            children: parseInline(text, depth + 1),
          ),
        );
        i = end + close.length;
        matched = true;
        break;
      }
      if (!matched) plain.write(source[i++]);
    }
    flush();
    return result;
  }

  static int _closingCode(String source, String marker, int start) {
    var index = source.indexOf(marker, start);
    while (index >= 0) {
      final end = index + marker.length;
      if ((index == 0 || source[index - 1] != '`') &&
          (end == source.length || source[end] != '`')) {
        return index;
      }
      index = source.indexOf(marker, end);
    }
    return -1;
  }

  static int _closing(String source, String marker, int start) {
    for (var i = start; i < source.length; i++) {
      if (source[i] == r'\') {
        i++;
      } else if (source.startsWith(marker, i)) {
        return i;
      } else if (source[i] == '`') {
        var length = 1;
        while (i + length < source.length && source[i + length] == '`') {
          length++;
        }
        final end = _closingCode(source, '`' * length, i + length);
        if (end >= 0) i = end + length - 1;
      }
    }
    return -1;
  }
}
