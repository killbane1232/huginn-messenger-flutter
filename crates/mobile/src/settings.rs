use anyhow::{bail, ensure, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::{Deserialize, Serialize};
use std::fs;
use std::net::IpAddr;
use std::path::Path;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Connection {
    pub destination: String,
    pub host: String,
    pub port: u16,
    pub mode: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub node_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub node_latency_ms: Option<u64>,
}

impl Default for Connection {
    fn default() -> Self {
        Self {
            destination: String::new(),
            host: String::new(),
            port: 4242,
            mode: "tcp".into(),
            node_name: None,
            node_latency_ms: None,
        }
    }
}
impl Connection {
    pub fn from_input(destination: &str, host: &str, port: &str, auto: bool) -> Result<Self> {
        let host = host.trim().to_owned();
        let id = destination
            .trim()
            .strip_prefix("rns://")
            .unwrap_or(destination.trim());
        let mode = match (auto, host.is_empty()) {
            (true, true) => "auto",
            (true, false) => "autoAndTcp",
            (false, false) => "tcp",
            _ => bail!("Укажите TCP-узел или включите поиск в локальной сети"),
        };
        let settings = Self {
            destination: format!("rns://{}", id.to_ascii_lowercase()),
            port: if host.is_empty() || port.trim().is_empty() {
                4242
            } else {
                port.trim().parse().context("Укажите порт от 1 до 65535")?
            },
            host,
            mode: mode.to_owned(),
            ..Self::default()
        };
        settings.config()?;
        Ok(settings)
    }

    pub fn auto(&self) -> bool {
        matches!(self.mode.as_str(), "auto" | "autoAndTcp" | "autoAndPublic")
    }

    pub fn config(&self) -> Result<String> {
        ensure!(
            matches!(
                self.mode.as_str(),
                "tcp" | "auto" | "autoAndTcp" | "publicNode" | "autoAndPublic"
            ),
            "Неизвестный режим сети"
        );
        let hash = self.destination.strip_prefix("rns://").unwrap_or("");
        ensure!(
            hash.len() == 32 && hash.bytes().all(|b| b.is_ascii_hexdigit()),
            "Muninn ожидает адрес rns:// и 32 шестнадцатеричные цифры"
        );
        let mut s = String::from(
            "[reticulum]\n  share_instance = No\n  enable_transport = No\n[interfaces]\n",
        );
        if self.auto() {
            s.push_str("  [[Huginn Auto]]\n    type = AutoInterface\n    enabled = Yes\n    group_id = reticulum\n    discovery_scope = link\n    watch_interfaces = Yes\n");
        }
        if self.mode != "auto" {
            let host = &self.host;
            ensure!(self.port > 0, "Некорректный порт");
            let valid = host.parse::<IpAddr>().is_ok()
                || (host.len() <= 253
                    && host.split('.').all(|label| {
                        (1..=63).contains(&label.len())
                            && !label.starts_with('-')
                            && !label.ends_with('-')
                            && label
                                .bytes()
                                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
                    }));
            ensure!(valid, "Нужен адрес TCP-узла без схемы URL и порта");
            s.push_str(&format!("  [[Huginn TCP]]\n    type = TCPClientInterface\n    enabled = Yes\n    target_host = {host}\n    target_port = {}\n",self.port));
        }
        Ok(s)
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Preferences {
    pub dark: bool,
    pub notifications: bool,
    // Already displayed by Flutter, or used only to restore an unread badge.
    #[serde(skip_serializing_if = "std::collections::BTreeSet::is_empty")]
    pub previous_alerts: std::collections::BTreeSet<String>,
    pub folders: Vec<Folder>,
    pub custom_stickers: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sticker_packs: Option<Vec<StickerPack>>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct StickerPack {
    pub name: String,
    pub stickers: Vec<String>,
}

#[derive(Debug, Default)]
pub struct StickerChange {
    pub action: String,
    pub source: String,
    pub index: i32,
    pub text: String,
    pub target: String,
    pub create: bool,
}

impl Preferences {
    // None means legacy flat collection. Some([]) is an intentionally empty library.
    pub fn packs(&self) -> std::borrow::Cow<'_, [StickerPack]> {
        if let Some(packs) = &self.sticker_packs {
            return std::borrow::Cow::Borrowed(packs);
        }
        #[derive(Deserialize)]
        struct BuiltIn {
            categories: Vec<StickerPack>,
        }
        static DEFAULT: std::sync::OnceLock<Vec<StickerPack>> = std::sync::OnceLock::new();
        let packs = DEFAULT.get_or_init(|| {
            serde_json::from_str::<BuiltIn>(include_str!("../resources/default_stickers.json"))
                .expect("bundled sticker pack")
                .categories
        });
        if self.custom_stickers.is_empty() {
            return std::borrow::Cow::Borrowed(packs);
        }
        let mut initial = packs.clone();
        initial.insert(
            0,
            StickerPack {
                name: "Свои".into(),
                stickers: self.custom_stickers.clone(),
            },
        );
        std::borrow::Cow::Owned(initial)
    }

    pub fn update_stickers(&mut self, edit: &StickerChange) -> Result<String> {
        let mut packs = self.packs().into_owned();
        let find = |name: &str| {
            packs
                .iter()
                .position(|p| p.name == name)
                .context("Папка не найдена")
        };
        let target = edit.target.trim();
        let src = if edit.action == "pack-new" || edit.action == "pack-add" {
            None
        } else {
            Some(find(&edit.source)?)
        };
        let destination = if edit.create || edit.action == "pack-new" {
            ensure!(
                !target.is_empty()
                    && target.chars().count() <= 48
                    && !target.chars().any(char::is_control),
                "Введите название папки до 48 символов"
            );
            ensure!(
                !packs
                    .iter()
                    .any(|p| p.name.to_lowercase() == target.to_lowercase()),
                "Папка с таким названием уже есть"
            );
            packs.push(StickerPack {
                name: target.into(),
                stickers: Vec::new(),
            });
            packs.len() - 1
        } else if matches!(
            edit.action.as_str(),
            "pack-move" | "pack-merge" | "pack-add"
        ) {
            find(target)?
        } else {
            src.context("Папка не найдена")?
        };
        let mut chosen = packs[destination].name.clone();
        let index = usize::try_from(edit.index).unwrap_or(usize::MAX);
        match edit.action.as_str() {
            "pack-new" => {}
            "pack-add" | "pack-edit" => {
                let stickers = &mut packs[destination].stickers;
                ensure!(
                    !edit.text.trim().is_empty() && edit.text.chars().count() <= 4096,
                    "Введите стикер до 4096 символов"
                );
                ensure!(
                    !stickers
                        .iter()
                        .enumerate()
                        .any(|(i, s)| s == &edit.text && (edit.action == "pack-add" || i != index)),
                    "Этот стикер уже есть в папке"
                );
                if edit.action == "pack-edit" {
                    *stickers.get_mut(index).context("Стикер не найден")? = edit.text.clone();
                } else {
                    stickers.push(edit.text.clone());
                }
            }
            "pack-delete" | "pack-move" => {
                let source = src.context("Папка не найдена")?;
                let list = &mut packs[source].stickers;
                ensure!(index < list.len(), "Стикер не найден");
                let text = list.remove(index);
                if edit.action == "pack-move" {
                    ensure!(source != destination, "Выберите другую папку");
                    let target = &mut packs[destination].stickers;
                    ensure!(!target.contains(&text), "Этот стикер уже есть в папке");
                    target.push(text);
                }
            }
            "pack-drop" | "pack-merge" => {
                let source = src.context("Папка не найдена")?;
                if edit.action == "pack-merge" {
                    ensure!(source != destination, "Выберите другую папку");
                    let stickers = std::mem::take(&mut packs[source].stickers);
                    packs[destination].stickers.extend(stickers);
                }
                packs.remove(source);
                if edit.action == "pack-drop" {
                    chosen = packs
                        .get(source)
                        .or_else(|| packs.last())
                        .map(|p| p.name.clone())
                        .unwrap_or_default();
                }
            }
            "pack-up" | "pack-down" => {
                let next = if edit.action == "pack-up" {
                    destination.saturating_sub(1)
                } else {
                    (destination + 1).min(packs.len() - 1)
                };
                packs.swap(destination, next);
                chosen.clear(); // Keep the currently selected name after reordering.
            }
            _ => bail!("Неизвестная операция со стикерами"),
        }
        self.custom_stickers = packs
            .iter()
            .find(|p| p.name == "Свои")
            .map(|p| p.stickers.clone())
            .unwrap_or_default();
        self.sticker_packs = Some(packs);
        Ok(chosen)
    }
}
/// Appearance, keyboard and lock screen privacy follow the device across profiles.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct DeviceSettings {
    pub theme: u8,
    pub accent: u8,
    pub colorful_menu: bool,
    pub send_on_enter: bool,
    pub previews: bool,
}

impl Default for DeviceSettings {
    fn default() -> Self {
        Self {
            theme: 0,
            accent: 0,
            colorful_menu: true,
            send_on_enter: !cfg!(any(target_os = "android", target_os = "ios")),
            // Existing installations never displayed message text on the lock screen.
            previews: false,
        }
    }
}

impl DeviceSettings {
    pub fn load(base: &Path, legacy_dark: bool) -> Result<Self> {
        let value: Self = read(&base.join("device.json"))?.unwrap_or_else(|| Self {
            theme: if legacy_dark { 2 } else { 0 },
            ..Self::default()
        });
        ensure!(
            value.theme <= 2 && value.accent < 6,
            "Некорректное оформление"
        );
        Ok(value)
    }

    pub fn change(&mut self, base: &Path, kind: &str, value: &str) -> Result<()> {
        let mut next = self.clone();
        match kind {
            "dark" => next.theme = if self.theme == 2 { 1 } else { 2 },
            "theme" => next.theme = value.parse()?,
            "accent" => next.accent = value.parse()?,
            "colorful" => next.colorful_menu = !self.colorful_menu,
            "send-enter" => next.send_on_enter = !self.send_on_enter,
            "previews" => next.previews = !self.previews,
            _ => bail!("Неизвестный параметр"),
        }
        ensure!(
            next.theme <= 2 && next.accent < 6,
            "Некорректное оформление"
        );
        save(&base.join("device.json"), serde_json::to_vec_pretty(&next)?)?;
        *self = next;
        Ok(())
    }
}

pub fn notification_body(message: &serde_json::Value, previews: bool) -> String {
    let text = message["text"].as_str().unwrap_or_default();
    if !previews || message["hidden"] == true {
        return "Новое сообщение".into();
    }
    if message["group_invitation"].is_object() || text.starts_with("__group_invite__:") {
        return "Приглашение в группу".into();
    }
    // Hide the entire preview if a spoiler is present, including incomplete markup.
    if text.contains("||") {
        return "[Спойлер]".into();
    }
    if text.trim().is_empty() {
        return if message["files"].as_array().is_some_and(|f| !f.is_empty()) {
            "[Файл]"
        } else {
            "Новое сообщение"
        }
        .into();
    }
    text.trim()
        .chars()
        .take(160)
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect()
}
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Folder {
    pub name: String,
    pub chat_ids: Vec<String>,
    #[serde(default, rename = "type")]
    pub kind: FolderKind,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum FolderKind {
    #[default]
    Custom,
    Unread,
    Personal,
    Groups,
}

impl Folder {
    pub fn custom(&self) -> bool {
        self.kind == FolderKind::Custom
    }

    pub fn contains(&self, id: &str, group: bool, unread: bool) -> bool {
        match self.kind {
            FolderKind::Custom => self.chat_ids.iter().any(|key| key == id),
            FolderKind::Unread => unread,
            FolderKind::Personal => !group,
            FolderKind::Groups => group,
        }
    }
}

pub fn read<T: serde::de::DeserializeOwned>(path: &Path) -> Result<Option<T>> {
    match fs::read(path) {
        Ok(b) => {
            Ok(Some(serde_json::from_slice(&b).with_context(|| {
                format!("Некорректный файл {}", path.display())
            })?))
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}

pub fn save(path: &Path, data: impl AsRef<[u8]>) -> Result<()> {
    use std::io::Write;
    let tmp = path.with_extension(format!("{}.tmp", uuid::Uuid::new_v4()));
    let mut options = fs::OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(&tmp)?;
    let result = (|| -> Result<()> {
        file.write_all(data.as_ref())?;
        file.sync_all()?;
        fs::rename(&tmp, path)?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
}

pub fn peer_link(key: &str) -> String {
    format!("huginn://peer/{}", urlencoding::encode(key))
}

pub fn parse_peer(input: &str) -> Result<String> {
    let input = input.trim();
    ensure!(input.len() <= 4096, "Слишком длинная ссылка");
    let key = if let Some(value) = input.strip_prefix("huginn://peer/") {
        ensure!(!value.contains(['/', '?', '#']), "Некорректная ссылка");
        urlencoding::decode(value)?.into_owned()
    } else {
        input.to_owned()
    };
    let (login, sign) = key
        .split_once(':')
        .context("Вставьте ссылку на контакт или логин с ключом")?;
    ensure!(
        !login.is_empty()
            && login.trim() == login
            && !login.chars().any(char::is_control)
            && key.len() <= 1024,
        "Некорректное имя"
    );
    ensure!(
        STANDARD.decode(sign).is_ok_and(|bytes| bytes.len() == 32),
        "Нужен открытый ключ контакта"
    );
    Ok(key)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn device_preferences_survive_reopen_and_reject_invalid_values() -> Result<()> {
        let root = tempfile::tempdir()?;
        let base = root.path();
        let mut d = DeviceSettings::load(base, true)?;
        assert_eq!(d.theme, 2);
        assert!(!d.previews && d.colorful_menu && d.send_on_enter);
        for (kind, value) in [
            ("theme", "1"),
            ("accent", "5"),
            ("colorful", ""),
            ("previews", ""),
            ("send-enter", ""),
        ] {
            d.change(base, kind, value)?;
        }
        assert!(d.previews && !d.colorful_menu && !d.send_on_enter);
        assert_eq!((d.theme, d.accent), (1, 5));
        assert!(d.change(base, "accent", "6").is_err());
        assert!(d.change(base, "theme", "3").is_err());
        assert_eq!(DeviceSettings::load(base, true)?, d);
        Ok(())
    }
    #[test]
    fn notification_previews_hide_sensitive_content() {
        use serde_json::json;
        let m = json!({"text":"Привет","files":[{"filename":"private.jpg"}]});
        assert_eq!(notification_body(&m, false), "Новое сообщение");
        assert_eq!(notification_body(&m, true), "Привет");
        assert_eq!(
            notification_body(&json!({"text":"часть ||скрыто||"}), true),
            "[Спойлер]"
        );
        assert_eq!(
            notification_body(&json!({"files":[{"filename":"private.jpg"}]}), true),
            "[Файл]"
        );
        assert_eq!(
            notification_body(&json!({"text":"__group_invite__:secret"}), true),
            "Приглашение в группу"
        );
    }
    #[test]
    fn peer_round_trip() {
        let key = format!("Маша:{}", STANDARD.encode([255; 32]));
        assert_eq!(parse_peer(&peer_link(&key)).unwrap(), key);
        for bad in [
            "huginn://peer/bad%3Akey",
            "x:abcd",
            "x:x\n",
            "huginn://peer/a?x",
        ] {
            assert!(parse_peer(bad).is_err());
        }
    }
    #[test]
    fn no_config_injection() {
        let dest = "0".repeat(32);
        for host in ["a\nenabled=Yes", "example.org:42", "a#b", "[::1]", ""] {
            assert!(Connection::from_input(&dest, host, "42", false).is_err());
        }
        for host in ["192.168.0.1", "::1", "node.example.org"] {
            let settings = Connection::from_input(&dest, host, "4242", true).unwrap();
            let text = settings.config().unwrap();
            assert!(text.contains("AutoInterface") && text.contains("TCPClientInterface"));
        }
        assert!(Connection::from_input(&dest, "", "", true).is_ok());
    }
}
