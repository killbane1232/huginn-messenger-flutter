//! The viewer reads history independently of the chat's scroll and read cursor.
use crate::{
    client::{field, list},
    thumbnail::{self, Request},
    App, Photo,
};
use huginn_core::Core;
use serde_json::Value;
use slint::{Image, Rgba8Pixel, SharedPixelBuffer};
use std::collections::HashMap;

// Keep only identifiers. Pages are fetched on demand by the image worker.
#[derive(Debug, Default)]
pub struct Index {
    entries: Vec<(String, String)>,
    cursor: Option<Value>,
    exhausted: bool,
}

impl Index {
    fn older(&mut self, core: &Core, chat: &str) -> Option<()> {
        if self.exhausted {
            return None;
        }
        let page = core.history(chat, 128, self.cursor.as_ref()).ok()?;
        // History is newest first. Reverse the attachments within each
        // message too, so advancing visits them in their original order.
        for message in list(&page["messages"]) {
            for file in list(&message["files"]).iter().rev() {
                if thumbnail::eligible(file) {
                    self.entries.push((
                        field(message, "msg_id").into(),
                        field(file, "file_id").into(),
                    ));
                }
            }
        }
        self.cursor = page["next_cursor"].as_str().map(Value::from);
        self.exhausted = self.cursor.is_none();
        Some(())
    }

    fn locate(&mut self, core: &Core, chat: &str, message: &str, file: &str) -> Option<usize> {
        let mut start = 0;
        loop {
            if let Some(i) = self.entries[start..]
                .iter()
                .position(|(m, f)| m == message && f == file)
            {
                return Some(start + i);
            }
            start = self.entries.len();
            self.older(core, chat)?;
        }
    }
}

#[derive(Debug)]
pub struct Step {
    ticket: String,
    chat: String,
    message: String,
    file: String,
    title: String,
    next: bool,
    index: Index,
}

impl Step {
    pub fn new(photo: &Photo, chat: String, index: Index) -> Self {
        Self {
            ticket: photo.ticket.to_string(),
            chat,
            message: photo.message.to_string(),
            file: photo.file.to_string(),
            title: String::new(),
            next: photo.step > 0,
            index,
        }
    }

    pub fn load(&mut self, core: &Core) -> Option<SharedPixelBuffer<Rgba8Pixel>> {
        let mut i = self
            .index
            .locate(core, &self.chat, &self.message, &self.file)?;
        let records = core.file_downloads().ok()?;
        let downloads: HashMap<_, _> = list(&records)
            .iter()
            .map(|d| (field(d, "file_id"), d))
            .collect();
        loop {
            i = if self.next { i.checked_sub(1)? } else { i + 1 };
            while i >= self.index.entries.len() {
                self.index.older(core, &self.chat)?;
            }
            let (message, file) = &self.index.entries[i];
            let item = core.message(message).ok()?;
            if item["chat_id"] != self.chat
                || item["hidden"] == true
                || !item["callback_query"].is_null()
            {
                continue;
            }
            let Some(meta) = list(&item["files"]).iter().find(|f| f["file_id"] == *file) else {
                continue;
            };
            if !thumbnail::available(&item, meta, downloads.get(file.as_str()).copied()) {
                continue;
            }
            let request = Request::new(self.ticket.clone(), message.clone(), meta).fullscreen();
            // Corrupt, expired or missing files do not break navigation.
            if let Some(pixels) = request.load(core) {
                self.message.clone_from(message);
                self.file.clone_from(file);
                self.title = field(meta, "filename").into();
                return Some(pixels);
            }
        }
    }
}

impl App {
    pub(super) fn step_photo(&mut self, next: bool) {
        if self.ui.get_page() != "photo" || self.ui.get_update_open() || self.ui.get_update_prompt()
        {
            return;
        }
        let mut photo = self.ui.get_photo();
        let direction = if next { 1 } else { -1 };
        if photo.step == 0 {
            photo.step = direction;
            photo.ticket = uuid::Uuid::new_v4().to_string().into();
        } else {
            photo.queued = photo.queued.saturating_add(direction);
        }
        self.ui.set_photo(photo);
        self.load_next_preview();
    }

    pub(super) fn finish_slide(&self, step: Step, pixels: Option<SharedPixelBuffer<Rgba8Pixel>>) {
        let mut photo = self.ui.get_photo();
        if photo.ticket != step.ticket || step.chat != self.view.active {
            return;
        }
        self.gallery.set(step.index);
        if let Some(pixels) = pixels {
            photo.previous = photo.source;
            photo.source = Image::from_rgba8(pixels);
            photo.position += photo.step;
            photo.message = step.message.into();
            photo.file = step.file.into();
            photo.title = step.title.into();
        }
        photo.step = photo.queued.signum();
        photo.queued -= photo.step;
        photo.ticket = if photo.step == 0 {
            Default::default()
        } else {
            uuid::Uuid::new_v4().to_string().into()
        };
        self.ui.set_photo(photo);
    }
}
