//! Shared message envelopes used by the original client. Preserve user text
//! verbatim for editing and copying. Only the rendered body is styled.
use super::{body, field, list, Value};
use slint::StyledText;

pub(super) struct Message<'a> {
    pub body: &'a str,
    pub reply: Option<(&'a str, &'a str)>,
    pub forwarded: Option<&'a str>,
}

pub(super) fn parse(text: &str) -> Message<'_> {
    if let Some((header, body)) = text.split_once("\n\n") {
        if let Some((name, quote)) = header
            .strip_prefix("> ↩ ")
            .and_then(|s| s.split_once("\n> "))
        {
            if !name.is_empty() && !name.contains('\n') {
                return Message {
                    body,
                    reply: Some((name, quote)),
                    forwarded: None,
                };
            }
        }
        if let Some(from) = header
            .strip_prefix("> ↪ Forwarded from ")
            .filter(|s| !s.is_empty() && !s.contains('\n'))
        {
            return Message {
                body,
                reply: None,
                forwarded: Some(from),
            };
        }
    }
    Message {
        body: text,
        reply: None,
        forwarded: None,
    }
}

fn single_line(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

pub(crate) fn reply_text(author: &str, quote: &str, text: &str) -> String {
    format!(
        "> ↩ {}\n> {}\n\n{text}",
        single_line(author),
        preview(quote)
    )
}
pub(crate) fn forward_text(author: &str, text: &str) -> String {
    let source = parse(text);
    format!(
        "> ↪ Forwarded from {}\n\n{}",
        single_line(source.forwarded.unwrap_or(author)),
        source.body
    )
}
pub(crate) fn edit_text(original: &str, text: &str) -> String {
    let len = original.len() - parse(original).body.len();
    format!("{}{text}", &original[..len])
}

pub(crate) fn message_preview(msg: &Value) -> String {
    let text = preview(&body(msg));
    if text.is_empty() {
        if let Some(f) = list(&msg["files"]).first() {
            return match field(f, "filename") {
                "" => "[Файл]".into(),
                name => format!("[Файл: {name}]"),
            };
        }
    }
    text
}

pub(crate) fn preview(text: &str) -> String {
    let masked = inline(parse(text.trim()).body, true, true);
    let line = single_line(masked.trim().lines().next().unwrap_or_default());
    if line.chars().count() > 50 {
        line.chars().take(49).chain(['…']).collect()
    } else {
        line
    }
}

// Convert the chat-specific delimiters to Slint's Markdown subset. Never
// accept arbitrary HTML styling in messages. Keep code spans opaque.
fn inline(mut text: &str, mask: bool, plain: bool) -> String {
    let mut result = String::with_capacity(text.len());
    while !text.is_empty() {
        if let Some(rest) = text.strip_prefix('\\') {
            if let Some(ch) = rest.chars().next().filter(|c| c.is_ascii_punctuation()) {
                if !plain {
                    result.push('\\');
                }
                result.push(ch);
                text = &rest[ch.len_utf8()..];
                continue;
            }
        }
        if text.starts_with('`') {
            let count = text.bytes().take_while(|c| *c == b'`').count();
            let marker = &text[..count];
            if let Some((code, rest)) = text[count..].split_once(marker) {
                if plain {
                    result.push_str(code);
                } else {
                    result.push('`');
                    result.push_str(code.trim_matches('\n'));
                    result.push('`');
                }
                text = rest;
                continue;
            }
            result.push_str(marker);
            text = &text[count..];
            continue;
        }
        if let Some((inner, rest)) = text.strip_prefix("||").and_then(|s| s.split_once("||")) {
            if mask {
                result.push_str("[Спойлер]")
            } else {
                result.push_str(inner)
            }
            text = rest;
            continue;
        }
        if let Some((inner, rest)) = text.strip_prefix("__").and_then(|s| s.split_once("__")) {
            if !plain {
                result.push('*');
            }
            result.push_str(&inline(inner, mask, plain));
            if !plain {
                result.push('*');
            }
            text = rest;
            continue;
        }
        if plain && (text.starts_with("**") || text.starts_with("~~")) {
            text = &text[2..];
            continue;
        }
        if text.starts_with("<u>") || text.starts_with("</u>") {
            let n = if text.starts_with("<u>") { 3 } else { 4 };
            if !plain {
                result.push_str(&text[..n]);
            }
            text = &text[n..];
            continue;
        }
        if !plain
            && (result.is_empty() || result.ends_with(char::is_whitespace))
            && ["https://", "http://", "huginn://peer/"]
                .iter()
                .any(|prefix| text.starts_with(prefix))
        {
            let url = text
                .split(|c: char| c.is_whitespace() || c == '<' || c == '>')
                .next()
                .unwrap_or_default()
                .trim_end_matches(['.', ',', '!', ')', ']', ':', ';']);
            result.push('<');
            result.push_str(url);
            result.push('>');
            text = &text[url.len()..];
            continue;
        }
        let ch = text.chars().next().unwrap();
        if !plain && ch == '<' {
            result.push('\\');
        }
        result.push(ch);
        text = &text[ch.len_utf8()..];
    }
    result
}

pub(super) fn display(text: &str, mask: bool) -> StyledText {
    let input = inline(text, mask, false);
    let markdown = input
        .lines()
        .map(|line| {
            if let Some(quote) = line.strip_prefix('>') {
                format!("│ {quote}")
            } else if let Some(title) = line
                .trim_start_matches('#')
                .strip_prefix(' ')
                .filter(|_| line.starts_with('#'))
            {
                format!("**{title}**")
            } else {
                line.to_string()
            }
        })
        .collect::<Vec<_>>()
        .join("\n");
    StyledText::from_markdown(&markdown)
        .unwrap_or_else(|_| StyledText::from_plain_text(&inline(text, mask, true)))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn compatible_quotes_forwards_and_edits() {
        let quoted = reply_text("Ира", "Первая\nВторая", "Ответ");
        assert_eq!(quoted, "> ↩ Ира\n> Первая\n\nОтвет");
        let edited = edit_text(&quoted, "Правка");
        assert_eq!(parse(&edited).reply, Some(("Ира", "Первая")));
        assert_eq!(parse(&edited).body, "Правка");
        assert_eq!(
            forward_text("Боб", &edited),
            "> ↪ Forwarded from Боб\n\nПравка"
        );
        let forwarded = forward_text("Боб", &edited);
        assert_eq!(forward_text("Другой", &forwarded), forwarded);
        assert_eq!(preview(&edited), "Правка");
        assert_eq!(parse("> ↩ имя\n\nслово").body, "> ↩ имя\n\nслово");
    }

    #[test]
    fn compact_preview_hides_spoilers() {
        assert_eq!(preview(" \n**Имя**   ||секрет||\nЕщё"), "Имя [Спойлер]");
        assert_eq!(preview(&"😀".repeat(51)), format!("{}…", "😀".repeat(49)));
        assert_eq!(preview("`||code||`"), "||code||");
        assert_eq!(preview("__текст ||скрытый||__"), "текст [Спойлер]");
        assert_eq!(
            inline("Чат huginn://peer/abcd!", false, false),
            "Чат <huginn://peer/abcd>!"
        );
        assert_eq!(
            inline("__italic__ <b>текст</b>", false, false),
            "*italic* \\<b>текст\\</b>"
        );
    }
}
