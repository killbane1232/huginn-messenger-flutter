slint::slint! {
    #[edition = "1.19"]
    export {MainWindow, Row, Choice, Bubble, Attachment, Photo, UpdateInfo} from "main.slint";
}
#[cfg(target_os = "android")]
mod android;
mod client;
mod directory;
mod drafts;
mod gallery;
use drafts::{Batch, Draft};
#[cfg(target_os = "ios")]
mod ios;
#[cfg(any(
    test,
    target_os = "android",
    target_os = "ios",
    target_os = "macos",
    target_os = "linux"
))]
mod migration;
mod model;
mod platform;
mod profiles;
#[cfg(any(target_os = "android", test))]
mod qr_android;
mod settings;
mod storage;
mod thumbnail;
mod update_service;
mod updates;
#[cfg(any(target_os = "android", target_os = "macos", target_os = "linux"))]
use updates::open_updates;

use anyhow::{ensure, Context, Result};
use client::{field, list, Command, Snapshot};
use model::{choice, model};
use settings::Connection;
use slint::{ComponentHandle, Model, SharedString};
use std::cell::RefCell;
use std::collections::HashMap;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::mpsc::Sender;

struct App {
    ui: MainWindow,
    tx: Sender<Command>,
    view: Snapshot,
    inbox: Vec<Row>,
    visible_chats: Rc<slint::VecModel<Row>>,
    timeline: Rc<slint::VecModel<Bubble>>,
    preview_busy: bool,
    gallery: std::cell::Cell<gallery::Index>,
    calendar: Option<(chrono::NaiveDate, chrono::FixedOffset)>,
    root: PathBuf,
    drafts: HashMap<(String, String), Draft>,
    files: Vec<PathBuf>,
    batch: Option<Batch>,
    editing: Option<Bubble>,
    picker: Option<((String, String), SharedString, bool)>,
    foreground: bool,
    focused: bool,
    updates: updates::Monitor,
}

impl App {
    fn new(ui: MainWindow, tx: Sender<Command>, root: PathBuf) -> Self {
        let visible_chats = Rc::new(slint::VecModel::default());
        ui.set_chats(visible_chats.clone().into());
        let timeline = Rc::new(slint::VecModel::default());
        ui.set_messages(timeline.clone().into());
        ui.set_cache_history(cfg!(target_os = "macos"));
        ui.set_filter("all".into());
        ui.set_android(cfg!(target_os = "android"));
        ui.set_auto(!cfg!(target_os = "ios"));
        ui.set_ios(cfg!(target_os = "ios"));
        ui.set_busy(true);
        let updates = updates::Monitor::new(&ui, &root);
        Self {
            ui,
            tx,
            root,
            view: Snapshot::default(),
            inbox: Vec::new(),
            visible_chats,
            timeline,
            preview_busy: false,
            gallery: Default::default(),
            calendar: None,
            drafts: HashMap::new(),
            files: Vec::new(),
            batch: None,
            editing: None,
            picker: None,
            foreground: true,
            focused: false,
            updates,
        }
    }
    fn focus(&mut self) {
        self.ui.set_downloads_foreground(self.foreground);
        let now = self.foreground
            && self.ui.get_page() == "chat"
            && self.ui.get_at_end()
            && !self.ui.get_update_open()
            && !self.ui.get_update_prompt();
        if self.focused != now {
            self.focused = now;
            let _ = self.tx.send(Command::Focus(now));
        }
    }
    fn page(&self, name: &str) {
        if self.ui.get_page() == "photo" && name != "photo" {
            self.ui.set_photo(Photo::default());
            self.gallery.take();
        }
        self.ui.set_discarding(false);
        self.ui.set_input("".into());
        self.ui.set_deleting(false);
        self.ui.set_notice("".into());
        self.ui.set_page(name.into());
    }
    fn display_error(&self, error: anyhow::Error) {
        self.ui.set_notice(format!("{error:#}").into());
    }
    fn submit(&self, cmd: Command) -> Result<()> {
        self.tx
            .send(cmd)
            .map_err(|_| anyhow::anyhow!("Служба остановлена"))?;
        self.ui.set_busy(true);
        Ok(())
    }
    fn input_connection(&self) -> Result<Connection> {
        let u = &self.ui;
        Connection::from_input(
            &u.get_destination(),
            &u.get_host(),
            &u.get_port(),
            u.get_auto(),
        )
    }
    fn set_connection(&self, c: &Connection) {
        self.ui.set_destination(c.destination.as_str().into());
        self.ui.set_host(c.host.as_str().into());
        self.ui.set_port(c.port.to_string().into());
        self.ui.set_auto(c.auto());
    }
    fn chats(&self) {
        let u = &self.ui;
        let folder = u.get_folder();
        u.set_automatic_folder(
            u.get_page() == "folder"
                && self
                    .view
                    .prefs
                    .folders
                    .iter()
                    .any(|f| f.name == folder.as_str() && !f.custom()),
        );
        let query = u.get_query();
        let link = settings::parse_peer(&query)
            .ok()
            .filter(|_| u.get_page() == "chats");
        u.set_link_target(
            link.as_deref()
                .and_then(|s| s.split_once(':'))
                .map(|(login, _)| login)
                .unwrap_or_default()
                .into(),
        );
        let rows = model::chats(
            &self.inbox,
            &self.view.prefs.folders,
            &query,
            &u.get_filter(),
            (u.get_page() == "folder").then_some(folder.as_str()),
        );
        if self.visible_chats.row_count() != rows.len() {
            self.visible_chats.set_vec(rows);
        } else {
            // Preserve the model and avoid invalidating delegates for an unchanged view.
            for (i, row) in rows.into_iter().enumerate() {
                if self.visible_chats.row_data(i).as_ref() != Some(&row) {
                    self.visible_chats.set_row_data(i, row);
                }
            }
        }
    }
    fn context_folders(&self) {
        let row = self.ui.get_context_row();
        self.ui.set_context_folders(model(
            self.view
                .prefs
                .folders
                .iter()
                .filter(|f| f.custom())
                .map(|f| {
                    let title = if f.chat_ids.iter().any(|id| id.as_str() == row.key.as_str()) {
                        format!("✓  {}", f.name)
                    } else {
                        f.name.clone()
                    };
                    choice(&f.name, &title)
                }),
        ));
    }
    fn stickers(&self) {
        let u = &self.ui;
        let packs = self.view.prefs.packs();
        let current = u.get_category();
        u.set_categories(model(packs.iter().map(|p| choice(&p.name, &p.name))));
        let selected = packs
            .iter()
            .find(|p| p.name == current.as_str())
            .or_else(|| packs.first());
        u.set_category(selected.map(|p| p.name.as_str()).unwrap_or_default().into());
        u.set_stickers(model(
            selected
                .into_iter()
                .flat_map(|p| p.stickers.iter())
                .enumerate()
                .map(|(i, text)| choice(&i.to_string(), text)),
        ));
    }
    fn back(&mut self) -> Result<()> {
        if self.close_updates() {
            return Ok(());
        }
        if self.ui.get_page() == "photo" {
            self.page("chat");
            self.focus();
            return Ok(());
        }
        let u = &self.ui;
        if u.get_busy() {
            return Ok(());
        }
        if u.get_discarding() {
            u.set_discarding(false);
            return Ok(());
        }
        if u.get_context_menu() {
            if u.get_context_action().is_empty() {
                u.set_context_menu(false);
            } else {
                u.set_context_action("".into());
                u.set_notice("".into());
            }
            u.set_input("".into());
            return Ok(());
        }
        if u.get_deleting() {
            u.set_deleting(false);
            return Ok(());
        }
        match u.get_page().as_str() {
            "chats" if !u.get_query().is_empty() => {
                u.set_query("".into());
                self.chats();
            }
            "storage" => self.page("settings"),
            "settings" if !u.get_wide_settings() && u.get_settings_section() >= 0 => {
                u.set_settings_section(-1);
                u.set_notice("".into());
            }
            "chat" => self.submit(Command::Open(String::new()))?,
            "stickers" if !u.get_sticker_action().is_empty() => {
                u.set_sticker_action("".into());
                u.set_sticker_edit("".into());
                u.set_notice("".into());
            }
            "stickers" if u.get_source_page() == "settings" => self.page("settings"),
            "manage" | "actions" | "stickers" | "attachment" => self.page("chat"),
            "forward" => self.page("actions"),
            "nodes" => self.page("network"),
            "pairing" => {
                if !u.get_code().is_empty() {
                    self.submit(Command::Action(
                        "close-offer".into(),
                        String::new(),
                        String::new(),
                    ))?;
                }
                u.set_code("".into());
                u.set_offer_qr(slint::Image::default());
                self.page("settings");
            }
            "folder" => {
                self.page("folders");
                self.chats();
            }
            "restore" => self.page("welcome"),
            "network" if u.get_onboarding() && u.get_source_page() == "restore" => {
                self.page("restore");
            }
            "network" if u.get_onboarding() => self.page("welcome"),
            "network" | "downloads" | "share" | "folders" => {
                self.page(match u.get_source_page().as_str() {
                    "settings" => "settings",
                    "new" => "new",
                    "chat" if !u.get_active().is_empty() => "chat",
                    _ => "chats",
                });
                self.chats();
            }
            "new" | "settings" | "invitations" => self.page("chats"),
            "chats" | "welcome" | "failed" => platform::background(),
            _ => {}
        }
        Ok(())
    }
    fn event(&mut self, kind: &str, a: String, b: String) -> Result<()> {
        if matches!(kind, "preview" | "release-preview") {
            self.preview(&a, &b, kind == "preview");
            return Ok(());
        }
        if kind.starts_with("update-") {
            self.update_action(kind);
            return Ok(());
        }
        let u = &self.ui;
        if kind == "downloads-poll" {
            if self.foreground
                && matches!(u.get_page().as_str(), "downloads" | "attachment" | "chat")
                && u.get_online()
                && !u.get_busy()
                && list(&self.view.downloads)
                    .iter()
                    .any(|r| r["status"] == "downloading")
            {
                let _ = self.tx.send(Command::Action(kind.into(), a, b));
            }
            return Ok(());
        }
        if kind == "stop-batch" {
            self.stop_batch();
            return Ok(());
        }
        if kind == "visibility" {
            if u.get_page() == "chat" && !self.files.is_empty() && self.batch.is_none() {
                self.show_files();
            }
            self.focus();
            self.present_update();
            return Ok(());
        }
        if kind == "step-folder" {
            let folders = u.get_folders();
            if let Some(i) = folders.iter().position(|f| f.key == u.get_filter()) {
                let next = if a == "next" {
                    i + 1
                } else {
                    i.saturating_sub(1)
                };
                if let Some(f) = folders.row_data(next) {
                    u.set_filter(f.key);
                    self.chats();
                }
            }
            return Ok(());
        }
        if kind == "filter" {
            u.set_filter(if settings::parse_peer(&u.get_query()).is_ok() {
                "all".into()
            } else {
                a.into()
            });
            self.chats();
            return Ok(());
        }
        if u.get_busy() {
            return Ok(());
        }
        u.set_notice("".into());
        let command = match kind {
            "step-photo" => {
                self.step_photo(a == "next");
                return Ok(());
            }
            "view-photo" => {
                self.open_photo(&a, &b);
                return Ok(());
            }
            "context" => {
                if let Some(row) = b
                    .parse()
                    .ok()
                    .and_then(|index| u.get_chats().row_data(index))
                    .filter(|row| row.key.as_str() == a)
                {
                    u.set_context_row(row);
                    u.set_input("".into());
                    u.set_context_action("".into());
                    self.context_folders();
                    u.set_context_menu(true);
                }
                return Ok(());
            }
            "create" => Command::Create(a),
            "reload" => Command::Boot,
            "connect" => Command::Connect(self.input_connection()?),
            "disconnect" => Command::Disconnect,
            "resolve" => Command::Resolve(a),
            "open" => Command::Open(a),
            "older" => Command::Older,
            "discard-draft" => {
                self.forget_draft(&u.get_active());
                self.restore();
                return Ok(());
            }
            "check-files" => {
                self.show_files();
                return Ok(());
            }
            "remove-file" => {
                let index = a.parse::<usize>()?;
                if index < self.files.len() {
                    self.files.remove(index);
                    self.show_files();
                }
                return Ok(());
            }
            "send" if !self.files.is_empty() => return self.begin_batch(),
            "send" | "send-sticker" => Command::Send {
                chat: u.get_active().into(),
                body: if kind == "send-sticker" {
                    a
                } else {
                    u.get_draft().into()
                },
                file: String::new(),
                sticker: kind == "send-sticker",
                reply: u.get_reply().into(),
                edit: u.get_editing().into(),
                revision: self
                    .editing
                    .as_ref()
                    .and_then(|m| m.revision.parse().ok())
                    .unwrap_or_default(),
                version: self
                    .editing
                    .as_ref()
                    .map(|m| m.version.to_string())
                    .unwrap_or_default(),
            },
            "export-settings" => {
                let file = self.root.join("huginn-connection.json");
                settings::save(&file, serde_json::to_vec_pretty(&self.input_connection()?)?)?;
                return platform::share(&file);
            }
            "nodes" => {
                let root = self.root.clone();
                u.set_busy(true);
                std::thread::spawn(move || {
                    let entries = directory::load(&root);
                    dispatch(move |app| {
                        app.ui.set_busy(false);
                        let entries = entries?;
                        app.ui.set_nodes(model(
                            entries
                                .into_iter()
                                .map(|node| choice(&node.host, &node.port.to_string())),
                        ));
                        app.page("nodes");
                        Ok(())
                    });
                });
                return Ok(());
            }
            "scan" => return platform::scan(),
            "import" | "pick" => return self.pick(kind == "import"),
            "copy" => {
                u.invoke_copy_value(a.into());
                u.set_notice("Скопировано".into());
                return Ok(());
            }
            "reply" => {
                if self.editing.is_some() {
                    self.restore();
                }
                let u = &self.ui;
                let msg = u.get_selected();
                u.set_reply(msg.key);
                u.set_reply_title(if msg.body.is_empty() {
                    msg.author
                } else {
                    model::preview(&msg.body).into()
                });
                self.page("chat");
                return Ok(());
            }
            "edit" => {
                self.save_draft();
                let u = &self.ui;
                let msg = u.get_selected();
                u.set_reply("".into());
                // Keep the editor caption independent of the context menu selection.
                u.set_reply_title(model::preview(&msg.body).into());
                self.show_files();
                u.set_editing(msg.key.clone());
                u.set_draft(msg.body.clone());
                self.editing = Some(msg);
                self.page("chat");
                return Ok(());
            }
            "cancel-edit" => {
                if self.editing.is_some() {
                    self.restore()
                } else {
                    u.set_reply("".into());
                    u.set_reply_title("".into());
                }
                return Ok(());
            }
            "sticker" => {
                u.set_source_page("chat".into());
                self.page("stickers");
                u.invoke_sticker_form("add".into(), -1, a.into());
                return Ok(());
            }
            op if op.starts_with("pack-") => Command::Sticker(settings::StickerChange {
                action: op.into(),
                source: if a.is_empty() {
                    u.get_category().into()
                } else {
                    a
                },
                index: u.get_sticker_index(),
                text: u.get_sticker_edit().into(),
                target: if u.get_sticker_create() {
                    u.get_sticker_new_name().into()
                } else {
                    u.get_sticker_target().into()
                },
                create: u.get_sticker_create()
                    && matches!(op, "pack-new" | "pack-add" | "pack-move" | "pack-merge"),
            }),
            "category" => {
                u.set_category(a.into());
                self.stickers();
                return Ok(());
            }
            "choose-forward" => {
                u.set_query("".into());
                u.set_filter("all".into());
                self.page("forward");
                self.chats();
                return Ok(());
            }
            "manage-folder" => {
                u.set_folder(a.into());
                self.page("folder");
                u.set_input(u.get_folder());
                self.chats();
                return Ok(());
            }
            _ => Command::Action(kind.to_owned(), a, b),
        };
        self.submit(command)
    }
    #[cfg(target_os = "android")]
    fn open_notification(&self) -> Result<()> {
        if self.ui.get_busy() || self.view.me.is_null() || self.ui.get_page() == "pairing" {
            return Ok(());
        }
        if let Some(route) = android::take_notification() {
            if let Some(chat) = list(&self.view.chats)
                .iter()
                .map(|row| field(row, "chat_id"))
                .find(|chat| self.view.catalog.notification_route(chat) == route)
            {
                self.submit(Command::Open(chat.to_owned()))?;
            }
        }
        Ok(())
    }
    fn refresh_attachment(&self, downloads: &serde_json::Value) {
        if self.ui.get_page() != "attachment" {
            return;
        }
        let mut current = self.ui.get_file_info();
        if current.badge == "downloading" {
            if let Some(row) = list(downloads)
                .iter()
                .find(|r| r["file_id"] == current.key.as_str())
            {
                let fresh = model::download_row(row);
                current.badge = fresh.badge;
                current.note = fresh.note;
                current.count = fresh.count;
                self.ui.set_file_info(current);
            }
        }
    }
    fn update(&mut self, snapshot: Option<Snapshot>, error: Option<String>) {
        if let Some(mut v) = snapshot {
            if let Some(result) = v.preview.take() {
                self.apply_preview(result);
                return;
            }
            if v.done == "downloads-poll" {
                // A background progress update must not release the busy state of
                // a newer command, jump the history or replace the active account.
                if matches!(
                    self.ui.get_page().as_str(),
                    "downloads" | "attachment" | "chat"
                ) && self.view.catalog.active == v.catalog.active
                {
                    if v.downloads.is_null() {
                        self.ui.set_downloads_foreground(false);
                        self.ui
                            .set_notice("Не удалось обновить загрузки. Нажмите «Обновить».".into());
                    } else if self.view.downloads != v.downloads {
                        self.refresh_attachment(&v.downloads);
                        self.ui.set_chat_downloading(model::update_files(
                            &self.timeline,
                            &v.downloads,
                            &self.view.items,
                        ));
                        self.ui.set_downloads(model::downloads(&v.downloads));
                        self.view.downloads = v.downloads;
                    }
                }
                return;
            }
            if !v.done.is_empty() {
                self.ui.set_busy(false)
            }
            let initial = self.ui.get_page() == "loading";
            let changed = v.active != self.view.active;
            let switched = v.catalog.active != self.view.catalog.active;
            let identity_changed = switched || v.me["peer_key"] != self.view.me["peer_key"];
            let now = chrono::Local::now();
            let calendar = (now.date_naive(), *now.offset());
            let refresh_dates = self.calendar.replace(calendar) != Some(calendar);
            let changed_messages =
                changed || identity_changed || refresh_dates || v.items != self.view.items;
            let changed_inbox = initial
                || refresh_dates
                || identity_changed
                || v.chats != self.view.chats
                || v.status["connected"] != self.view.status["connected"];
            let changed_folders =
                initial || identity_changed || v.prefs.folders != self.view.prefs.folders;
            let opened_link = v.done == "open" && !self.ui.get_link_target().is_empty();
            let changed_chats = changed_inbox || changed_folders;
            let changed_stickers = initial
                || identity_changed
                || v.done.starts_with("stickers:")
                || v.prefs.sticker_packs != self.view.prefs.sticker_packs
                || v.prefs.custom_stickers != self.view.prefs.custom_stickers;
            let changed_invites = initial
                || switched
                || v.invites != self.view.invites
                || (changed_messages && !list(&v.invites).is_empty());
            let changed_downloads =
                initial || switched || refresh_dates || v.downloads != self.view.downloads;
            if switched {
                self.ui.set_context_menu(false);
                self.ui.set_context_row(Row::default());
                self.ui.set_settings_section(-1);
                self.ui.set_sticker_edit("".into());
                self.ui.set_sticker_action("".into());
                self.ui.set_category("".into());
                self.save_draft();
                self.ui.set_active("".into());
                self.ui.set_filter("all".into());
                self.ui.set_query("".into());
                self.ui.set_code("".into());
                self.ui.set_offer_qr(slint::Image::default());
                self.ui.set_destination("".into());
                self.ui.set_host("".into());
                self.ui.set_port("4242".into());
                self.ui.set_auto(!cfg!(target_os = "ios"));
                self.ui.set_selected(Bubble::default());
                self.ui.set_file_info(Row::default());
                self.ui.set_file_message("".into());
                self.restore();
            }
            if v.done == "file-info" {
                if let Some(file) = &v.attachment {
                    self.ui.set_file_message(field(file, "message_id").into());
                    self.ui.set_file_info(model::download_row(file));
                    self.page("attachment");
                }
            } else if v.done == "file-exported" {
                self.page("chat");
            }
            if v.done == "offer" {
                self.ui.set_code(v.code.as_str().into());
                self.ui.set_offer_qr(model::qr(&v.code));
            }
            if v.me != self.view.me || switched {
                self.ui.set_profiles(model(
                    v.catalog
                        .profiles
                        .iter()
                        .filter(|p| p.id != v.catalog.active)
                        .map(|p| choice(&p.id, &p.label)),
                ));
                let link = settings::peer_link(field(&v.me, "peer_key"));
                self.ui.set_my_link(link.as_str().into());
                self.ui.set_qr(model::qr(&link));
                self.ui.set_login(field(&v.me, "login").into());
                self.ui.set_profile_edit(field(&v.me, "login").into());
            }
            let just_signed_in = self.view.me.is_null() && !v.me.is_null();
            self.ui.set_onboarding(v.me.is_null());
            self.ui.set_configured(v.connection.is_some());
            let previous = std::mem::replace(&mut self.view, v);
            if initial
                || just_signed_in
                || switched
                || matches!(
                    self.view.done.as_str(),
                    "boot" | "connected" | "disconnected" | "created"
                )
            {
                let setup = self.view.me.is_null();
                let return_settings = self.ui.get_source_page() == "settings"
                    && matches!(self.view.done.as_str(), "connected" | "disconnected");
                self.page(
                    if setup && error.is_some() && self.root.join("huginn.db").is_file() {
                        "failed"
                    } else if error.is_some()
                        || (setup
                            && self.view.connection.is_none()
                            && self.view.done != "disconnected")
                    {
                        "network"
                    } else if setup {
                        "welcome"
                    } else if return_settings {
                        "settings"
                    } else {
                        "chats"
                    },
                );
                if let Some(c) = &self.view.connection {
                    self.set_connection(c)
                }
            }
            if self.view.done == "deleted-chat" {
                self.forget_draft(&self.ui.get_context_row().key);
            }
            if matches!(self.view.done.as_str(), "open" | "cleared-chat") {
                if changed {
                    if self.view.done == "cleared-chat" {
                        self.forget_draft(&self.ui.get_active());
                    } else {
                        self.save_draft();
                    }
                    self.ui.set_active(self.view.active.as_str().into());
                    self.restore();
                }
                self.page(if self.view.active.is_empty() {
                    "chats"
                } else {
                    "chat"
                });
            }
            if self.view.done == "sent" {
                self.sent();
            } else if self.view.done == "sticker-sent" {
                self.page("chat");
                self.ui.set_reply("".into());
                self.ui.set_reply_title("".into());
            }
            let u = &self.ui;
            let v = &self.view;
            match v.done.as_str() {
                "folder" => u.set_input("".into()),
                "callback-sent" => u.set_notice("Команда отправлена".into()),
                "deleted-chat" | "renamed-chat" => {
                    u.set_context_menu(false);
                    u.set_context_row(Row::default());
                    u.set_input("".into());
                }
                "renamed-folder" => {
                    if u.get_filter() == format!("custom:{}", u.get_folder()) {
                        u.set_filter(format!("custom:{}", u.get_input().trim()).into());
                    }
                    u.set_folder(u.get_input().trim().into());
                }
                "forwarded" => {
                    self.page("chat");
                    u.set_notice("Сообщение переслано".into());
                }
                "invited" | "renamed" => self.page("chat"),
                "sent" | "sticker-sent" | "open" => {
                    u.set_at_end(true);
                    u.set_scroll_serial(u.get_scroll_serial().wrapping_add(1));
                }
                _ => {}
            }
            let online = v.status["connected"] == true;
            u.set_online(online);
            u.set_offline(v.status.is_null());
            u.set_more(v.more);
            u.set_network_status(
                if online {
                    "В сети"
                } else if v.status.is_null() {
                    "Без сети"
                } else if !field(&v.status, "error").is_empty() {
                    "Ошибка сети"
                } else {
                    "Подключение…"
                }
                .into(),
            );
            u.set_network_error(field(&v.status, "error").into());
            u.set_theme_mode(v.device.theme.into());
            u.set_accent_index(v.device.accent.into());
            u.set_colorful_menu(v.device.colorful_menu);
            u.set_send_on_enter(v.device.send_on_enter);
            u.set_previews(v.device.previews);
            if v.done == "login" {
                u.set_notice("Логин сохранён".into());
            }
            if let Some(inventory) = &v.storage {
                let mut count = 0;
                let mut bytes = 0u64;
                u.set_storage_items(model(inventory.items.iter().map(|f| {
                    if f.selected {
                        count += 1;
                        bytes = bytes.saturating_add(f.bytes);
                    }
                    let size = storage::size(f.bytes);
                    Row {
                        key: f.id.as_str().into(),
                        title: f.name.as_str().into(),
                        note: if inventory.copies {
                            size
                        } else {
                            format!("{} ч. · {size}", f.count)
                        }
                        .into(),
                        badge: if f.selected { "✓" } else { "" }.into(),
                        ..Default::default()
                    }
                })));
                u.set_copy_storage(inventory.copies);
                u.set_storage_count(count);
                u.set_storage_size(storage::size(bytes).into());
                self.page("storage");
            }
            if let Some(chosen) = v.done.strip_prefix("stickers:") {
                if !chosen.is_empty() {
                    u.set_category(chosen.into());
                }
                if u.get_sticker_action() != "sort" {
                    u.set_sticker_action("".into());
                    u.set_sticker_edit("".into());
                }
            }
            u.set_alerts(v.prefs.notifications);
            u.set_ttl(v.ttl.as_str().into());
            if u.get_page() == "invitations" && list(&v.invites).is_empty() {
                self.page("chats");
            }
            if opened_link {
                u.set_query("".into());
            }
            if changed_chats {
                if u.get_context_menu() {
                    self.context_folders();
                }
                if u.get_filter().starts_with("custom:")
                    && !v
                        .prefs
                        .folders
                        .iter()
                        .any(|f| f.name == u.get_filter()[7..])
                {
                    u.set_filter("all".into());
                }
                if changed_folders {
                    u.set_custom_folders(model(
                        v.prefs.folders.iter().map(|f| choice(&f.name, &f.name)),
                    ));
                }
                let unread: HashMap<_, _> = list(&v.chats)
                    .iter()
                    .filter(|r| r["unread"].as_u64().unwrap_or(0) > 0)
                    .map(|r| (field(r, "chat_id"), r["kind"] == "group"))
                    .collect();
                let group_count = unread.values().filter(|g| **g).count();
                let counted = |key: &str, title: &str, count: usize| {
                    let mut tab = choice(key, title);
                    if count > 0 {
                        tab.badge = if count > 99 {
                            "99+".into()
                        } else {
                            count.to_string().into()
                        };
                    }
                    tab
                };
                let tabs = model(
                    [
                        counted("all", "Все чаты", unread.len()),
                        counted("unread", "Непрочитанные", unread.len()),
                        counted("personal", "Личные", unread.len() - group_count),
                        counted("group", "Группы", group_count),
                    ]
                    .into_iter()
                    .chain(v.prefs.folders.iter().map(|f| {
                        let count = if f.custom() {
                            f.chat_ids
                                .iter()
                                .filter(|key| unread.contains_key(key.as_str()))
                                .count()
                        } else {
                            unread
                                .iter()
                                .filter(|(key, group)| f.contains(key, **group, true))
                                .count()
                        };
                        counted(&format!("custom:{}", f.name), &f.name, count)
                    })),
                );
                if !u.get_folders().iter().eq(tabs.iter()) {
                    u.set_folders(tabs);
                }
                if changed_inbox {
                    self.inbox = model::inbox(v);
                    u.set_contacts(model(
                        self.inbox
                            .iter()
                            .filter(|r| !r.group && r.key != huginn_core::SAVED_MESSAGES)
                            .cloned(),
                    ));
                }
            }
            if changed_chats || opened_link {
                self.chats();
            }
            if changed_stickers {
                self.stickers();
            }
            if changed_messages || changed_chats {
                let active = list(&v.chats).iter().find(|row| row["chat_id"] == v.active);
                u.set_chat_title(
                    active
                        .map(|row| field(row, "name"))
                        .unwrap_or_else(|| v.active.split(':').next().unwrap_or_default())
                        .into(),
                );
                u.set_group(active.is_some_and(|row| row["kind"] == "group"));
                u.set_active_unread(
                    active
                        .and_then(|row| row["unread"].as_i64())
                        .unwrap_or_default()
                        .min(i32::MAX as i64) as i32,
                );
            }
            if changed_messages {
                if changed {
                    u.set_history_y(0.);
                }
                model::update_messages(&self.timeline, &previous, v, refresh_dates);
            }
            if changed_messages || changed_downloads {
                u.set_chat_downloading(model::update_files(&self.timeline, &v.downloads, &v.items));
                self.gallery.take();
                if u.get_page() == "photo"
                    && (changed || identity_changed || !self.photo_available(&previous))
                {
                    self.page("chat");
                }
            }
            if changed_invites {
                u.set_invitations(model(list(&v.invites).iter().map(|m| model::bubble(m, v))));
            }
            self.refresh_attachment(&v.downloads);
            if changed_downloads {
                u.set_downloads(model::downloads(&v.downloads));
            }
            self.focus();
        }
        if let Some(message) = error {
            self.end_batch();
            self.ui.set_busy(false);
            if self.ui.get_page() == "loading" {
                self.page("failed");
            }
            self.ui.set_notice(message.into());
        }
        #[cfg(target_os = "android")]
        if let Err(e) = self.open_notification() {
            self.display_error(e)
        }
        self.present_update();
    }
}

thread_local! { static APP:RefCell<Option<App>>=const{RefCell::new(None)}; }

fn on_ui(f: impl FnOnce(&mut App) -> Result<()>) {
    APP.with_borrow_mut(|app| {
        if let Some(app) = app {
            if let Err(e) = f(app) {
                app.display_error(e)
            }
        }
    });
}
fn dispatch(f: impl FnOnce(&mut App) -> Result<()> + Send + 'static) {
    let _ = slint::invoke_from_event_loop(move || on_ui(f));
}
#[cfg(any(
    target_os = "android",
    target_os = "ios",
    target_os = "macos",
    target_os = "linux"
))]
fn foreground(active: bool) {
    dispatch(move |app| {
        let resumed = active && !app.foreground;
        app.foreground = active;
        app.focus();
        #[cfg(target_os = "android")]
        if active {
            let _ = app.tx.send(Command::Refresh);
        }
        if resumed {
            app.resume_updates();
        }
        Ok(())
    });
}
#[cfg(any(target_os = "android", target_os = "ios"))]
fn scanned(text: String) {
    dispatch(move |app| {
        let text = text.trim();
        match app.ui.get_page().as_str() {
            "chats" => {
                settings::parse_peer(text)?;
                app.ui.set_query(text.into());
                app.ui.set_filter("all".into());
                app.chats();
                return Ok(());
            }
            "new" | "manage" => {
                settings::parse_peer(text)?;
            }
            "pairing" | "restore" => ensure!(
                text.len() < 256 && text.contains(':') && text.contains('.'),
                "Нужен код переноса профиля"
            ),
            _ => return Ok(()),
        }
        // Scan only fills the input. Contact lookup or transfer still requires a tap.
        app.ui.set_input(text.into());
        app.ui
            .set_notice("Проверьте данные и подтвердите действие".into());
        Ok(())
    });
}
fn picked(files: Vec<PathBuf>, failures: usize) {
    dispatch(move |app| app.finish_pick(files, failures));
}
fn start(root: PathBuf) -> Result<()> {
    let ui = MainWindow::new()?;
    ui.on_event(|kind, a, b| on_ui(move |app| app.event(&kind, a.into(), b.into())));
    ui.on_back(|| on_ui(App::back));
    #[cfg(not(target_os = "android"))]
    let tx = client::start(root.clone(), |view, error| {
        dispatch(move |app| {
            app.update(view, error);
            Ok(())
        })
    });
    #[cfg(target_os = "android")]
    let tx = android::client(root.clone()).clone();
    APP.set(Some(App::new(ui.clone_strong(), tx.clone(), root)));
    #[cfg(target_os = "android")]
    tx.send(Command::Attach(std::thread::current().id()))?;
    let _updates = updates::start(&ui);
    #[cfg(target_os = "ios")]
    ios::observe();
    let result = ui.run();
    #[cfg(target_os = "android")]
    let _ = tx.send(Command::Detach);
    #[cfg(not(target_os = "android"))]
    let _ = tx.send(Command::End);
    APP.set(None);
    Ok(result?)
}

#[cfg(not(target_os = "android"))]
pub fn run() -> Result<()> {
    start(platform::data_root()?)
}

#[cfg(all(test, not(any(target_os = "android", target_os = "ios"))))]
mod test_ui;
