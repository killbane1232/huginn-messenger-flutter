//! A paired device always gets a separate SQLite file and a new RNS identity.
//! The catalog is atomically replaced only after the new database can be opened.
use crate::settings;
use anyhow::{ensure, Context, Result};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use uuid::Uuid;

#[derive(Default, Clone, Serialize, Deserialize)]
pub struct Catalog {
    pub active: String,
    pub profiles: Vec<Profile>,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct Profile {
    pub id: String,
    pub label: String,
}
impl Catalog {
    // Keep existing notification tokens valid for the original profile.
    // Profile IDs are UUIDs and chat IDs contain no control characters.
    #[cfg(any(target_os = "android", test))]
    pub fn notification_route(&self, chat: &str) -> String {
        if self.active.is_empty() {
            chat.to_owned()
        } else {
            format!("{}\n{chat}", self.active)
        }
    }

    pub fn load(base: &Path) -> Result<Self> {
        let catalog: Self = settings::read(&base.join("profiles.json"))?.unwrap_or_default();
        catalog.path(base, &catalog.active)?;
        Ok(catalog)
    }
    pub fn path(&self, base: &Path, id: &str) -> Result<PathBuf> {
        if id.is_empty() {
            return Ok(base.to_owned());
        }
        let uuid = Uuid::parse_str(id).context("Неверный идентификатор профиля")?;
        ensure!(
            self.profiles.iter().any(|p| p.id == id),
            "Неизвестный профиль"
        );
        Ok(base.join("profiles").join(uuid.to_string()))
    }
    pub fn save(&self, base: &Path) -> Result<()> {
        settings::save(
            &base.join("profiles.json"),
            serde_json::to_vec_pretty(self)?,
        )
    }
    pub fn with_new(&self, current: &str, label: &str) -> Self {
        let mut next = self.clone();
        if next.profiles.is_empty() {
            next.profiles.push(Profile {
                id: String::new(),
                label: current.to_owned(),
            });
        }
        next.active = Uuid::new_v4().to_string();
        next.profiles.push(Profile {
            id: next.active.clone(),
            label: label.to_owned(),
        });
        next
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn notification_opens_only_in_the_sending_profile() {
        let main = Catalog::default();
        let other = main.with_new("first", "second");
        let chat = "contact:ABC/123";
        assert_eq!(main.notification_route(chat), chat);
        assert_ne!(
            other.notification_route(chat),
            main.notification_route(chat)
        );
    }
    #[test]
    fn separate_databases_and_no_path_escape() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = dir.path();
        let initial = Catalog::load(root)?;
        let mut next = initial.with_new("first", "second");
        let target = next.path(root, &next.active)?;
        assert!(target.starts_with(root.join("profiles")));
        assert!(next.path(root, "../other").is_err());
        assert!(next.path(root, &Uuid::new_v4().to_string()).is_err());
        next.save(root)?;
        let restored = Catalog::load(root)?;
        assert_eq!(restored.path(root, &restored.active)?, target);
        next.active.clear();
        next.save(root)?;
        assert_eq!(Catalog::load(root)?.active, "");
        Ok(())
    }
}
