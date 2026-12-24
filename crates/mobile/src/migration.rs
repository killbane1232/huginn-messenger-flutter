//! One-way Flutter upgrade. Only the copy is passed to Core::open, which
//! migrates SQLite in place. A single directory rename publishes the account,
//! RNS identity and UI preferences together. The old app can still reopen the
//! original profile if the update is rolled back.
use crate::settings::{self, Connection, DeviceSettings, Folder, Preferences, StickerPack};
use anyhow::{ensure, Context, Result};
use huginn_core::Core;
use rusqlite::{Connection as Db, OpenFlags, OptionalExtension};
use serde::Deserialize;
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};

const IMPORT: &str = "flutter-profile";
const DB: &str = "huginn.db";
#[cfg(any(test, target_os = "macos"))]
const BUNDLE: &str = "com.huginn.huginnMessenger";

#[cfg(target_os = "macos")]
pub fn packaged_mac() -> Result<bool> {
    Ok(std::env::current_exe()?.ends_with("huginn_messenger.app/Contents/MacOS/huginn_messenger"))
}

#[cfg(any(test, target_os = "macos"))]
pub fn mac_container(home: &Path) -> PathBuf {
    let container = Path::new("Library/Containers").join(BUNDLE).join("Data");
    if home.ends_with(&container) {
        home.to_owned()
    } else {
        home.join(container)
    }
}

struct Flutter {
    documents: PathBuf,
    support: PathBuf,
}

impl Flutter {
    #[cfg(any(test, target_os = "linux"))]
    fn linux(home: &Path, xdg: Option<PathBuf>) -> Result<Option<Self>> {
        // The Flutter DEB used a relative "huginn.db". Desktop launchers
        // normally run in HOME. Never trust a profile from an arbitrary cwd.
        let data = xdg
            .filter(|p| p.is_absolute())
            .unwrap_or_else(|| home.join(".local/share"));
        for id in ["com.example.huginn_messenger", "huginn_messenger"] {
            let support = data.join(id);
            if support.join("frontend.sqlite").try_exists()?
                || support.join("rns/connection.json").try_exists()?
                || support.join("stickers.json").try_exists()?
            {
                return Ok(Some(Self {
                    documents: home.to_owned(),
                    support,
                }));
            }
        }
        Ok(None)
    }

    #[cfg(any(test, target_os = "android"))]
    fn android(files: &Path) -> Option<Self> {
        Some(Self {
            documents: files.parent()?.join("app_flutter"),
            support: files.to_owned(),
        })
    }

    #[cfg(any(test, target_os = "ios"))]
    fn ios(root: &Path) -> Option<Self> {
        let support = root.parent()?;
        Some(Self {
            documents: support.parent()?.parent()?.join("Documents"),
            support: support.to_owned(),
        })
    }

    #[cfg(any(test, target_os = "macos"))]
    fn mac(home: &Path) -> Result<Self> {
        let home = mac_container(home);
        let support = home.join("Library/Application Support");
        let namespaced = support.join(BUNDLE);
        // path_provider Foundation appends the bundle identifier on macOS.
        // Early builds also used Application Support directly.
        let support = if namespaced.join("frontend.sqlite").try_exists()?
            || !support.join("frontend.sqlite").try_exists()?
        {
            namespaced
        } else {
            support
        };
        Ok(Self {
            documents: home.join("Documents"),
            support,
        })
    }
}

/// A configured data directory is isolated from automatic discovery.
/// Desktop development binaries never search the user's Flutter files.
pub fn profile(base: &Path) -> Result<PathBuf> {
    resolve(base, || {
        if std::env::var_os("HUGINN_DATA_DIR").is_some() {
            return Ok(None);
        }
        #[cfg(target_os = "android")]
        return Ok(Flutter::android(base));
        #[cfg(target_os = "ios")]
        return Ok(Flutter::ios(base));
        #[cfg(not(any(target_os = "ios", target_os = "android")))]
        {
            #[cfg(any(target_os = "macos", target_os = "linux"))]
            if base.ends_with(".huginn-rust") {
                if let Some(home) = base.parent() {
                    #[cfg(target_os = "macos")]
                    if packaged_mac()? {
                        return Flutter::mac(home).map(Some);
                    }
                    #[cfg(target_os = "linux")]
                    if std::env::current_exe()?
                        == Path::new("/opt/huginn-messenger/huginn_messenger")
                    {
                        return Flutter::linux(
                            home,
                            std::env::var_os("XDG_DATA_HOME").map(PathBuf::from),
                        );
                    }
                }
            }
            Ok(None)
        }
    })
}

fn resolve(base: &Path, discover: impl FnOnce() -> Result<Option<Flutter>>) -> Result<PathBuf> {
    if base.join(DB).try_exists()? || base.join("profiles.json").try_exists()? {
        return Ok(base.to_owned());
    }
    let destination = base.join(IMPORT);
    if destination.try_exists()? {
        ensure!(
            destination.symlink_metadata()?.is_dir() && regular(&destination.join(DB))?,
            "Не найден ранее перенесённый профиль"
        );
        return Ok(destination);
    }
    let Some(source) = discover()? else {
        return Ok(base.to_owned());
    };
    if !regular(&source.documents.join(DB))? {
        return Ok(base.to_owned());
    }

    fs::create_dir_all(base)?;
    let stage = base.join(format!(".import-{}", uuid::Uuid::new_v4()));
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder.create(&stage)?;
    let result = (|| -> Result<()> {
        source.copy_profile(&stage)?;
        ensure!(
            !base.join(DB).try_exists()?
                && !base.join("profiles.json").try_exists()?
                && !destination.try_exists()?,
            "Профиль уже существует"
        );
        fs::rename(&stage, &destination)?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_dir_all(&stage);
    }
    result.context("Не удалось перенести профиль Flutter. Исходные данные сохранены")?;
    Ok(destination)
}

fn regular(path: &Path) -> Result<bool> {
    match path.symlink_metadata() {
        Ok(meta) => {
            ensure!(meta.is_file(), "Ожидался обычный файл {}", path.display());
            Ok(true)
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e.into()),
    }
}

fn snapshot(source: &Path, destination: &Path) -> Result<Db> {
    // Committed WAL pages may not yet be in the main file. SQLite's backup
    // API takes a consistent snapshot without checkpointing the user's DB.
    let origin = Db::open_with_flags(source, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    origin.busy_timeout(std::time::Duration::from_secs(5))?;
    settings::save(destination, [])?;
    origin.backup("main", destination, None::<fn(rusqlite::backup::Progress)>)?;
    let db = Db::open(destination)?;
    let check: String = db.query_row("PRAGMA quick_check", [], |row| row.get(0))?;
    ensure!(check == "ok", "Повреждена база {}", source.display());
    Ok(db)
}

fn config(db: &Db, key: &str) -> Result<Option<String>> {
    Ok(db
        .query_row("SELECT value FROM config_values WHERE name=?", [key], |r| {
            r.get(0)
        })
        .optional()?)
}

impl Flutter {
    fn copy_profile(&self, stage: &Path) -> Result<()> {
        let db_path = stage.join(DB);
        let db = snapshot(&self.documents.join(DB), &db_path)?;
        // Do not let Core initialize a new key or username for a broken copy.
        let keys = config(&db, "crypto_keys")?.context("Отсутствуют ключи аккаунта")?;
        let login = config(&db, "username")?
            .filter(|s| !s.is_empty())
            .context("Отсутствует имя аккаунта")?;
        let messages: i64 = db.query_row("SELECT count(*) FROM messages", [], |r| r.get(0))?;
        drop(db);
        let core = Core::open(&db_path, "")?;
        let me = core.me()?;
        ensure!(me["username"] == login, "Имя аккаунта изменилось");
        let peer = me["peer_key"]
            .as_str()
            .context("Нет идентификатора аккаунта")?;
        drop(core);
        let mut db = Db::open(&db_path)?;
        ensure!(
            config(&db, "crypto_keys")?.as_ref() == Some(&keys),
            "Ключи аккаунта изменились"
        );
        let copied: i64 = db.query_row("SELECT count(*) FROM messages", [], |r| r.get(0))?;
        ensure!(messages == copied, "Скопированы не все сообщения");

        let rns = stage.join("rns");
        fs::create_dir(&rns)?;
        let identity = self.documents.join("huginn.db.rns/identity");
        if regular(&identity)? {
            let raw = fs::read(identity)?;
            ensure!(raw.len() == 64, "Повреждён ключ устройства RNS");
            settings::save(&rns.join("huginn.identity"), raw)?;
        }
        let connection = self.support.join("rns/connection.json");
        if regular(&connection)? {
            let saved = fs::read(connection)?;
            let _: Connection = serde_json::from_slice(&saved)?;
            settings::save(&rns.join("connection.json"), saved)?;
        }

        let mut prefs = Preferences::default();
        let mut device = DeviceSettings::default();
        let frontend = self.support.join("frontend.sqlite");
        if regular(&frontend)? {
            let copy = stage.join("frontend.sqlite");
            let ui = snapshot(&frontend, &copy)?;
            let version: i64 = ui.query_row("PRAGMA user_version", [], |r| r.get(0))?;
            ensure!(
                (1..=2).contains(&version),
                "Неизвестная версия данных интерфейса Flutter"
            );
            prefs.sticker_packs = Some(stickers(&ui)?);
            if version == 2 {
                device = appearance(&ui)?;
                if let Some(scope) = self.scope(&ui, &db, &login, peer)? {
                    prefs.folders = folders(&ui, &scope)?;
                    import_unread(&ui, &scope, &mut db, &mut prefs)?;
                }
            }
            drop(ui);
            fs::remove_file(copy)?;
        } else {
            let legacy = self.support.join("stickers.json");
            if regular(&legacy)? {
                #[derive(Deserialize)]
                struct Library {
                    version: u8,
                    categories: Vec<StickerPack>,
                }
                let packs: Library = serde_json::from_slice(&fs::read(legacy)?)?;
                ensure!(packs.version == 1, "Неизвестная версия стикеров");
                prefs.sticker_packs = Some(packs.categories);
            }
        }
        prefs.dark = device.theme == 2;
        settings::save(
            &stage.join("preferences.json"),
            serde_json::to_vec_pretty(&prefs)?,
        )?;
        settings::save(
            &stage.join("device.json"),
            serde_json::to_vec_pretty(&device)?,
        )?;
        drop(db);
        let reopened = Core::open(db_path, "")?;
        ensure!(reopened.me()? == me, "Не удалось проверить профиль");
        reopened.chats()?;
        Ok(())
    }

    // Mirror FrontendCache.scopeFor and migrateCache. Never pick an unrelated
    // account's folders even if it is the only one with a cached folder list.
    fn scope(&self, ui: &Db, db: &Db, login: &str, peer: &str) -> Result<Option<String>> {
        let mut paths = vec![self.documents.join(DB)];
        if let Some(config) = config(db, "rns_config")? {
            // iOS may change the sandbox UUID during an update. This old path
            // participates in the hash only, never in filesystem operations.
            if let Some(home) = config.strip_suffix("/Library/Application Support/rns/config") {
                paths.push(Path::new(home).join("Documents").join(DB));
            }
        }
        if self.documents.ends_with("app_flutter") {
            paths.push(PathBuf::from(
                "/data/data/com.example.huginn_messenger/app_flutter/huginn.db",
            ));
        }

        let mut previous = Vec::new();
        if let Some(id) = config(db, "peer_id")?.filter(|s| !s.is_empty()) {
            previous.push(id);
        }
        if let Some(raw) = config(db, "legacy_device")? {
            let legacy: Value = serde_json::from_str(&raw)?;
            if legacy["peer_key"] == peer {
                if let Some(id) = legacy["peer_id"].as_str().filter(|s| !s.is_empty()) {
                    previous.push(id.to_owned());
                }
            }
        }

        let current: Vec<_> = paths
            .iter()
            .map(|p| scope_key(p, peer, login))
            .collect::<Result<_>>()?;
        for key in &current {
            if has_cache(ui, key)? {
                return Ok(Some(key.clone()));
            }
        }
        for id in previous {
            for path in &paths {
                let key = scope_key(path, &id, login)?;
                if !has_cache(ui, &key)? {
                    continue;
                }
                let owner = cache(ui, &format!("legacy-owner:{key}"), "account_owner")?;
                if owner.is_none_or(|value| current.contains(&value)) {
                    return Ok(Some(key));
                }
            }
        }
        Ok(None)
    }
}

fn scope_key(path: &Path, id: &str, login: &str) -> Result<String> {
    let encoded = serde_json::to_vec(&[path.to_str().context("Некорректный путь")?, id, login])?;
    Ok(format!("{:x}", Sha256::digest(encoded)))
}

fn cache(db: &Db, scope: &str, key: &str) -> Result<Option<String>> {
    Ok(db
        .query_row(
            "SELECT value FROM frontend_cache WHERE scope=? AND key=?",
            [scope, key],
            |r| r.get(0),
        )
        .optional()?)
}

fn has_cache(db: &Db, scope: &str) -> Result<bool> {
    Ok(db.query_row(
        "SELECT EXISTS(SELECT 1 FROM frontend_cache WHERE scope=?)",
        [scope],
        |r| r.get(0),
    )?)
}

fn stickers(ui: &Db) -> Result<Vec<StickerPack>> {
    let mut categories = ui.prepare("SELECT id,name FROM sticker_categories ORDER BY position")?;
    let mut stickers =
        ui.prepare("SELECT text FROM stickers WHERE category_id=? ORDER BY position")?;
    let mut packs = Vec::new();
    let mut rows = categories.query([])?;
    while let Some(row) = rows.next()? {
        let id: i64 = row.get(0)?;
        packs.push(StickerPack {
            name: row.get(1)?,
            stickers: stickers
                .query_map([id], |r| r.get(0))?
                .collect::<rusqlite::Result<_>>()?,
        });
    }
    Ok(packs)
}

fn folders(ui: &Db, scope: &str) -> Result<Vec<Folder>> {
    #[derive(Deserialize)]
    struct Library {
        version: u8,
        folders: Vec<Folder>,
    }
    let Some(value) = cache(ui, scope, "chat_folders")? else {
        return Ok(Vec::new());
    };
    let library: Library = serde_json::from_str(&value)?;
    ensure!(library.version == 1, "Неизвестная версия папок чатов");
    Ok(library.folders)
}

fn appearance(db: &Db) -> Result<DeviceSettings> {
    let theme = match cache(db, "appearance", "theme")?.as_deref() {
        Some("light") => 1,
        Some("dark") => 2,
        _ => 0,
    };
    let argb = cache(db, "appearance", "accent")?.and_then(|s| s.parse::<u32>().ok());
    let accent = [
        0xff2a9ef4, 0xff6366f1, 0xff9c59d1, 0xffe65186, 0xffe58724, 0xff219b74,
    ]
    .iter()
    .position(|&n| Some(n) == argb)
    .unwrap_or_default() as u8;
    Ok(DeviceSettings {
        theme,
        accent,
        colorful_menu: cache(db, "appearance", "colorful_menu")?.as_deref() != Some("false"),
        previews: cache(db, "device_settings", "notification_previews")?.as_deref() == Some("true"),
        send_on_enter: cache(db, "device_settings", "send_on_enter")?
            .and_then(|s| s.parse().ok())
            .unwrap_or_else(|| DeviceSettings::default().send_on_enter),
    })
}

fn import_unread(ui: &Db, scope: &str, db: &mut Db, prefs: &mut Preferences) -> Result<()> {
    if let Some(raw) = cache(ui, scope, "notified_messages")? {
        prefs.previous_alerts = serde_json::from_str(&raw)?;
    }
    // Older Flutter stored just a boolean per chat. Preserve the marker
    // without replacing existing per-message acknowledgements or counters.
    let Some(raw) = cache(ui, scope, "unread_chats")? else {
        return Ok(());
    };
    let unread: Vec<String> = serde_json::from_str(&raw)?;
    let hidden: Vec<String> =
        serde_json::from_str(&cache(ui, scope, "hidden_chats")?.unwrap_or_else(|| "[]".into()))?;
    let tx = db.transaction()?;
    for id in unread {
        if hidden.contains(&id) {
            continue;
        }
        let marker: Option<String> = tx.query_row(
            "INSERT OR IGNORE INTO notification_inbox(message_uid)
             SELECT message_uid FROM messages WHERE chat_id=?1
             AND NOT EXISTS(SELECT 1 FROM hidden_chats WHERE chat_id=?1)
             AND NOT EXISTS(SELECT 1 FROM notification_inbox JOIN messages USING(message_uid) WHERE chat_id=?1)
             AND coalesce(json_extract(data,'$.hidden'),0)=0 AND json_extract(data,'$.callback_query') IS NULL
             ORDER BY created_at DESC,message_uid DESC LIMIT 1 RETURNING message_uid", [&id], |r|r.get(0)).optional()?;
        if let Some(marker) = marker {
            prefs.previous_alerts.insert(marker);
        }
    }
    tx.commit()?;
    Ok(())
}

#[cfg(test)]
mod tests;

#[cfg(all(test, target_os = "macos"))]
mod upgrade_fixture;
