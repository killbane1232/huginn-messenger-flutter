use crate::{
    client::{field, list, Snapshot},
    Attachment, Bubble, Choice, Row,
};
use chrono::{DateTime, Local};
use huginn_core::SAVED_MESSAGES;
use serde_json::Value;
use slint::{Image, Model, ModelRc, Rgb8Pixel, SharedPixelBuffer, VecModel};
use std::rc::Rc;

pub fn model<T: 'static + Clone>(entries: impl IntoIterator<Item = T>) -> ModelRc<T> {
    let rows = entries.into_iter().collect::<Vec<_>>();
    if rows.is_empty() {
        return ModelRc::default();
    }
    Rc::new(VecModel::from(rows)).into()
}
pub fn choice(key: &str, title: &str) -> Choice {
    Choice {
        key: key.into(),
        title: title.into(),
        ..Default::default()
    }
}
fn stamp(msg: &Value, full: bool) -> String {
    let Ok(t) = DateTime::parse_from_rfc3339(field(msg, "timestamp")) else {
        return String::new();
    };
    let local = t.with_timezone(&Local);
    let fmt = if local.date_naive() == Local::now().date_naive() {
        "%H:%M"
    } else if full {
        "%d.%m.%y %H:%M"
    } else {
        "%d.%m"
    };
    local.format(fmt).to_string()
}
fn body(msg: &Value) -> String {
    if msg["group_invitation"].is_object() {
        let name = field(&msg["group_invitation"], "name");
        return match field(&msg["group_invitation"], "status") {
            "pending" => name.to_string(),
            "accepted" => format!("Вступление в «{name}»"),
            "declined" => format!("Отклонено · {name}"),
            _ => format!("Приглашение · {name}"),
        };
    }
    let text = field(msg, "text");
    if text.starts_with("__group_invite__:") {
        return "Приглашение в группу".into();
    }
    text.to_owned()
}

/// Build previews once per snapshot, shared by contacts, search and folder views.
pub fn inbox(v: &Snapshot) -> Vec<Row> {
    let names: std::collections::HashMap<_, _> = list(&v.chats)
        .iter()
        .map(|r| (field(r, "chat_id"), field(r, "name")))
        .collect();
    let mut rows: Vec<_> = list(&v.chats)
        .iter()
        .map(|row| {
            let key = field(row, "chat_id");
            let title = field(row, "name");
            let group = row["kind"] == "group";
            let last = &row["last_message"];
            let unread = row["unread"].as_u64().unwrap_or_default();
            let mut note = preview(&body(last));
            if note.is_empty() {
                note = match list(&last["files"]).first() {
                    Some(f) => field(f, "filename"),
                    None if key == SAVED_MESSAGES => "Заметки и файлы для себя",
                    _ => "Сообщений пока нет",
                }
                .into();
            }
            if group && !last.is_null() {
                let author = field(last, "author_key");
                let name = if !author.is_empty() && author == field(&v.me, "peer_key") {
                    "Вы"
                } else {
                    names
                        .get(author)
                        .copied()
                        .unwrap_or_else(|| field(last, "from"))
                };
                if !name.is_empty() {
                    note = format!("{name}: {note}");
                }
            }
            let badge = if unread == 0 {
                String::new()
            } else {
                unread.to_string()
            };
            let glyph = if key == SAVED_MESSAGES {
                "★".into()
            } else if group {
                "#".into()
            } else {
                title
                    .chars()
                    .next()
                    .unwrap_or('?')
                    .to_uppercase()
                    .collect::<String>()
            };
            Row {
                key: key.into(),
                title: title.into(),
                note: note.into(),
                time: if group {
                    stamp(last, false).into()
                } else {
                    Default::default()
                },
                badge: badge.into(),
                glyph: glyph.into(),
                group,
                online: row["online"] == true && v.status["connected"] == true,
                ..Default::default()
            }
        })
        .collect();
    // Stable ordering retains recency within each section.
    rows.sort_by_key(|r| {
        if r.key == SAVED_MESSAGES {
            0
        } else if r.group {
            1
        } else {
            2
        }
    });
    rows
}

pub fn chats(
    inbox: &[Row],
    folders: &[crate::settings::Folder],
    search: &str,
    filter: &str,
    manage: Option<&str>,
) -> Vec<Row> {
    let needle = search.trim().to_lowercase();
    let folder = manage
        .or_else(|| filter.strip_prefix("custom:"))
        .and_then(|name| folders.iter().find(|f| f.name == name));
    let mut rows: Vec<_> = inbox
        .iter()
        .filter_map(|row| {
            let unread = !row.badge.is_empty();
            let member = folder.is_some_and(|f| f.contains(&row.key, row.group, unread));
            if manage.is_some() {
                let mut row = row.clone();
                row.badge = if member { "✓" } else { "" }.into();
                return Some(row);
            }
            let include = match filter {
                "unread" => unread,
                "group" => row.group,
                "personal" => !row.group,
                s if s.starts_with("custom:") => member,
                _ => true,
            };
            (include
                && (needle.is_empty()
                    || row.title.to_lowercase().contains(&needle)
                    || row.key.to_lowercase().contains(&needle)))
            .then(|| row.clone())
        })
        .collect();
    let mut sections = 0;
    for (group, title) in [(true, "Группы"), (false, "Пиры")] {
        let mut section = rows
            .iter_mut()
            .filter(|r| r.key != SAVED_MESSAGES && r.group == group);
        if let Some(first) = section.next() {
            first.header = title.into();
            sections += 1;
            first.sections = sections;
            let mut count = 1;
            for row in section {
                row.sections = sections;
                count += 1;
            }
            first.count = count.to_string().into();
        }
    }
    rows
}

#[path = "formatted.rs"]
mod formatted;
pub(crate) use formatted::{edit_text, forward_text, message_preview, preview, reply_text};

fn clock_and_date(m: &Value) -> (String, String) {
    use chrono::Datelike;
    let Ok(t) = DateTime::parse_from_rfc3339(field(m, "timestamp")) else {
        return Default::default();
    };
    let local = t.with_timezone(&Local);
    let month = [
        "января",
        "февраля",
        "марта",
        "апреля",
        "мая",
        "июня",
        "июля",
        "августа",
        "сентября",
        "октября",
        "ноября",
        "декабря",
    ][local.month0() as usize];
    let mut date = format!("{} {month}", local.day());
    if local.year() != Local::now().year() {
        date.push_str(&format!(" {}", local.year()));
    }
    (local.format("%H:%M").to_string(), date)
}

/// Keep Slint's delegates and formatted text alive across sends and delivery updates.
/// A page change resets the vector so it also releases any oversized allocation.
pub fn update_messages(
    rows: &VecModel<Bubble>,
    previous: &Snapshot,
    next: &Snapshot,
    refresh_dates: bool,
) {
    let old = &previous.items;
    let new = &next.items;
    let slide = old.len() == new.len() && old.len() > 1 && old[1]["msg_id"] == new[0]["msg_id"];
    let retained = &old[usize::from(slide)..];
    let same_chat = previous.active == next.active
        && previous.catalog.active == next.catalog.active
        && previous.me["peer_key"] == next.me["peer_key"];
    // Delivery receipts, edits and prepending older history can rebuild bubbles.
    // Preserve loaded thumbnails, requests and heights for unchanged attachments.
    let mut attachments = std::collections::HashMap::new();
    if same_chat {
        for (i, m) in old
            .iter()
            .enumerate()
            .filter(|(_, m)| m["files"].is_array())
        {
            if let Some(row) = rows.row_data(i) {
                attachments.insert(field(m, "msg_id"), (m, row.files));
            }
        }
    }
    let render = |m: &Value| {
        let mut row = bubble(m, next);
        if let Some((prior, files)) = attachments.get(field(m, "msg_id")) {
            if prior["author_key"] == m["author_key"] && prior["files"] == m["files"] {
                row.files = files.clone();
            }
        }
        row
    };
    if refresh_dates
        || !same_chat
        || new.len() < old.len()
        || retained
            .iter()
            .zip(new)
            .any(|(a, b)| a["msg_id"] != b["msg_id"])
    {
        rows.set_vec(new.iter().map(render).collect::<Vec<_>>());
        return;
    }
    if slide {
        rows.remove(0);
    }
    for (i, (a, b)) in retained.iter().zip(new).enumerate() {
        // Quotes can change when a different row is edited or leaves the window.
        if a != b || b["reply_parameters"]["message_id"].is_string() {
            rows.set_row_data(i, render(b));
        }
    }
    if new.len() > retained.len() {
        rows.extend(new[retained.len()..].iter().map(render));
    }
}

pub fn bubble(m: &Value, v: &Snapshot) -> Bubble {
    let mine = (m["author_key"].is_string() && m["author_key"] == v.me["peer_key"])
        || m["chat_id"] == SAVED_MESSAGES;
    let expired = mine && m["delivery_status"] == "expired_unconfirmed";
    let failed = expired || (mine && !field(m, "send_error").is_empty());
    let (time, date) = clock_and_date(m);
    let (icon, status) = match field(m, "delivery_status") {
        "expired_unconfirmed" if mine => (
            "\u{f7e4}",
            "Срок отправки истёк без подтверждения. Возможно, сообщение уже получено.",
        ),
        _ if failed => ("\u{e238}", "Не отправлено"),
        "queued" if mine => ("\u{e556}", "В очереди"),
        "registered" if mine => ("\u{e1f6}", "Зарегистрировано в каталоге"),
        "placed" if mine => ("\u{ef5f}", "Копия размещена"),
        _ => ("", ""),
    };
    let raw = body(m);
    let parsed = formatted::parse(&raw);
    let (author, quote) = if let Some((name, quote)) = parsed.reply {
        (name, preview(quote))
    } else if let Some(key) = m["reply_parameters"]["message_id"].as_str() {
        v.items
            .iter()
            .find(|m| m["msg_id"] == key)
            .map(|orig| (field(orig, "from"), message_preview(orig)))
            .unwrap_or_else(|| ("Ответ", "Исходное сообщение".into()))
    } else {
        ("", String::new())
    };
    let files = model(list(&m["files"]).iter().map(|f| Attachment {
        key: field(f, "file_id").into(),
        title: field(f, "filename").into(),
        can_preview: crate::thumbnail::eligible(f),
        ..Default::default()
    }));
    let buttons = model(
        list(&m["reply_markup"]["inline_keyboard"])
            .iter()
            .enumerate()
            .map(|(i, row)| {
                model(
                    list(row)
                        .iter()
                        .enumerate()
                        .map(move |(j, button)| choice(&format!("{i},{j}"), field(button, "text"))),
                )
            }),
    );
    let spoiler = parsed.body.matches("||").count() >= 2;
    let styled = formatted::display(parsed.body, false);
    let masked = if spoiler {
        formatted::display(parsed.body, true)
    } else {
        styled.clone()
    };
    Bubble {
        key: field(m, "msg_id").into(),
        author: field(m, "from").into(),
        stamp: time.into(),
        day: date.into(),
        icon: icon.into(),
        status: status.into(),
        edited: m["edited_at"].is_string(),
        body: parsed.body.into(),
        forwarded: parsed.forwarded.unwrap_or_default().into(),
        spoiler,
        styled,
        masked,
        mine,
        failed,
        expired,
        quote_author: author.into(),
        quote: quote.into(),
        files,
        buttons,
        editable: mine && m["group_invitation"].is_null(),
        invitation: m["group_invitation"]["status"] == "pending",
        revision: m["revision"]
            .as_i64()
            .unwrap_or_default()
            .to_string()
            .into(),
        version: field(m, "revision_id").into(),
    }
}

/// Update only the file delegates. Progress does not change message text,
/// scroll position or selection. Keep the filename from the actual message.
pub fn update_files(rows: &VecModel<Bubble>, data: &Value, messages: &[Value]) -> bool {
    let mut index = None;
    let mut active = false;
    for (bubble, message) in rows.iter().zip(messages) {
        for (i, mut file) in bubble.files.iter().enumerate() {
            let downloads = index.get_or_insert_with(|| {
                list(data)
                    .iter()
                    .map(|d| (field(d, "file_id"), d))
                    .collect::<std::collections::HashMap<_, _>>()
            });
            let entry = downloads.get(file.key.as_str());
            let status = entry.map(|d| download_row(d)).unwrap_or_default();
            active |= status.badge == "downloading";
            if file.badge != status.badge || file.count != status.count {
                file.badge = status.badge;
                file.count = status.count;
                let meta = &message["files"][i];
                file.can_preview = crate::thumbnail::available(message, meta, entry.copied());
                if !file.can_preview {
                    file.pending = Default::default();
                    file.preview = Default::default();
                    file.aspect = 0.;
                }
                bubble.files.set_row_data(i, file);
            }
        }
    }
    active
}

pub fn downloads(data: &Value) -> ModelRc<Row> {
    // Files not requested yet belong in their messages, not the transfer queue.
    let mut files: Vec<_> = list(data)
        .iter()
        .filter(|file| file["status"] != "available")
        .collect();
    // Active transfers stay first. The view can pause its timer as soon
    // as all remaining entries are ready, stopped or expired.
    files.sort_by_key(|file| file["status"] != "downloading");
    model(files.into_iter().map(download_row))
}

pub fn download_row(file: &Value) -> Row {
    let status = field(file, "status");
    let received = file["received_chunks"].as_u64().unwrap_or_default();
    let total = file["total_chunks"].as_u64().unwrap_or_default();
    let percent = received
        .saturating_mul(100)
        .checked_div(total)
        .unwrap_or_default()
        .min(100);
    let note = match status {
        "available" => "Файл ещё не скачан".to_owned(),
        "ready" | "completed" => "Готово к сохранению".to_owned(),
        "cancelled" => format!("Отменено · {received} / {total}"),
        "stopped" => format!("Остановлено · {received} / {total}"),
        "expired" => "Срок загрузки истёк".to_owned(),
        "verifying" => "Проверка файла…".to_owned(),
        "unavailable" => "Файл недоступен на этом устройстве".to_owned(),
        "failed" => "Не удалось загрузить файл".to_owned(),
        "downloading" if percent == 100 => "100% · Завершение…".to_owned(),
        "downloading" => format!("{percent}% · {received} / {total} частей"),
        _ => "Нет данных о загрузке".to_owned(),
    };
    let key = field(file, "file_id");
    let title = field(file, "filename");
    Row {
        key: key.into(),
        title: if title.trim().is_empty() { key } else { title }.into(),
        note: note.into(),
        badge: status.into(),
        count: percent.to_string().into(),
        ..Default::default()
    }
}

pub fn qr(text: &str) -> Image {
    let Ok(qr) = qrcode::QrCode::new(text) else {
        return Image::default();
    };
    let w = qr.width();
    let scale = 6;
    let side = (w + 8) * scale;
    let mut pixels = SharedPixelBuffer::<Rgb8Pixel>::new(side as u32, side as u32);
    for (i, p) in pixels.make_mut_slice().iter_mut().enumerate() {
        let (x, y) = (i % side / scale, i / side / scale);
        let black = (4..w + 4).contains(&x)
            && (4..w + 4).contains(&y)
            && qr[(x - 4, y - 4)] == qrcode::Color::Dark;
        let v = if black { 0 } else { 255 };
        *p = Rgb8Pixel::new(v, v, v);
    }
    Image::from_rgb8(pixels)
}
