#[cfg(target_os = "android")]
pub use crate::android::{background, network, notify, pick, request_notifications, scan, share};
#[cfg(target_os = "android")]
pub use crate::android::{install_update, notify_update, update_dir};
#[cfg(target_os = "ios")]
pub use crate::ios::{data_root, notify, pick, request_notifications, scan, share};
#[cfg(not(target_os = "android"))]
pub fn network(_: bool, _: bool) {}
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn notify(_: &str, _: &str, _: &str) -> bool {
    false
}
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn request_notifications() {}
#[cfg(not(target_os = "android"))]
pub fn background() {}
#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub fn data_root() -> anyhow::Result<std::path::PathBuf> {
    use anyhow::Context;
    if let Some(path) = std::env::var_os("HUGINN_DATA_DIR") {
        return Ok(path.into());
    }
    let home = std::env::home_dir().context("Set HUGINN_DATA_DIR")?;
    // macOS may pass the container as HOME, or return the account's home
    // via getpwuid when HOME is absent. Both must resolve to the same data.
    #[cfg(target_os = "macos")]
    let home = if crate::migration::packaged_mac()? {
        crate::migration::mac_container(&home)
    } else {
        home
    };
    Ok(home.join(".huginn-rust"))
}
#[cfg(target_os = "macos")]
pub use desktop::{init_update_notifications, open_security_settings};
#[cfg(any(target_os = "macos", target_os = "linux"))]
pub use desktop::{install_update, notify_update, pick, share, update_dir};

#[cfg(not(any(target_os = "android", target_os = "macos", target_os = "linux")))]
pub fn update_dir() -> anyhow::Result<std::path::PathBuf> {
    anyhow::bail!("Обновление на этой платформе недоступно")
}

#[cfg(not(any(target_os = "android", target_os = "macos", target_os = "linux")))]
pub fn install_update(_: &std::path::Path) -> anyhow::Result<bool> {
    anyhow::bail!("Обновление на этой платформе недоступно")
}

#[cfg(not(any(
    target_os = "ios",
    target_os = "android",
    target_os = "macos",
    target_os = "linux"
)))]
pub fn pick(_multiple: bool) -> anyhow::Result<()> {
    if let Some(path) = std::env::var_os("HUGINN_PICK_FILE") {
        crate::picked(vec![path.into()], 0);
        return Ok(());
    }
    anyhow::bail!("Выбор файлов на этой платформе недоступен")
}
#[cfg(not(any(
    target_os = "ios",
    target_os = "android",
    target_os = "macos",
    target_os = "linux"
)))]
pub fn share(path: &std::path::Path) -> anyhow::Result<()> {
    let path = path.display().to_string();
    crate::dispatch(move |app| {
        app.ui.set_notice(format!("Сохранено в {path}").into());
        Ok(())
    });
    Ok(())
}
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn scan() -> anyhow::Result<()> {
    anyhow::bail!("Камера доступна на телефоне")
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
mod desktop {
    use anyhow::{ensure, Context, Result};
    use std::{
        fs::{self, File, OpenOptions},
        io,
        os::unix::fs::{DirBuilderExt, OpenOptionsExt},
        path::{Path, PathBuf},
    };

    #[cfg(target_os = "macos")]
    pub use mac::{init_update_notifications, notify_update, open_security_settings};

    pub fn update_dir() -> Result<PathBuf> {
        private_cache(&super::data_root()?.join("updates"))
    }

    fn private_cache(dir: &Path) -> Result<PathBuf> {
        use std::os::unix::fs::PermissionsExt;
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir)?;
        let meta = dir.symlink_metadata()?;
        ensure!(
            meta.is_dir() && meta.permissions().mode() & 0o077 == 0,
            "Небезопасный каталог обновлений"
        );
        Ok(std::path::absolute(dir)?)
    }

    fn check_package(dir: &Path, path: &Path) -> Result<()> {
        let extension = if cfg!(target_os = "macos") {
            "pkg"
        } else {
            "deb"
        };
        ensure!(
            path.parent() == Some(dir) && path.extension().is_some_and(|ext| ext == extension),
            "Неверный путь к пакету обновления"
        );
        let meta = path.symlink_metadata()?;
        ensure!(
            meta.is_file() && meta.len() > 0,
            "Пакет обновления недоступен"
        );
        Ok(())
    }

    // Called on the download worker after the caller has verified the digest.
    // Keep the package on disk: the installer can continue reading it.
    pub fn install_update(path: &Path) -> Result<bool> {
        check_package(&update_dir()?, path)?;
        #[cfg(target_os = "macos")]
        mac::install(path)?;
        #[cfg(target_os = "linux")]
        {
            let status = std::process::Command::new("xdg-open")
                .arg(path)
                .status()
                .context("Не удалось запустить xdg-open")?;
            ensure!(
                status.success(),
                "Не удалось открыть установщик. Откройте пакет вручную: {}",
                path.display()
            );
        }
        Ok(true)
    }

    #[cfg(target_os = "linux")]
    pub fn notify_update(version: &str) -> Result<()> {
        use std::process::{Command, Stdio};
        let child = Command::new("notify-send")
            .args([
                "--app-name=Huginn Messenger",
                "--icon=/opt/huginn-messenger/data/icon.png",
                "--action=default=Открыть обновления",
                "--expire-time=15000",
                "Доступно обновление",
            ])
            .arg(format!(
                "Доступна версия Huginn {version}. Нажмите, чтобы открыть обновления в настройках."
            ))
            .stdout(Stdio::piped())
            .spawn()
            .context("Не удалось запустить notify-send")?;
        // --action keeps notify-send alive until the user clicks or dismisses
        // the notification. Don't stall update checks while waiting for it.
        std::thread::Builder::new()
            .name("huginn-update-notice".into())
            .spawn(move || {
                if let Ok(output) = child.wait_with_output() {
                    if output.status.success() && output.stdout.trim_ascii() == b"default" {
                        crate::open_updates();
                    }
                }
            })?;
        Ok(())
    }

    // Access to a selected document can end with the native dialog or the
    // current process. Keep a private local copy for offline sends and retries.
    // The existing storage inventory can reclaim copies no longer referenced.
    struct Selection(PathBuf);

    impl Drop for Selection {
        fn drop(&mut self) {
            if let Some(dir) = self.0.parent() {
                let _ = fs::remove_file(&self.0);
                let _ = fs::remove_dir(dir);
            }
        }
    }

    fn import(dir: &Path, source: &Path, multiple: bool) -> Result<Selection> {
        ensure!(
            source.symlink_metadata()?.is_file(),
            "Выберите обычный файл"
        );
        let name = source
            .file_name()
            .and_then(|v| v.to_str())
            .context("Неверное имя файла")?;
        let mut reader = File::open(source)?;
        let metadata = reader.metadata()?;
        ensure!(metadata.is_file(), "Выберите обычный файл");
        ensure!(
            multiple || metadata.len() <= 65_536,
            "Слишком большой файл настроек"
        );
        let folder = dir.join(uuid::Uuid::new_v4().to_string());
        fs::DirBuilder::new().mode(0o700).create(&folder)?;
        let staged = Selection(folder.join(name));
        let mut output = OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(&staged.0)?;
        ensure!(
            io::copy(&mut reader, &mut output)? == metadata.len(),
            "Выбранный файл изменился"
        );
        output.sync_all()?;
        Ok(staged)
    }

    fn selected(paths: Vec<PathBuf>, multiple: bool) {
        if paths.is_empty() {
            crate::picked(vec![], 0);
            return;
        }
        let Ok(root) = super::data_root().and_then(|root| crate::storage::copies_dir(&root)) else {
            crate::picked(vec![], paths.len());
            return;
        };
        let mut copies: Vec<_> = paths
            .iter()
            .filter_map(|path| import(&root, path, multiple).ok())
            .collect();
        let failures = paths.len() - copies.len();
        crate::dispatch(move |app| {
            let files = copies.iter().map(|copy| copy.0.clone()).collect();
            let result = app.finish_pick(files, failures);
            // Settings imports and results for a chat that has since been
            // closed are discarded. Keep only the files in the active draft.
            for copy in &mut copies {
                if app.files.contains(&copy.0) {
                    copy.0.clear();
                }
            }
            result
        });
    }

    fn exported(success: bool) {
        crate::dispatch(move |app| {
            ensure!(success, "Не удалось сохранить копию файла");
            app.ui.set_notice("Копия сохранена".into());
            Ok(())
        });
    }

    pub fn pick(multiple: bool) -> Result<()> {
        if let Some(path) = std::env::var_os("HUGINN_PICK_FILE") {
            crate::picked(vec![path.into()], 0);
            return Ok(());
        }
        #[cfg(target_os = "macos")]
        mac::pick(multiple);
        #[cfg(target_os = "linux")]
        std::thread::Builder::new()
            .name("huginn-picker".into())
            .spawn(move || {
                let files = if multiple {
                    rfd::FileDialog::new()
                        .set_title("Выберите файлы")
                        .pick_files()
                        .unwrap_or_default()
                } else {
                    rfd::FileDialog::new()
                        .set_title("Импорт настроек")
                        .pick_file()
                        .into_iter()
                        .collect()
                };
                selected(files, multiple);
            })?;
        Ok(())
    }

    pub fn share(path: &Path) -> Result<()> {
        ensure!(path.symlink_metadata()?.is_file(), "Файл недоступен");
        #[cfg(target_os = "macos")]
        mac::save(path)?;
        #[cfg(target_os = "linux")]
        {
            let path = path.to_owned();
            std::thread::Builder::new()
                .name("huginn-export".into())
                .spawn(move || {
                    let name = path
                        .file_name()
                        .and_then(|s| s.to_str())
                        .unwrap_or("attachment");
                    let target = rfd::FileDialog::new()
                        .set_title("Сохранить копию")
                        .set_file_name(name)
                        .save_file();
                    if let Some(target) = target {
                        exported(save_copy(&path, &target).is_ok());
                    }
                })?;
        }
        Ok(())
    }

    #[cfg(any(target_os = "linux", test))]
    fn save_copy(source: &Path, target: &Path) -> Result<()> {
        use std::os::unix::fs::MetadataExt;
        // The portal has confirmed replacement. Leave the old copy intact
        // until writing and syncing the new one succeeds.
        let mut input = File::open(source)?;
        let meta = input.metadata()?;
        ensure!(meta.is_file(), "Файл недоступен");
        if let Ok(existing) = target.symlink_metadata() {
            ensure!(existing.is_file(), "Неверный путь");
            ensure!(
                (meta.dev(), meta.ino()) != (existing.dev(), existing.ino()),
                "Выберите другой файл"
            );
        }
        let dir = target.parent().context("Неверный путь")?;
        let temp = dir.join(format!(".huginn-{}.tmp", uuid::Uuid::new_v4()));
        let mut output = OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(&temp)?;
        let result = (|| -> Result<()> {
            ensure!(
                io::copy(&mut input, &mut output)? == meta.len(),
                "Файл изменился"
            );
            output.sync_all()?;
            fs::rename(&temp, target)?;
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::remove_file(&temp);
        }
        result
    }

    #[cfg(target_os = "macos")]
    mod mac {
        use super::*;
        use std::{
            ffi::{c_char, c_int, CStr, CString},
            os::unix::ffi::OsStrExt,
        };

        #[link(name = "UserNotifications", kind = "framework")]
        extern "C" {
            fn huginn_macos_pick(multiple: c_int);
            fn huginn_macos_save(source: *const c_char);
            fn huginn_macos_install(source: *const c_char) -> c_int;
            fn huginn_macos_open_security_settings() -> c_int;
            fn huginn_macos_init_update_notifications();
            fn huginn_macos_notify_update(version: *const c_char) -> c_int;
        }

        pub fn install(source: &Path) -> Result<()> {
            let path = CString::new(source.as_os_str().as_bytes())?;
            // SAFETY: AppKit copies the path before dispatching to the main queue.
            let opened = unsafe { huginn_macos_install(path.as_ptr()) };
            ensure!(
                opened != 0,
                "macOS не открыла установщик. Проверьте раздел «Конфиденциальность и безопасность» в Системных настройках."
            );
            Ok(())
        }

        pub fn open_security_settings() -> Result<()> {
            // SAFETY: invoked from the UI thread, no borrowed data.
            let opened = unsafe { huginn_macos_open_security_settings() };
            ensure!(
                opened != 0,
                "Откройте «Системные настройки» → «Конфиденциальность и безопасность»"
            );
            Ok(())
        }

        pub fn init_update_notifications() {
            // SAFETY: sets the system delegate on the UI thread.
            unsafe { huginn_macos_init_update_notifications() };
        }

        pub fn notify_update(version: &str) -> Result<()> {
            let version = CString::new(version)?;
            // SAFETY: the adapter copies the version before returning.
            let sent = unsafe { huginn_macos_notify_update(version.as_ptr()) };
            ensure!(sent != 0, "Уведомления об обновлениях недоступны");
            Ok(())
        }

        #[no_mangle]
        extern "C" fn huginn_macos_open_updates() {
            let _ = std::panic::catch_unwind(crate::open_updates);
        }

        pub fn pick(multiple: bool) {
            // SAFETY: schedules an AppKit panel. No borrowed data escapes.
            unsafe { huginn_macos_pick(multiple.into()) };
        }

        pub fn save(source: &Path) -> Result<()> {
            let path = CString::new(source.as_os_str().as_bytes())?;
            // SAFETY: the adapter copies the URL before returning.
            unsafe { huginn_macos_save(path.as_ptr()) };
            Ok(())
        }

        #[no_mangle]
        unsafe extern "C" fn huginn_macos_selected(raw: *const c_char, multiple: c_int) {
            let _ = std::panic::catch_unwind(|| {
                if raw.is_null() {
                    crate::picked(vec![], 1);
                    return;
                }
                // SAFETY: NSString keeps the JSON buffer valid throughout this
                // synchronous callback, including the private file copies.
                let bytes = unsafe { CStr::from_ptr(raw) }.to_bytes();
                match serde_json::from_slice(bytes) {
                    Ok(paths) => selected(paths, multiple != 0),
                    Err(_) => crate::picked(vec![], 1),
                }
            });
        }

        #[no_mangle]
        extern "C" fn huginn_macos_exported(success: c_int) {
            let _ = std::panic::catch_unwind(|| exported(success != 0));
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use std::os::unix::fs::{symlink, PermissionsExt};

        #[test]
        fn update_cache_is_private_and_only_accepts_local_packages() -> Result<()> {
            let root = tempfile::tempdir()?;
            let dir = private_cache(&root.path().join("updates"))?;
            assert_eq!(dir.metadata()?.permissions().mode() & 0o077, 0);
            let name = if cfg!(target_os = "macos") {
                "test.pkg"
            } else {
                "test.deb"
            };
            let package = dir.join(name);
            let other = root.path().join(name);
            fs::write(&other, b"other")?;
            assert!(check_package(&dir, &other).is_err());
            symlink(&other, &package)?;
            assert!(check_package(&dir, &package).is_err());
            fs::remove_file(&package)?;
            fs::write(&package, b"package")?;
            check_package(&dir, &package)?;
            let partial = dir.join("download.part");
            fs::rename(package, &partial)?;
            assert!(check_package(&dir, &partial).is_err());
            let link = root.path().join("redirect");
            symlink(&dir, &link)?;
            assert!(private_cache(&link).is_err());
            Ok(())
        }

        #[test]
        fn offline_selection_preserves_names_and_cleans_up_on_cancel() -> Result<()> {
            let root = tempfile::tempdir()?;
            let source = root.path().join("Фото 2.txt");
            fs::write(&source, b"first")?;
            let one = import(root.path(), &source, true)?;
            fs::write(&source, b"second")?;
            let two = import(root.path(), &source, true)?;
            assert_ne!(one.0, two.0);
            assert_eq!(one.0.file_name(), source.file_name());
            assert_eq!(fs::read(&one.0)?, b"first");
            assert_eq!(fs::read(&two.0)?, b"second");
            assert_eq!(one.0.metadata()?.permissions().mode() & 0o077, 0);
            let folder = two.0.parent().unwrap().to_owned();
            drop(two);
            assert!(!folder.exists());
            assert_eq!(fs::read(source)?, b"second");
            Ok(())
        }

        #[test]
        fn settings_size_limit_and_export_safety() -> Result<()> {
            let dir = tempfile::tempdir()?;
            let source = dir.path().join("config.json");
            let dest = dir.path().join("copy.json");
            let link = dir.path().join("link");
            fs::write(&source, vec![1; 65_537])?;
            assert!(import(dir.path(), &source, false).is_err());
            symlink(&source, &link)?;
            assert!(import(dir.path(), &link, true).is_err());
            assert!(save_copy(&source, &link).is_err());
            assert!(save_copy(&source, &source).is_err());
            fs::write(&dest, b"old")?;
            save_copy(&source, &dest)?;
            assert_eq!(fs::read(&source)?, fs::read(&dest)?);
            Ok(())
        }
    }
}
