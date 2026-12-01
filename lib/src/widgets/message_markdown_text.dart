import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/message_markdown.dart';
import '../services/platform_service.dart';

/// Telegram-style message typography, using the containing bubble's colors.
class MessageMarkdownText extends StatefulWidget {
  final String text;
  final TextStyle? style;
  final Color? accentColor;
  final Future<bool> Function(String)? onOpenLink;

  const MessageMarkdownText({
    super.key,
    required this.text,
    this.style,
    this.accentColor,
    this.onOpenLink,
  });

  @override
  State<MessageMarkdownText> createState() => _MessageMarkdownTextState();
}

class _MessageMarkdownTextState extends State<MessageMarkdownText> {
  late MessageMarkdown _document;
  final _recognizers = <MessageInline, TapGestureRecognizer>{};

  @override
  void initState() {
    super.initState();
    _document = MessageMarkdown.parse(widget.text);
  }

  @override
  void didUpdateWidget(MessageMarkdownText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _disposeRecognizers();
      _document = MessageMarkdown.parse(widget.text);
    }
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers.values) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  TapGestureRecognizer _onTap(MessageInline node, VoidCallback callback) {
    return (_recognizers.putIfAbsent(node, TapGestureRecognizer.new))
      ..onTap = callback;
  }

  Future<void> _copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) _notice('Код скопирован');
    } catch (_) {
      if (mounted) _notice('Не удалось скопировать код');
    }
  }

  void _notice(String text) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _openLink(String url) async {
    final opened = await (widget.onOpenLink ?? PlatformService.openUrl)(url);
    if (!opened && mounted) _notice('Не удалось открыть ссылку');
  }

  List<InlineSpan> _spans(
    List<MessageInline> nodes,
    TextStyle style,
    Color accent,
    double maxWidth, [
    TapGestureRecognizer? linkRecognizer,
  ]) {
    return nodes.map<InlineSpan>((node) {
      var next = style;
      switch (node.kind) {
        case MessageInlineKind.text:
          return TextSpan(
            text: node.text,
            style: style,
            recognizer: linkRecognizer,
            mouseCursor: linkRecognizer == null
                ? null
                : SystemMouseCursors.click,
          );
        case MessageInlineKind.bold:
          next = style.copyWith(fontWeight: FontWeight.w700);
        case MessageInlineKind.italic:
          next = style.copyWith(fontStyle: FontStyle.italic);
        case MessageInlineKind.strike:
        case MessageInlineKind.underline:
          next = style.copyWith(
            decorationColor: style.color,
            decoration: TextDecoration.combine([
              if (style.decoration != null) style.decoration!,
              node.kind == MessageInlineKind.strike
                  ? TextDecoration.lineThrough
                  : TextDecoration.underline,
            ]),
          );
        case MessageInlineKind.code:
          return TextSpan(
            text: node.text,
            style: style.copyWith(
              fontFamily: 'monospace',
              fontSize: (style.fontSize ?? 14) * 0.94,
              color: accent,
              backgroundColor: accent.withValues(alpha: 0.10),
            ),
            mouseCursor: SystemMouseCursors.click,
            recognizer: _onTap(node, () => unawaited(_copy(node.text))),
          );
        case MessageInlineKind.link:
          final linkStyle = style.copyWith(
            color: accent,
            decoration: TextDecoration.combine([
              if (style.decoration != null) style.decoration!,
              TextDecoration.underline,
            ]),
            decorationColor: accent.withValues(alpha: 0.45),
          );
          final recognizer = _onTap(
            node,
            () => unawaited(_openLink(node.url!)),
          );
          return TextSpan(
            text: node.children.isEmpty ? node.text : null,
            children: node.children.isEmpty
                ? null
                : _spans(
                    node.children,
                    linkStyle,
                    accent,
                    maxWidth,
                    recognizer,
                  ),
            style: linkStyle,
            mouseCursor: SystemMouseCursors.click,
            recognizer: recognizer,
          );
        case MessageInlineKind.spoiler:
          return WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: _Spoiler(
                key: ObjectKey(node),
                node: node,
                style: style,
                accent: accent,
                revealed: () => Text.rich(
                  TextSpan(
                    children: _spans(
                      node.children,
                      style,
                      accent,
                      maxWidth,
                      linkRecognizer,
                    ),
                  ),
                  style: style,
                ),
              ),
            ),
          );
      }
      return TextSpan(
        children: _spans(node.children, next, accent, maxWidth, linkRecognizer),
        style: next,
      );
    }).toList();
  }

  Widget _text(
    MessageBlock block,
    TextStyle style,
    Color accent,
    double width,
  ) {
    if (block.inlines.every((node) => node.kind == MessageInlineKind.text)) {
      return Text(block.plainText(), style: style);
    }
    return Text.rich(
      TextSpan(children: _spans(block.inlines, style, accent, width)),
      style: style,
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(
      context,
    ).style.merge(widget.style).copyWith(height: 1.4);
    final accent = widget.accentColor ?? Theme.of(context).colorScheme.primary;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < _document.blocks.length; i++) ...[
              if (i > 0)
                SizedBox(
                  height: _document.blocks[i].kind == MessageBlockKind.listItem
                      ? 4
                      : 10,
                ),
              switch (_document.blocks[i]) {
                final block when block.kind == MessageBlockKind.code =>
                  _CodeBlock(
                    key: ObjectKey(block),
                    text: block.text,
                    language: block.language,
                    style: style,
                    accent: accent,
                  ),
                final block when block.kind == MessageBlockKind.quote =>
                  Container(
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.08),
                      border: Border(left: BorderSide(color: accent, width: 3)),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    padding: const EdgeInsets.fromLTRB(11, 8, 8, 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Flexible(
                          child: _text(
                            block,
                            style,
                            accent,
                            math.max(0, width - 49),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          Icons.format_quote_rounded,
                          color: accent,
                          size: 19,
                        ),
                      ],
                    ),
                  ),
                final block when block.kind == MessageBlockKind.heading =>
                  _text(
                    block,
                    style.copyWith(
                      fontSize:
                          (style.fontSize ?? 14) + math.max(1, 5 - block.level),
                      fontWeight: FontWeight.w700,
                    ),
                    accent,
                    width,
                  ),
                final block when block.kind == MessageBlockKind.listItem => Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 28,
                      child: Text(
                        block.marker,
                        style: style.copyWith(
                          color: accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Flexible(
                      child: _text(
                        block,
                        style,
                        accent,
                        math.max(0, width - 28),
                      ),
                    ),
                  ],
                ),
                final block => _text(block, style, accent, width),
              },
            ],
          ],
        );
      },
    );
  }
}

class _CodeBlock extends StatefulWidget {
  final String text;
  final String language;
  final TextStyle style;
  final Color accent;

  const _CodeBlock({
    super.key,
    required this.text,
    required this.language,
    required this.style,
    required this.accent,
  });

  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.text));
      if (!mounted) return;
      _timer?.cancel();
      setState(() => _copied = true);
      _timer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Не удалось скопировать код')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: widget.accent.withValues(alpha: 0.07),
        border: Border(
          left: BorderSide(
            color: widget.accent.withValues(alpha: 0.7),
            width: 3,
          ),
        ),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: widget.accent.withValues(alpha: 0.08),
            child: InkWell(
              onTap: _copy,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.language.isEmpty ? 'Код' : widget.language,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: widget.style.copyWith(
                          color: widget.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 3,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Tooltip(
                          message: _copied ? 'Скопировано' : 'Скопировать код',
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  _copied ? 'Скопировано' : 'Копировать',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: widget.style.copyWith(
                                    color: widget.accent,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(
                                _copied
                                    ? Icons.check_rounded
                                    : Icons.copy_rounded,
                                color: widget.accent,
                                size: 15,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              widget.text,
              textDirection: TextDirection.ltr,
              style: widget.style.copyWith(
                fontFamily: 'monospace',
                fontSize: (widget.style.fontSize ?? 14) * 0.94,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Spoiler extends StatefulWidget {
  final MessageInline node;
  final TextStyle style;
  final Color accent;
  final Widget Function() revealed;

  const _Spoiler({
    super.key,
    required this.node,
    required this.style,
    required this.accent,
    required this.revealed,
  });

  @override
  State<_Spoiler> createState() => _SpoilerState();
}

class _SpoilerState extends State<_Spoiler> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    if (_revealed) return widget.revealed();
    return Semantics(
      container: true,
      excludeSemantics: true,
      button: true,
      label: 'Показать спойлер',
      onTap: () => setState(() => _revealed = true),
      child: Tooltip(
        message: 'Показать спойлер',
        excludeFromSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: () => setState(() => _revealed = true),
            borderRadius: BorderRadius.circular(4),
            child: ExcludeSemantics(
              child: SelectionContainer.disabled(
                child: CustomPaint(
                  foregroundPainter: _SpoilerDust(widget.accent),
                  child: Text(
                    widget.node.plainText(),
                    style: widget.style.copyWith(
                      color: Colors.transparent,
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpoilerDust extends CustomPainter {
  final Color color;
  const _SpoilerDust(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final area = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(4),
    );
    canvas.save();
    canvas.clipRRect(area);
    canvas.drawRRect(area, Paint()..color = color.withValues(alpha: 0.08));
    final random = math.Random(42);
    final paint = Paint();
    for (var i = 0; i < size.width * size.height / 12; i++) {
      paint.color = color.withValues(alpha: 0.2 + random.nextDouble() * 0.45);
      canvas.drawCircle(
        Offset(
          random.nextDouble() * size.width,
          random.nextDouble() * size.height,
        ),
        0.5 + random.nextDouble() * 0.7,
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SpoilerDust oldDelegate) => oldDelegate.color != color;
}
