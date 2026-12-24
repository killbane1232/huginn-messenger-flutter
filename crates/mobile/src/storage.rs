//! Local file management. Selection keys never contain filesystem paths.
use crate::client::{field, list};
use anyhow::{bail, ensure, Context, Result};
use huginn_core::Core;
use std::{
    fs,
    path::{Path, PathBuf},
    time::SystemTime,
};

#[derive(Default, Clone, PartialEq, Debug)]
pub struct Item {
    pub id: String,
    pub name: String,
    pub count: u64,
    pub bytes: u64,
    pub selected: bool,
    modified: Option<SystemTime>,
}

#[derive(Default, Clone)]
pub struct Inventory {
    pub copies: bool,
    pub items: Vec<Item>,
}

pub fn size(bytes: u64) -> String {
    if bytes < 1024 {
        format!("{bytes} Б")
    } else if bytes < 1024 * 1024 {
        format!("{:.1} КБ", bytes as f64 / 1024.)
    } else {
        format!("{:.1} МБ", bytes as f64 / 1048576.)
    }
}

// The exporter writes one regular file per private UUID directory. Skip any
// unexpected layout, links, or copies used by other messages as an original.
fn copy_item(core: &Core, path: &Path) -> Result<Option<Item>> {
    let Some(id) = path.file_name().and_then(|s| s.to_str()) else {
        return Ok(None);
    };
    let Ok(uuid) = uuid::Uuid::parse_str(id) else {
        return Ok(None);
    };
    if uuid.to_string() != id || !path.symlink_metadata()?.is_dir() {
        return Ok(None);
    }
    let mut entries = fs::read_dir(path)?;
    let Some(entry) = entries.next() else {
        return Ok(None);
    };
    let entry = entry?;
    if entries.next().is_some() || !entry.file_type()?.is_file() {
        return Ok(None);
    }
    let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
        return Ok(None);
    };
    if core.attachment_uses_path(entry.path().to_str().context("Неизвестный путь")?)?
    {
        return Ok(None);
    }
    let meta = entry.metadata()?;
    Ok(Some(Item {
        id: id.into(),
        name,
        bytes: meta.len(),
        modified: Some(meta.modified()?),
        ..Default::default()
    }))
}

pub(crate) fn copies_dir(root: &Path) -> Result<PathBuf> {
    let dir = root.join("exports");
    match dir.symlink_metadata() {
        Ok(meta) => ensure!(meta.is_dir(), "Неверный каталог копий"),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => fs::create_dir(&dir)?,
        Err(e) => return Err(e.into()),
    }
    Ok(dir)
}

impl Inventory {
    pub fn load(core: &Core, root: &Path, copies: bool) -> Result<Self> {
        let mut items = Vec::new();
        if copies {
            for entry in fs::read_dir(copies_dir(root)?)? {
                if let Some(item) = copy_item(core, &entry?.path())? {
                    items.push(item)
                }
            }
            items.sort_by(|a, b| a.name.cmp(&b.name));
        } else {
            for file in list(&core.personal_chunks()?) {
                items.push(Item {
                    id: field(file, "file_id").into(),
                    name: field(file, "filename").into(),
                    count: file["chunk_count"].as_u64().unwrap_or_default(),
                    bytes: file["chunk_bytes"].as_u64().unwrap_or_default(),
                    ..Default::default()
                });
            }
        }
        Ok(Self { items, copies })
    }
    pub fn toggle(&mut self, id: &str) -> Result<()> {
        if id.is_empty() {
            let yes = self.items.iter().any(|f| !f.selected);
            for item in &mut self.items {
                item.selected = yes;
            }
        } else {
            let item = self
                .items
                .iter_mut()
                .find(|f| f.id == id)
                .context("Неизвестный файл")?;
            item.selected = !item.selected;
        }
        Ok(())
    }
    pub fn clear(&self, core: &Core, root: &Path) -> Result<()> {
        let selected = self.items.iter().filter(|f| f.selected).collect::<Vec<_>>();
        ensure!(!selected.is_empty(), "Выберите файлы");
        if !self.copies {
            return core
                .clear_personal_chunks(&selected.iter().map(|f| f.id.clone()).collect::<Vec<_>>());
        }
        let dir = copies_dir(root)?;
        for item in selected {
            let path = dir.join(&item.id);
            let Some(mut found) = copy_item(core, &path)? else {
                bail!("Обновите список файлов")
            };
            found.selected = true;
            ensure!(*item == found, "Файл изменился. Обновите список");
            fs::remove_file(path.join(&found.name))?;
            let _ = fs::remove_dir(path);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_unchanged_private_copies_are_removed() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = dir.path();
        let core = Core::open(":memory:", "alice")?;
        let exports = copies_dir(root)?;
        let folder = exports.join(uuid::Uuid::new_v4().to_string());
        fs::create_dir(&folder)?;
        let copy = folder.join("copy.txt");
        fs::write(&copy, "hello")?;
        let original = root.join("original.txt");
        fs::write(&original, "original")?;
        #[cfg(unix)]
        std::os::unix::fs::symlink(root, exports.join(uuid::Uuid::new_v4().to_string()))?;
        let mut inventory = Inventory::load(&core, root, true)?;
        assert_eq!(inventory.items.len(), 1);
        assert!(inventory.toggle("../original.txt").is_err());
        inventory.toggle("")?;
        fs::write(&copy, "edited")?;
        assert!(inventory.clear(&core, root).is_err());
        assert_eq!(fs::read(&copy)?, b"edited");
        let mut refreshed = Inventory::load(&core, root, true)?;
        refreshed.toggle("")?;
        refreshed.clear(&core, root)?;
        assert!(!copy.exists());
        assert_eq!(fs::read(original)?, b"original");
        Ok(())
    }
}
