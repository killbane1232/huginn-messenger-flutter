//! All SQLite and network work is serialized off the UI event loop. Network
//! callbacks post a refresh hint; they never wait for the renderer.
use crate::profiles::Catalog;
use crate::settings::{self, Connection, Folder, Preferences};
use crate::thumbnail;
use anyhow::{bail, ensure, Context, Result};
use huginn_core::{Core, SAVED_MESSAGES};
use huginn_network::Network;
use serde_json::{json, Value};
use std::collections::{HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::{mpsc, Arc};
use std::thread::ThreadId;

const HISTORY_PAGE: usize = 64;

pub fn field<'a>(v: &'a Value, k: &str) -> &'a str {
    v[k].as_str().unwrap_or_default()
}
pub fn list(value: &Value) -> &[Value] {
    value.as_array().map(Vec::as_slice).unwrap_or_default()
}

#[derive(Debug)]
pub enum Command {
    Boot,
    #[cfg(any(target_os = "android", test))]
    Attach(ThreadId),
    #[cfg(any(target_os = "android", test))]
    Detach,
    Create(String),
    Connect(Connection),
    Disconnect,
    Refresh,
    Preview(thumbnail::Job),
    Focus(bool),
    Open(String),
    Older,
    Resolve(String),
    Send {
        chat: String,
        body: String,
        file: String,
        sticker: bool,
        reply: String,
        edit: String,
        revision: i64,
        version: String,
    },
    Sticker(settings::StickerChange),
    Action(String, String, String),
    #[cfg(not(target_os = "android"))]
    End,
}

#[derive(Default)]
pub struct Snapshot {
    pub me: Value,
    pub status: Value,
    pub chats: Value,
    pub active: String,
    pub items: Vec<Value>,
    pub more: bool,
    pub prefs: Preferences,
    pub device: settings::DeviceSettings,
    pub storage: Option<crate::storage::Inventory>,
    pub connection: Option<Connection>,
    pub ttl: String,
    pub invites: Value,
    pub downloads: Value,
    pub preview: Option<thumbnail::Response>,
    pub attachment: Option<Value>,
    pub done: String,
    pub catalog: Catalog,
    pub code: String,
}

pub struct Client {
    base: PathBuf,
    window: Option<ThreadId>,
    profile_failed: bool,
    catalog: Catalog,
    offer: String,
    attachment: Option<Value>,
    root: PathBuf,
    account: Option<Arc<Core>>,
    network: Option<Network>,
    active: String,
    history_len: usize,
    oldest: String,
    prefs: Preferences,
    device: settings::DeviceSettings,
    storage: crate::storage::Inventory,
    connection: Option<Connection>,
    focused: bool,
    announced: HashSet<String>,
    tx: mpsc::Sender<Command>,
}

impl Client {
    fn new(root: PathBuf, tx: mpsc::Sender<Command>) -> Self {
        Self {
            base: root.clone(),
            window: Some(std::thread::current().id()),
            profile_failed: false,
            catalog: Catalog::default(),
            offer: String::new(),
            attachment: None,
            root,
            account: None,
            network: None,
            active: String::new(),
            history_len: HISTORY_PAGE,
            oldest: String::new(),
            prefs: Preferences::default(),
            device: settings::DeviceSettings::default(),
            storage: crate::storage::Inventory::default(),
            connection: None,
            focused: false,
            announced: HashSet::new(),
            tx,
        }
    }
    fn core(&self) -> Result<&Core> {
        self.account.as_deref().context("Сначала создайте профиль")
    }
    fn open_account(&mut self, login: &str) -> Result<()> {
        std::fs::create_dir_all(self.root.join("rns"))?;
        self.prefs = settings::read(&self.root.join("preferences.json"))?.unwrap_or_default();
        self.device = settings::DeviceSettings::load(&self.base, self.prefs.dark)?;
        let db = self.root.join("huginn.db");
        self.account = Some(Arc::new(Core::open(db, login)?.with_manual_downloads()));
        self.connection = settings::read(&self.root.join("rns/connection.json"))?;
        self.load_alerts();
        Ok(())
    }
    fn switch(&mut self, catalog: Catalog) -> Result<()> {
        let path = catalog.path(&self.base, &catalog.active)?;
        let db = path.join("huginn.db");
        ensure!(db.is_file(), "База профиля недоступна");
        let account = Arc::new(Core::open(db, "")?.with_manual_downloads());
        let prefs = settings::read(&path.join("preferences.json"))?.unwrap_or_default();
        let connection: Option<Connection> = settings::read(&path.join("rns/connection.json"))?;
        catalog.save(&self.base)?;
        self.stop_transport();
        self.storage = crate::storage::Inventory::default();
        self.root = path;
        self.load_alerts();
        self.catalog = catalog;
        self.account = Some(account);
        self.prefs = prefs;
        self.connection = connection.clone();
        self.open(String::new());
        if let Some(c) = connection {
            if let Err(e) = self.connect(c) {
                self.disconnect();
                return Err(e);
            }
        } else {
            self.disconnect();
        }
        Ok(())
    }
    fn stop_transport(&mut self) {
        self.offer.clear();
        if let Some(net) = self.network.take() {
            net.stop();
        }
    }
    fn disconnect(&mut self) {
        self.stop_transport();
        crate::platform::network(false, false);
    }
    fn connect(&mut self, c: Connection) -> Result<()> {
        let config = c.config()?;
        let root = self.root.join("rns");
        let path = root.join("config");
        let core = self.account.as_ref().context("Нет профиля")?.clone();
        settings::save(&path, config)?;
        // A sticky service may already be running while we reopen a profile.
        // Stopping it here would cancel the very restart that invoked us.
        self.stop_transport();
        crate::platform::network(true, c.auto());
        let res = (|| -> Result<_> {
            let network = Network::start(core.clone(), &path, &c.destination)?;
            core.save_config(
                &json!({"muninn":c.destination,"rns_config":path,"muninn_servers":[]}),
            )?;
            settings::save(
                &root.join("connection.json"),
                serde_json::to_vec_pretty(&c)?,
            )?;
            let tx = self.tx.clone();
            network.set_on_change(move || {
                let _ = tx.send(Command::Refresh);
            });
            Ok(network)
        })();
        if res.is_err() {
            crate::platform::network(false, false);
        }
        self.network = Some(res?);
        self.connection = Some(c);
        Ok(())
    }
    fn save_prefs(&mut self, update: impl FnOnce(&mut Preferences) -> Result<()>) -> Result<()> {
        let mut next = self.prefs.clone();
        update(&mut next)?;
        settings::save(
            &self.root.join("preferences.json"),
            serde_json::to_vec_pretty(&next)?,
        )?;
        self.prefs = next;
        Ok(())
    }
    fn resolve(&self, input: &str) -> Result<String> {
        let key = settings::parse_peer(input)?;
        if self.core()?.me()?["peer_key"] == key {
            return Ok(SAVED_MESSAGES.to_owned());
        }
        if field(&self.core()?.peer(&key)?, "encryption_key").is_empty() {
            let net = self
                .network
                .as_ref()
                .context("Для нового контакта подключитесь к Muninn")?;
            net.search(&key)?;
            ensure!(
                !field(&self.core()?.peer(&key)?, "encryption_key").is_empty(),
                "Контакт пока недоступен"
            );
        }
        Ok(key)
    }
    fn open(&mut self, key: String) {
        self.active = key;
        self.attachment = None;
        self.history_len = HISTORY_PAGE;
        self.oldest.clear();
    }
    fn wake(&self) {
        if let Some(net) = &self.network {
            net.wake();
        }
    }
    fn request_download(&self, file_id: &str) -> Result<()> {
        self.core()?
            .retry_download(file_id)
            .context("Не удалось начать загрузку")?;
        if let Some(net) = &self.network {
            net.wake_download(file_id);
        }
        Ok(())
    }
    fn apply(&mut self, cmd: Command) -> Result<String> {
        let mut done = if matches!(cmd, Command::Refresh | Command::Focus(_)) {
            String::new()
        } else {
            "ready".into()
        };
        match cmd {
            #[cfg(any(target_os = "android", test))]
            Command::Attach(window) => {
                self.window = Some(window);
                done = "boot".into();
            }
            #[cfg(any(target_os = "android", test))]
            Command::Detach => {
                self.window = None;
                self.focused = false;
                self.open(String::new());
                if let Some(net) = &self.network {
                    net.cancel_pairing();
                }
                self.offer.clear();
            }
            Command::Boot => {
                self.profile_failed = true;
                #[cfg(any(
                    test,
                    target_os = "android",
                    target_os = "ios",
                    target_os = "macos",
                    target_os = "linux"
                ))]
                {
                    self.base = crate::migration::profile(&self.base)?;
                }
                self.catalog = Catalog::load(&self.base)?;
                self.root = self.catalog.path(&self.base, &self.catalog.active)?;
                ensure!(
                    self.catalog.profiles.is_empty() || self.root.join("huginn.db").is_file(),
                    "База профиля недоступна"
                );
                if self.root.join("huginn.db").exists() {
                    self.open_account("")?;
                    self.profile_failed = false;
                    if let Some(c) = self.connection.clone() {
                        self.connect(c)?
                    }
                } else {
                    self.profile_failed = false;
                    self.connection = settings::read(&self.root.join("rns/connection.json"))?;
                    if let Some(c) = &self.connection {
                        c.config()?;
                    }
                }
                done = "boot".into();
            }
            Command::Create(name) => {
                ensure!(
                    self.account.is_none()
                        && !name.trim().is_empty()
                        && name.chars().count() <= 64
                        && !name.contains(':')
                        && !name.chars().any(char::is_control),
                    "Укажите имя до 64 символов без двоеточия"
                );
                self.open_account(name.trim())?;
                if let Some(c) = self.connection.clone() {
                    self.connect(c)?;
                }
                done = "created".into();
            }
            Command::Connect(c) => {
                if self.account.is_none() {
                    c.config()?;
                    std::fs::create_dir_all(self.root.join("rns"))?;
                    settings::save(
                        &self.root.join("rns/connection.json"),
                        serde_json::to_vec_pretty(&c)?,
                    )?;
                    self.connection = Some(c);
                } else {
                    self.connect(c)?;
                }
                done = "connected".into();
            }
            Command::Disconnect => {
                // Persist the user's choice before waiting for network threads
                // to join. A process restart must not reconnect in that gap.
                let path = self.root.join("rns/connection.json");
                if let Err(error) = std::fs::remove_file(path) {
                    if error.kind() != std::io::ErrorKind::NotFound {
                        return Err(error.into());
                    }
                }
                self.connection = None;
                self.disconnect();
                if let Some(core) = &self.account {
                    core.save_config(&json!({"muninn":"","rns_config":""}))?;
                }
                done = "disconnected".into();
            }
            Command::Focus(focused) => {
                self.focused = focused;
                if focused {
                    self.wake()
                }
            }
            Command::Refresh => {}
            Command::Preview(_) => unreachable!("preview requests bypass snapshots"),
            #[cfg(not(target_os = "android"))]
            Command::End => {}
            Command::Open(key) => {
                self.open(key);
                done = "open".into();
            }
            Command::Older => {
                // Slint may deliver the change of at-end after the request
                // for older messages. Keep the newly requested page in either order.
                self.focused = false;
                self.history_len += HISTORY_PAGE;
                done = "older".into();
            }
            Command::Resolve(input) => {
                // Opening a shared address is local. Resolve the delivery keys
                // only when the user explicitly sends a message or invitation.
                let key = settings::parse_peer(&input)?;
                self.open(if self.core()?.me()?["peer_key"] == key {
                    SAVED_MESSAGES.to_owned()
                } else {
                    key
                });
                done = "open".into();
            }
            Command::Send {
                chat,
                body,
                file,
                sticker,
                reply,
                edit,
                revision,
                version,
            } => {
                let body = if sticker { body.as_str() } else { body.trim() };
                ensure!(
                    !body.is_empty() || !file.is_empty(),
                    "Введите сообщение или выберите файл"
                );
                if !edit.is_empty() {
                    let original = self.core()?.message(&edit)?;
                    ensure!(
                        original["chat_id"] == chat && file.is_empty(),
                        "Проверьте редактируемое сообщение"
                    );
                    let body = crate::model::edit_text(field(&original, "text"), body);
                    self.core()?.edit_json(&json!({"message_id":edit,"chat_id":chat,"text":body,"expected_revision":revision,"expected_revision_id":version}))?;
                } else {
                    if chat.contains(':')
                        && field(&self.core()?.peer(&chat)?, "encryption_key").is_empty()
                    {
                        settings::parse_peer(&chat)?;
                        // A missing directory record or an offline connection must
                        // still leave a local message with send_error for retry.
                        if let Some(net) = &self.network {
                            let _ = net.search(&chat);
                        }
                    }
                    let mut request = json!({"chat_id":chat,"text":body});
                    if !file.is_empty() {
                        request["files"] = json!([file]);
                    }
                    if !reply.is_empty() {
                        let source = self.core()?.message(&reply)?;
                        ensure!(source["chat_id"] == chat, "Сообщение для ответа недоступно");
                        request["text"] = json!(crate::model::reply_text(
                            field(&source, "from").split(':').next().unwrap_or_default(),
                            &crate::model::message_preview(&source),
                            body,
                        ));
                        request["reply_to"] = json!(reply);
                    }
                    self.core()?.send_json(&request)?;
                }
                self.wake();
                done = if sticker { "sticker-sent" } else { "sent" }.into();
            }
            Command::Sticker(change) => {
                self.save_prefs(|p| {
                    let chosen = p.update_stickers(&change)?;
                    done = format!("stickers:{chosen}");
                    Ok(())
                })?;
            }
            Command::Action(kind, a, b) => match kind.as_str() {
                "offer" => {
                    let network = self.network.as_ref().context("Подключитесь к Muninn")?;
                    ensure!(
                        network.status()["connected"] == true,
                        "Дождитесь подключения к Muninn"
                    );
                    self.offer = network.pairing_code()?;
                    done = "offer".into();
                }
                "close-offer" => {
                    if let Some(net) = &self.network {
                        net.cancel_pairing()
                    }
                    self.offer.clear();
                }
                "restore" => {
                    ensure!(
                        self.account.is_none() && !self.root.join("huginn.db").try_exists()?,
                        "Профиль уже существует"
                    );
                    let cfg = self
                        .connection
                        .clone()
                        .context("Сначала укажите параметры подключения к Muninn")?;
                    let path = self.root.join("rns/config");
                    settings::save(&path, cfg.config()?)?;
                    crate::platform::network(true, cfg.auto());
                    let transfer = Network::request_first_profile(&path, &cfg.destination, &a);
                    crate::platform::network(false, false);
                    drop(transfer?.apply_to_new(self.root.join("huginn.db"))?);
                    self.open_account("")?;
                    self.connect(cfg)?;
                    done = "created".into();
                }
                "receive" => {
                    let network = self.network.as_ref().context("Подключитесь к Muninn")?;
                    let incoming = network.request_profile(&a)?;
                    let me = self.core()?.me()?;
                    ensure!(
                        incoming.account() != field(&me, "peer_key"),
                        "Этот профиль уже активен"
                    );
                    let label = incoming
                        .account()
                        .split(':')
                        .next()
                        .context("Не указано имя")?;
                    let catalog = self.catalog.with_new(field(&me, "login"), label);
                    let path = catalog.path(&self.base, &catalog.active)?;
                    std::fs::create_dir_all(path.join("rns"))?;
                    let cfg = self.connection.as_ref().context("Нет настроек сети")?;
                    settings::save(
                        &path.join("rns/connection.json"),
                        serde_json::to_vec_pretty(cfg)?,
                    )?;
                    drop(incoming.apply_to_new(path.join("huginn.db"))?);
                    self.switch(catalog)?;
                    done = "switched".into();
                }
                "switch" => {
                    let mut catalog = self.catalog.clone();
                    catalog.active = a;
                    self.switch(catalog)?;
                    done = "switched".into();
                }
                "group" => {
                    let g = self.core()?.create_group(a.trim())?;
                    self.open(field(&g, "uid").to_owned());
                    done = "open".into();
                }
                "invite" => {
                    let key = self.resolve(&a)?;
                    self.core()?.invite(&self.active, &key)?;
                    self.wake();
                    done = "invited".into();
                }
                "accept" | "decline" => {
                    let msg = self.core()?.respond_invitation(&a, kind == "accept")?;
                    if kind == "accept" {
                        self.open(field(&msg["group_invitation"], "uid").into());
                        done = "open".into();
                    }
                    self.wake();
                }
                "rename-chat" => {
                    self.core()?.rename_peer(&a, &b)?;
                    done = "renamed-chat".into();
                }
                "delete-chat" => {
                    ensure!(
                        !a.is_empty() && a != SAVED_MESSAGES,
                        "Нельзя удалить Избранное"
                    );
                    self.core()?.delete_chat(&a)?;
                    done = "deleted-chat".into();
                }
                "rename-folder" => {
                    let name = b.trim();
                    self.save_prefs(|p| {
                        ensure!(
                            !name.is_empty()
                                && name.chars().count() <= 32
                                && !p
                                    .folders
                                    .iter()
                                    .any(|f| f.name != a
                                        && f.name.to_lowercase() == name.to_lowercase()),
                            "Проверьте имя папки"
                        );
                        p.folders
                            .iter_mut()
                            .find(|f| f.name == a)
                            .context("Папка не найдена")?
                            .name = name.to_owned();
                        Ok(())
                    })?;
                    done = "renamed-folder".into();
                }
                "rename" => {
                    self.core()?.rename_peer(&self.active, &a)?;
                    done = "renamed".into();
                }
                "delete" => {
                    self.core()?.delete_chat(&self.active)?;
                    self.open(String::new());
                    done = "cleared-chat".into();
                }
                "retry" | "discard" => {
                    let message = self.core()?.message(&a)?;
                    ensure!(
                        message["chat_id"] == self.active
                            && !field(&message, "send_error").is_empty(),
                        "Состояние сообщения изменилось"
                    );
                    if kind == "retry" {
                        if self.active.contains(':') {
                            self.resolve(&self.active)?;
                        }
                        self.core()?.retry(&a)?;
                        self.wake();
                    } else {
                        self.core()?.delete_failed(&a)?;
                    }
                }
                "chunks" | "copies" => {
                    self.storage = crate::storage::Inventory::load(
                        self.core()?,
                        &self.root,
                        kind == "copies",
                    )?;
                    done = "storage".into();
                }
                "select-storage" => {
                    self.storage.toggle(&a)?;
                    done = "storage".into();
                }
                "clear-storage" => {
                    self.storage.clear(self.core()?, &self.root)?;
                    self.storage = crate::storage::Inventory::load(
                        self.core()?,
                        &self.root,
                        self.storage.copies,
                    )?;
                    done = "storage".into();
                }
                "ttl" => {
                    self.core()?.save_config(&json!({"chunk_ttl":a}))?;
                }
                // A manual refresh requests a new snapshot without a network wakeup.
                "downloads-refresh" => {}
                "downloads-poll" => done = kind,
                "download-export" => {
                    let files = self.core()?.file_downloads()?;
                    let file = list(&files)
                        .iter()
                        .find(|f| {
                            f["file_id"] == a && matches!(field(f, "status"), "ready" | "completed")
                        })
                        .context("Файл ещё не готов к сохранению")?;
                    let path = self
                        .export(file)
                        .context("Не удалось проверить и сохранить файл")?;
                    crate::platform::share(&path)?;
                    done = "exported".into();
                }
                "download-retry" => self.request_download(&a)?,
                "download-cancel" => {
                    self.core()?
                        .cancel_download(&a)
                        .context("Не удалось остановить загрузку")?;
                }
                "callback" => {
                    let mut fields = b.splitn(4, ',');
                    let row = fields.next().context("Неверная кнопка")?.parse()?;
                    let column = fields.next().context("Неверная кнопка")?.parse()?;
                    let revision = fields.next().context("Отсутствует версия")?.parse()?;
                    let version = fields.next().context("Отсутствует версия")?;
                    self.core()?
                        .send_callback_at_revision(&a, row, column, revision, version)
                        .context("Не удалось отправить команду. Проверьте актуальность кнопки")?;
                    self.wake();
                    done = "callback-sent".into();
                }
                "forward" => {
                    if b.contains(':') {
                        self.resolve(&b)?;
                    }
                    let original = self.core()?.message(&a)?;
                    ensure!(
                        original["group_invitation"].is_null() && original["hidden"] != true,
                        "Это сообщение нельзя переслать"
                    );
                    let mut files = vec![];
                    for f in list(&original["files"]) {
                        files.push(self.export(f)?);
                    }
                    let text = crate::model::forward_text(
                        field(&original, "from")
                            .split(':')
                            .next()
                            .unwrap_or_default(),
                        field(&original, "text"),
                    );
                    self.core()?
                        .send_json(&json!({"chat_id":b,"text":text,"files":files}))?;
                    self.wake();
                    done = "forwarded".into();
                }
                "file-info" | "file-cancel" | "file-download" | "file-retry" | "export" => {
                    let mut details = self.attachment_details(&a, &b)?;
                    let status = field(&details, "status");
                    match kind.as_str() {
                        "file-cancel" => {
                            ensure!(status == "downloading", "Загрузка уже завершена");
                            self.core()?.cancel_download(&b)?;
                            details = self.attachment_details(&a, &b)?;
                        }
                        "file-download" | "file-retry" => {
                            ensure!(
                                matches!(
                                    status,
                                    "available" | "cancelled" | "stopped" | "expired" | "failed"
                                ),
                                "Загрузка файла недоступна"
                            );
                            self.request_download(&b)?;
                            // A tap on the inline download button stays in the chat.
                            if kind == "file-download" {
                                return Ok(kind);
                            }
                            details = self.attachment_details(&a, &b)?;
                        }
                        "export" => {
                            ensure!(status == "ready", "Файл ещё не готов");
                            let path = self
                                .export(&details)
                                .context("Не удалось проверить и сохранить файл")?;
                            crate::platform::share(&path)?;
                            return Ok("file-exported".into());
                        }
                        _ => {}
                    }
                    self.attachment = Some(details);
                    done = "file-info".into();
                }
                "dark" | "theme" | "accent" | "colorful" | "previews" | "send-enter" => {
                    self.device.change(&self.base, &kind, &a)?;
                }
                #[cfg(target_os = "android")]
                "alert-settings" => crate::android::alert_settings()?,
                "login" => {
                    let name = a.trim();
                    ensure!(
                        !name.is_empty()
                            && name.chars().count() <= 64
                            && !name.contains(':')
                            && !name.chars().any(char::is_control),
                        "Укажите имя до 64 символов без двоеточия"
                    );
                    ensure!(self.network.is_none(), "Отключите сеть перед сменой логина");
                    ensure!(
                        self.catalog.profiles.is_empty(),
                        "Невозможно изменить логин связанного профиля"
                    );
                    self.core()?
                        .save_config(&json!({"username":name}))
                        .context("Логин можно изменить до появления истории и групп")?;
                    done = "login".into();
                }
                "notify" => {
                    self.save_prefs(|p| {
                        p.notifications = !p.notifications;
                        Ok(())
                    })?;
                    if self.prefs.notifications {
                        crate::platform::request_notifications();
                    }
                }
                "new-folder" => {
                    self.save_prefs(|p| {
                        let name = a.trim();
                        ensure!(
                            !name.is_empty()
                                && name.chars().count() <= 32
                                && !p
                                    .folders
                                    .iter()
                                    .any(|f| f.name.to_lowercase() == name.to_lowercase()),
                            "Проверьте имя папки"
                        );
                        p.folders.push(Folder {
                            name: name.to_owned(),
                            chat_ids: if b.is_empty() { vec![] } else { vec![b] },
                            ..Default::default()
                        });
                        Ok(())
                    })?;
                    done = "folder".into();
                }
                "move-folder" => self.save_prefs(|p| {
                    let index = p
                        .folders
                        .iter()
                        .position(|f| f.name == a)
                        .context("Папка не найдена")?;
                    let target = if b == "up" {
                        index.saturating_sub(1)
                    } else {
                        (index + 1).min(p.folders.len() - 1)
                    };
                    p.folders.swap(index, target);
                    Ok(())
                })?,
                "remove-folder" => self.save_prefs(|p| {
                    p.folders.retain(|f| f.name != a);
                    Ok(())
                })?,
                "folder-chat" => self.save_prefs(|p| {
                    let folder = p
                        .folders
                        .iter_mut()
                        .find(|f| f.name == a)
                        .context("Папка не найдена")?;
                    ensure!(
                        folder.custom(),
                        "Состав этой папки определяется автоматически"
                    );
                    if folder.chat_ids.contains(&b) {
                        folder.chat_ids.retain(|k| k != &b)
                    } else {
                        folder.chat_ids.push(b)
                    }
                    Ok(())
                })?,
                _ => bail!("Неизвестное действие"),
            },
        }
        Ok(done)
    }

    // A filename or picker path from the UI is never an export source.
    // Re-check the active chat and the exact message/file pair for every action.
    fn attachment_details(&self, message_id: &str, file_id: &str) -> Result<Value> {
        let core = self.core()?;
        let msg = core.message(message_id)?;
        ensure!(
            !self.active.is_empty()
                && msg["chat_id"] == self.active
                && msg["hidden"] != true
                && !file_id.is_empty(),
            "Вложение недоступно"
        );
        let file = list(&msg["files"])
            .iter()
            .find(|f| f["file_id"] == file_id)
            .context("Вложение не найдено в сообщении")?;
        let files = core.file_downloads()?;
        let entry = list(&files).iter().find(|f| f["file_id"] == file_id);
        if let Some(record) = entry {
            ensure!(
                record["author_key"] == msg["author_key"]
                    && record["total_chunks"] == file["total_chunks"],
                "Данные вложения не совпадают"
            );
        }
        let total = file["total_chunks"].as_u64().unwrap_or_default();
        let received = core.stored_chunk_count(file_id)?;
        let status = if total > 0 && core.has_file(file_id, total.try_into()?)? {
            "ready"
        } else if field(file, "file_path").is_empty() {
            entry
                .map(|f| field(f, "status"))
                .filter(|s| !matches!(*s, "completed" | "ready"))
                .unwrap_or("unavailable")
        } else {
            "unavailable"
        };
        Ok(
            json!({"message_id":message_id,"file_id":file_id,"filename":file["filename"],
            "received_chunks":received,"total_chunks":total,"status":status}),
        )
    }

    fn export(&self, f: &Value) -> Result<PathBuf> {
        let id = field(f, "file_id");
        let data = self.core()?.file_content(id)?;
        let name = field(f, "filename")
            .rsplit(['/', '\\'])
            .next()
            .filter(|s| !matches!(*s, "" | "." | "..") && !s.chars().any(char::is_control))
            .unwrap_or("attachment");
        let folder = crate::storage::copies_dir(&self.root)?.join(uuid::Uuid::new_v4().to_string());
        std::fs::create_dir(&folder)?;
        let dest = folder.join(name);
        settings::save(&dest, data)?;
        Ok(dest)
    }

    fn load_alerts(&mut self) {
        self.announced.clear();
        if cfg!(target_os = "android") {
            self.announced = settings::read(&self.root.join("announced.json"))
                .ok()
                .flatten()
                .unwrap_or_default();
        }
    }

    // A background refresh needs neither history nor a Slint event loop.
    // Resolve display names lazily, only when we have something new to show.
    fn announce(&mut self, chats: Option<&Value>) -> Result<()> {
        if !self.prefs.notifications {
            return Ok(());
        }
        let Some(core) = &self.account else {
            return Ok(());
        };
        let pending = core.notifications()?;
        let ids: HashSet<_> = list(&pending).iter().map(|m| field(m, "msg_id")).collect();
        let old_len = self.announced.len();
        self.announced.retain(|id| ids.contains(id.as_str()));
        let mut changed = self.announced.len() != old_len;
        let mut inbox = None;
        for msg in list(&pending) {
            let id = field(msg, "msg_id");
            if self.announced.contains(id)
                || self.prefs.previous_alerts.contains(id)
                || msg["hidden"] == true
            {
                continue;
            }
            let rows = match chats.or(inbox.as_ref()) {
                Some(rows) => rows,
                None => inbox.insert(core.chats()?),
            };
            let chat = field(msg, "chat_id");
            let from = field(msg, "from").split(':').next().unwrap_or_default();
            let title = match list(rows).iter().find(|row| row["chat_id"] == chat) {
                Some(row) if row["kind"] == "group" => {
                    format!("{} · {from}", field(row, "name"))
                }
                Some(row) if !field(row, "name").is_empty() => field(row, "name").into(),
                _ => from.to_owned(),
            };
            let preview = settings::notification_body(msg, self.device.previews);
            #[cfg(target_os = "android")]
            let chat = &self.catalog.notification_route(chat);
            if crate::platform::notify(&title, chat, &preview) {
                self.announced.insert(id.to_owned());
                changed = true;
            }
        }
        if changed && cfg!(target_os = "android") {
            // A sticky restart must not replay alerts for unread messages.
            // Failure to cache the IDs must not block chat or profile access.
            let _ = settings::save(
                &self.root.join("announced.json"),
                serde_json::to_vec(&self.announced)?,
            );
        }
        Ok(())
    }

    fn visible(&self) -> bool {
        #[cfg(target_os = "android")]
        return self.window.is_some_and(crate::android::resumed);
        #[cfg(not(target_os = "android"))]
        self.window.is_some()
    }

    fn snapshot(&mut self, done: String) -> Result<Snapshot> {
        let Some(core) = self.account.clone() else {
            return Ok(Snapshot {
                connection: self.connection.clone(),
                done,
                ..Default::default()
            });
        };
        if done == "downloads-poll" {
            // Progress ticks query only attachment counters. On error the UI
            // keeps the last successful list and offers a manual retry.
            return Ok(Snapshot {
                catalog: self.catalog.clone(),
                downloads: core.file_downloads().unwrap_or(Value::Null),
                done,
                ..Default::default()
            });
        }
        let mut items = Vec::new();
        let mut cursor = None;
        let mut more = false;
        if !self.active.is_empty() {
            // Keep the first visible record when a refresh adds newer messages.
            // If it was removed, fall back to the requested window size.
            let keep_start = !self.focused
                && !self.oldest.is_empty()
                && done != "older"
                && core.message(&self.oldest)?["chat_id"] == self.active;
            loop {
                let limit = self
                    .history_len
                    .saturating_sub(items.len())
                    .clamp(HISTORY_PAGE, 500);
                let page = core.history(&self.active, limit, cursor.as_ref())?;
                let slice = list(&page["messages"]);
                let anchor = keep_start
                    .then(|| slice.iter().position(|m| m["msg_id"] == self.oldest))
                    .flatten();
                let n = anchor.map_or_else(
                    || {
                        if keep_start {
                            slice.len()
                        } else {
                            slice.len().min(self.history_len - items.len())
                        }
                    },
                    |index| index + 1,
                );
                items.extend_from_slice(&slice[..n]);
                cursor = page["next_cursor"].as_str().map(|s| json!(s));
                more = n < slice.len() || cursor.is_some();
                if cursor.is_none()
                    || anchor.is_some()
                    || (!keep_start && items.len() >= self.history_len)
                {
                    break;
                }
            }
            items.reverse();
        }
        let me = core.me()?;
        let ttl = field(&core.config()?, "chunk_ttl").to_owned();
        let invites = core.invitations()?;
        let downloads = core.file_downloads()?;
        let mut chats = core.chats()?;
        if self.focused && self.visible() && !items.is_empty() {
            let read: Vec<_> = items
                .iter()
                .map(|m| field(m, "msg_id").to_owned())
                .collect();
            core.ack_notifications(&read)?;
            // At the live end all loaded rows have now been acknowledged.
            // Release the scrolled history and its backing allocation together.
            if items.len() > HISTORY_PAGE {
                items = items.split_off(items.len() - HISTORY_PAGE);
                more = true;
            }
            if let Some(row) = chats
                .as_array_mut()
                .and_then(|rows| rows.iter_mut().find(|row| row["chat_id"] == self.active))
            {
                row["unread"] = json!(core.unread_count(&self.active)?);
            }
        }
        self.history_len = items.len().max(HISTORY_PAGE);
        self.oldest = items
            .first()
            .map(|m| field(m, "msg_id").to_owned())
            .unwrap_or_default();
        self.announce(Some(&chats))?;
        let code = if done == "offer" {
            std::mem::take(&mut self.offer)
        } else {
            String::new()
        };
        Ok(Snapshot {
            catalog: self.catalog.clone(),
            code,
            me,
            status: self
                .network
                .as_ref()
                .map(Network::status)
                .unwrap_or(Value::Null),
            active: self.active.clone(),
            items,
            more,
            prefs: self.prefs.clone(),
            device: self.device.clone(),
            storage: (done == "storage").then(|| self.storage.clone()),
            connection: self.connection.clone(),
            ttl,
            chats,
            invites,
            downloads,
            preview: None,
            attachment: self.attachment.take(),
            done,
        })
    }
}

#[cfg(not(target_os = "android"))]
pub fn start(
    root: PathBuf,
    notify: impl Fn(Option<Snapshot>, Option<String>) + Send + Sync + 'static,
) -> mpsc::Sender<Command> {
    spawn(root, Some(std::thread::current().id()), move |_, v, e| {
        notify(v, e)
    })
}

pub(super) fn spawn(
    root: PathBuf,
    window: Option<ThreadId>,
    notify: impl Fn(ThreadId, Option<Snapshot>, Option<String>) + Send + Sync + 'static,
) -> mpsc::Sender<Command> {
    let (tx, rx) = mpsc::channel();
    let mut client = Client::new(root, tx.clone());
    client.window = window;
    // One decoder per client keeps large photos off the UI and command threads.
    let notify = Arc::new(notify);
    let finished = notify.clone();
    let (images, requests) = mpsc::channel::<(ThreadId, std::sync::Weak<Core>, thumbnail::Job)>();
    std::thread::Builder::new()
        .name("huginn-thumbnails".into())
        .spawn(move || {
            for (window, account, mut request) in requests {
                let pixels = account.upgrade().and_then(|core| request.render(&core));
                let preview = Some(thumbnail::Response { request, pixels });
                finished(
                    window,
                    Some(Snapshot {
                        preview,
                        ..Default::default()
                    }),
                    None,
                );
            }
        })
        .expect("thumbnail thread");
    tx.send(Command::Boot).unwrap();
    std::thread::Builder::new()
        .name("huginn-client".into())
        .spawn(move || {
            let mut backlog = VecDeque::new();
            #[cfg(any(target_os = "android", test))]
            let mut startup_error = None;
            while let Some(cmd) = backlog.pop_front().or_else(|| rx.recv().ok()) {
                if let Command::Preview(request) = cmd {
                    if let (Some(window), Some(core)) = (client.window, &client.account) {
                        let _ = images.send((window, Arc::downgrade(core), request));
                    }
                    continue;
                }
                #[cfg(not(target_os = "android"))]
                if matches!(cmd, Command::End) {
                    break;
                }
                let boot = matches!(cmd, Command::Boot);
                let refresh = matches!(cmd, Command::Refresh | Command::Focus(_));
                // A failed import must never fall back to onboarding, which
                // could create another account and mask the old one.
                if client.profile_failed && !boot {
                    #[cfg(any(target_os = "android", test))]
                    match cmd {
                        Command::Attach(window) => {
                            client.window = Some(window);
                            notify(window, None, startup_error.clone());
                        }
                        Command::Detach => client.window = None,
                        _ => {}
                    }
                    continue;
                }
                if matches!(cmd, Command::Refresh) {
                    while let Ok(next) = rx.try_recv() {
                        if !matches!(next, Command::Refresh) {
                            backlog.push_back(next);
                            break;
                        }
                    }
                }
                let before = (
                    client.active.clone(),
                    client.history_len,
                    client.oldest.clone(),
                    client.catalog.active.clone(),
                );
                let (done, error) = match client.apply(cmd) {
                    Ok(done) => (done, None),
                    Err(e) => (String::new(), Some(format!("{e:#}"))),
                };
                #[cfg(any(target_os = "android", test))]
                let error = if boot {
                    // The service can boot before there is an Activity to
                    // display an import or connection error.
                    startup_error = error.clone();
                    if client.network.is_none() {
                        crate::platform::network(false, false);
                    }
                    error
                } else if done == "boot" {
                    startup_error.take()
                } else {
                    error
                };
                let Some(window) = client.window.filter(|_| !refresh || client.visible()) else {
                    if !client.profile_failed {
                        if let Err(e) = client.announce(None) {
                            eprintln!("Huginn: {e:#}");
                        }
                    }
                    continue;
                };
                if client.profile_failed {
                    notify(window, None, error);
                    continue;
                }
                match client.snapshot(done) {
                    Ok(view) => notify(window, Some(view), error),
                    Err(e) => {
                        if client.catalog.active == before.3 {
                            client.active = before.0;
                            client.history_len = before.1;
                            client.oldest = before.2;
                        }
                        notify(window, None, Some(format!("{e:#}")));
                    }
                }
            }
            client.disconnect();
        })
        .expect("client thread");
    tx
}

#[cfg(test)]
mod history_tests {
    use super::*;
    #[test]
    fn service_survives_window_recreation_without_reading_or_reopening() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("huginn.db");
        let core = Core::open(&path, "reader")?;
        let peer = Core::open(":memory:", "sender")?.me()?;
        let key = field(&peer, "peer_key");
        let (out, events) = mpsc::channel();
        let tx = spawn(dir.path().into(), None, move |id, v, e| {
            out.send((id, v, e)).unwrap()
        });
        let window = std::cell::Cell::new(std::thread::current().id());
        let next = || {
            let (id, view, error) = events
                .recv_timeout(std::time::Duration::from_secs(5))
                .unwrap();
            assert_eq!(id, window.get());
            assert_eq!(error, None);
            view.unwrap()
        };
        tx.send(Command::Refresh)?;
        tx.send(Command::Attach(window.get()))?;
        assert_eq!(next().done, "boot");
        tx.send(Command::Open(key.into()))?;
        assert_eq!(next().done, "open");
        tx.send(Command::Focus(true))?;
        assert_eq!(next().active, key);
        tx.send(Command::Detach)?;
        core.receive(
            &json!({"msg_id":"background","author_key":key,"text":"hello",
            "timestamp":"2026-03-11T09:10:11.456789Z"}),
        )?;
        // A second Boot would fail on this deliberately invalid profile list.
        std::fs::write(dir.path().join("profiles.json"), "invalid")?;
        tx.send(Command::Refresh)?;
        window.set(
            std::thread::spawn(|| std::thread::current().id())
                .join()
                .unwrap(),
        );
        tx.send(Command::Attach(window.get()))?;
        let reopened = next();
        assert_eq!(reopened.done, "boot");
        assert!(reopened.active.is_empty());
        assert_eq!(core.unread_count(key)?, 1);
        tx.send(Command::Open(key.into()))?;
        assert_eq!(next().items.len(), 1);
        assert_eq!(core.unread_count(key)?, 1);
        tx.send(Command::Focus(true))?;
        assert_eq!(next().active, key);
        assert_eq!(core.unread_count(key)?, 0);
        tx.send(Command::End)?;
        Ok(())
    }

    #[test]
    fn background_boot_failure_reaches_each_new_window_and_can_be_retried() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("profiles.json");
        std::fs::write(&path, "invalid")?;
        let (out, events) = mpsc::channel();
        let tx = spawn(dir.path().into(), None, move |_, v, e| {
            out.send((v, e)).unwrap()
        });
        let next = || {
            events
                .recv_timeout(std::time::Duration::from_secs(5))
                .unwrap()
        };
        for _ in 0..2 {
            tx.send(Command::Detach)?;
            tx.send(Command::Attach(std::thread::current().id()))?;
            let (view, error) = next();
            assert!(view.is_none() && error.is_some());
        }
        std::fs::remove_file(path)?;
        tx.send(Command::Boot)?;
        let (view, error) = next();
        assert_eq!(error, None);
        assert_eq!(view.unwrap().done, "boot");
        tx.send(Command::End)?;
        Ok(())
    }

    #[test]
    fn refresh_retains_scrolled_page_and_acknowledges_only_visible_history() -> Result<()> {
        let root = tempfile::tempdir()?;
        let (tx, _) = mpsc::channel();
        let mut client = Client::new(root.path().to_owned(), tx);
        client.apply(Command::Create("reader".into()))?;
        let peer = Core::open(":memory:", "sender")?;
        let me = peer.me()?;
        let key = field(&me, "peer_key");
        let core = client.account.as_ref().unwrap().clone();
        let append = |i: usize| {
            core.receive(&json!({
                "msg_id":format!("id-{i:04}"),"author_key":key,"text":i.to_string(),
                "timestamp":"2026-03-11T09:10:11.456789Z"
            }))
        };
        for i in 0..140 {
            append(i)?;
        }
        client.apply(Command::Open(key.into()))?;
        client.apply(Command::Focus(true))?;
        let initial = client.snapshot("open".into())?;
        assert_eq!(initial.items.len(), 64);
        assert!(initial.more);
        assert_eq!(core.unread_count(key)?, 76);
        client.apply(Command::Focus(false))?;
        client.apply(Command::Older)?;
        let older = client.snapshot("older".into())?;
        assert_eq!(older.items.len(), 128);
        assert_eq!(older.items[0]["text"], "12");
        append(140)?;
        let next = client.snapshot(String::new())?;
        assert_eq!(next.items.len(), 129);
        assert_eq!(next.items.first(), older.items.first());
        assert_eq!(next.items[128]["text"], "140");
        assert_eq!(core.unread_count(key)?, 77);
        client.apply(Command::Older)?;
        let all = client.snapshot("older".into())?;
        assert_eq!(all.items.len(), 141);
        assert!(!all.more);
        client.apply(Command::Focus(true))?;
        let tail = client.snapshot(String::new())?;
        assert_eq!(core.unread_count(key)?, 0);
        assert_eq!(tail.items, all.items[77..]);
        assert!(tail.more);
        assert_eq!(client.history_len, HISTORY_PAGE);
        assert_eq!(client.oldest, "id-0077");
        client.apply(Command::Focus(false))?;
        client.apply(Command::Older)?;
        let reopened = client.snapshot("older".into())?;
        assert_eq!(reopened.items, all.items[13..]);
        assert!(reopened.more);
        client.apply(Command::Older)?;
        let full = client.snapshot("older".into())?;
        assert_eq!(full.items, all.items);
        assert!(!full.more);
        Ok(())
    }

    #[test]
    fn older_before_visibility_keeps_page_and_only_acks_loaded_rows_on_return() -> Result<()> {
        let (tx, _) = mpsc::channel();
        let mut client = Client::new(PathBuf::new(), tx);
        let core = Arc::new(Core::open(":memory:", "reader")?);
        client.account = Some(core.clone());
        let me = Core::open(":memory:", "sender")?.me()?;
        let key = field(&me, "peer_key");
        for i in 0..150 {
            core.receive(&json!({
                "msg_id":format!("id-{i:04}"),"author_key":key,"text":i.to_string(),
                "timestamp":"2026-03-11T09:10:11.456789Z"
            }))?;
        }
        client.apply(Command::Open(key.into()))?;
        client.apply(Command::Focus(true))?;
        client.snapshot("open".into())?;
        let done = client.apply(Command::Older)?;
        let page = client.snapshot(done)?;
        assert_eq!(page.items.len(), 128);
        assert_eq!(core.unread_count(key)?, 86);
        client.apply(Command::Focus(false))?;
        assert_eq!(client.snapshot(String::new())?.items, page.items);
        client.apply(Command::Focus(true))?;
        let tail = client.snapshot(String::new())?;
        assert_eq!(tail.items, page.items[64..]);
        assert!(tail.more);
        assert_eq!(core.unread_count(key)?, 22);
        assert_eq!(client.snapshot(String::new())?.items, tail.items);
        Ok(())
    }
}
