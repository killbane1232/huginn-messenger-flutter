//! Stable GitHub releases. Only verified packages are exposed to the installer.
use anyhow::{bail, ensure, Context, Result};
use semver::Version;
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::env::consts::{ARCH, OS};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;
use tempfile::NamedTempFile;

const REPOSITORY: &str = "killbane1232/huginn-messenger-flutter";
const MAX_PACKAGE_BYTES: u64 = 512 * 1024 * 1024;
const MAX_RELEASE_BYTES: u64 = 2 * 1024 * 1024;

#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct Asset {
    pub version: String,
    pub name: String,
    pub size: u64,
    url: String,
    sha256: String,
}

fn suffix(os: &str, arch: &str) -> Option<&'static str> {
    match (os, arch) {
        ("android", _) => Some(".apk"),
        ("macos", _) => Some("-macos-universal.pkg"),
        ("linux", "x86_64") => Some("-linux-x64.deb"),
        ("linux", "aarch64") => Some("-linux-arm64.deb"),
        _ => None,
    }
}

pub(crate) fn supported() -> bool {
    suffix(OS, ARCH).is_some()
}

fn agent(timeout_secs: u64, redirects: u32) -> ureq::Agent {
    ureq::Agent::config_builder()
        .https_only(true)
        .max_redirects(redirects)
        .http_status_as_error(false)
        .user_agent(concat!("Huginn-Messenger/", env!("CARGO_PKG_VERSION")))
        .timeout_connect(Some(Duration::from_secs(10)))
        .timeout_recv_response(Some(Duration::from_secs(30)))
        .timeout_global(Some(Duration::from_secs(timeout_secs)))
        .build()
        .new_agent()
}

pub(crate) fn check() -> Result<Option<Asset>> {
    check_for(env!("CARGO_PKG_VERSION"))
}

// Keep the verified file through permission dialogs and retries. The next
// installed version can safely reclaim its own package and older ones.
pub(crate) fn clear_installed(dir: &Path) {
    let (Some(ext), Ok(installed), Ok(files)) = (
        suffix(OS, ARCH),
        Version::parse(env!("CARGO_PKG_VERSION")),
        fs::read_dir(dir),
    ) else {
        return;
    };
    for file in files.flatten() {
        let name = file.file_name();
        let version = name
            .to_str()
            .and_then(|s| s.strip_prefix("huginn-messenger-"))
            .and_then(|s| s.strip_suffix(ext))
            .and_then(|s| Version::parse(s).ok());
        if version.is_some_and(|v| !v.cmp_precedence(&installed).is_gt())
            && file.file_type().is_ok_and(|t| t.is_file())
        {
            let _ = fs::remove_file(file.path());
        }
    }
}

fn check_for(installed: &str) -> Result<Option<Asset>> {
    let Some(suffix) = suffix(OS, ARCH) else {
        return Ok(None);
    };
    let installed = Version::parse(installed).context("Не удалось определить версию Huginn.")?;
    let mut response = agent(30, 0)
        .get(format!(
            "https://api.github.com/repos/{REPOSITORY}/releases/latest"
        ))
        .header("Accept", "application/vnd.github+json")
        .header("X-GitHub-Api-Version", "2022-11-28")
        .call()
        .context("Не удалось подключиться к GitHub. Проверьте соединение и повторите попытку.")?;
    match response.status().as_u16() {
        200 => {}
        404 => return Ok(None),
        403 | 429 => bail!("GitHub временно ограничил число запросов. Повторите попытку позже."),
        code => bail!("Не удалось проверить обновления. GitHub вернул HTTP {code}."),
    }
    let bytes = response
        .body_mut()
        .with_config()
        .limit(MAX_RELEASE_BYTES)
        .read_to_vec()
        .context("Не удалось прочитать данные о выпуске.")?;
    let release =
        serde_json::from_slice(&bytes).context("GitHub вернул неверные данные о выпуске.")?;
    parse_release(&release, &installed, suffix)
}

fn parse_release(release: &Value, installed: &Version, suffix: &str) -> Result<Option<Asset>> {
    if release["draft"] != false || release["prerelease"] != false {
        return Ok(None);
    }
    let tag = release["tag_name"]
        .as_str()
        .context("В выпуске отсутствует номер версии.")?;
    let version = tag.strip_prefix('v').unwrap_or(tag);
    let latest = Version::parse(version).context("Неверный номер версии на GitHub.")?;
    // Build metadata does not change SemVer precedence.
    if !latest.pre.is_empty() || !latest.cmp_precedence(installed).is_gt() {
        return Ok(None);
    }

    let name = format!("huginn-messenger-{version}{suffix}");
    let url = format!("https://github.com/{REPOSITORY}/releases/download/{tag}/{name}");
    let item = release["assets"]
        .as_array()
        .and_then(|assets| {
            assets.iter().find(|item| {
                item["state"] == "uploaded"
                    && item["name"] == name
                    && item["browser_download_url"] == url
            })
        })
        .with_context(|| format!("В версии {version} для этой платформы нет пакета."))?;
    let size = item["size"]
        .as_u64()
        .filter(|n| (1..=MAX_PACKAGE_BYTES).contains(n))
        .context("Недопустимый размер пакета обновления.")?;
    let sha256 = item["digest"]
        .as_str()
        .and_then(|v| v.strip_prefix("sha256:"))
        .filter(|s| s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit()))
        .context("У пакета нет контрольной суммы SHA-256. Дождитесь следующего выпуска.")?
        .to_ascii_lowercase();
    Ok(Some(Asset {
        version: version.into(),
        name,
        size,
        url,
        sha256,
    }))
}

pub(crate) fn download(asset: &Asset, dir: &Path, progress: impl FnMut(u8)) -> Result<PathBuf> {
    download_with(asset, dir, progress, || {
        // GitHub redirects the exact release URL to its HTTPS asset storage.
        let response = agent(15 * 60, 5)
            .get(&asset.url)
            .header("Accept-Encoding", "identity")
            .call()
            .context("Не удалось скачать обновление. Проверьте соединение и повторите попытку.")?;
        ensure!(
            response.status() == 200,
            "Не удалось скачать пакет. GitHub вернул HTTP {}.",
            response.status().as_u16()
        );
        Ok(response.into_body().into_reader())
    })
}

fn download_with<R: Read>(
    asset: &Asset,
    dir: &Path,
    mut progress: impl FnMut(u8),
    source: impl FnOnce() -> Result<R>,
) -> Result<PathBuf> {
    ensure!(
        asset.url.rsplit('/').next() == Some(asset.name.as_str())
            && (1..=MAX_PACKAGE_BYTES).contains(&asset.size),
        "Неверные данные пакета обновления."
    );
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder
        .recursive(true)
        .create(dir)
        .context("Не удалось создать папку обновлений.")?;
    ensure!(
        dir.symlink_metadata().is_ok_and(|m| m.is_dir()),
        "Недопустимая папка обновлений."
    );
    let path = dir.join(&asset.name);
    match path.symlink_metadata() {
        // A permission prompt may have sent the user away. Never trust a cached file
        // merely because an earlier attempt verified the same path.
        Ok(meta) => {
            ensure!(meta.is_file(), "Недопустимый файл обновления.");
            let file = File::open(&path).context("Не удалось открыть сохранённое обновление.")?;
            if let Err(error) = verify(asset, file, io::sink(), &mut progress) {
                let _ = fs::remove_file(&path);
                return Err(error);
            }
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            let reader = source()?;
            let mut temp =
                NamedTempFile::new_in(dir).context("Не удалось создать файл обновления.")?;
            verify(asset, reader, &mut temp, &mut progress)?;
            temp.as_file()
                .sync_all()
                .context("Не удалось записать обновление на диск.")?;
            temp.persist(&path)
                .context("Не удалось сохранить обновление.")?;
        }
        Err(e) => return Err(e).context("Не удалось проверить файл обновления."),
    }
    progress(100);
    Ok(path)
}

fn verify(
    asset: &Asset,
    reader: impl Read,
    mut output: impl Write,
    progress: &mut impl FnMut(u8),
) -> Result<()> {
    let mut input = reader.take(asset.size + 1);
    let mut hash = Sha256::new();
    let mut buf = [0; 64 * 1024];
    let mut total = 0;
    let mut last = 0;
    loop {
        let n = input
            .read(&mut buf)
            .context("Не удалось прочитать пакет обновления.")?;
        if n == 0 {
            break;
        }
        total += n as u64;
        ensure!(total <= asset.size, "Размер пакета превышает ожидаемый.");
        output
            .write_all(&buf[..n])
            .context("Не удалось записать пакет обновления.")?;
        hash.update(&buf[..n]);
        let percent = (total * 100 / asset.size).min(99) as u8;
        if percent != last {
            last = percent;
            progress(percent);
        }
    }
    ensure!(
        total == asset.size,
        "Пакет загружен не полностью. Повторите загрузку."
    );
    ensure!(
        format!("{:x}", hash.finalize()) == asset.sha256,
        "Контрольная сумма SHA-256 не совпадает. Скачайте обновление заново."
    );
    Ok(())
}

#[cfg(test)]
pub fn test_asset() -> Asset {
    parse_release(
        &tests::release("v9.0.0"),
        &Version::new(1, 0, 0),
        suffix(OS, ARCH).unwrap_or(".apk"),
    )
    .unwrap()
    .unwrap()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    pub(super) fn release(tag: &str) -> Value {
        let version = tag.strip_prefix('v').unwrap_or(tag);
        let assets: Vec<_> = [".apk", "-macos-universal.pkg", "-linux-x64.deb", "-linux-arm64.deb"]
            .iter().map(|suffix| {
                let name = format!("huginn-messenger-{version}{suffix}");
                json!({
                    "name": name, "state": "uploaded", "size": 3,
                    "digest": format!("sha256:{:X}", Sha256::digest(b"abc")),
                    "browser_download_url": format!("https://github.com/killbane1232/huginn-messenger-flutter/releases/download/{tag}/{name}"),
                })
            }).collect();
        json!({"tag_name": tag, "draft": false, "prerelease": false, "assets": assets})
    }

    #[test]
    fn selects_only_the_matching_package() {
        let doc = release("v1.2.0");
        for (os, arch, ending) in [
            ("android", "aarch64", ".apk"),
            ("macos", "x86_64", "-macos-universal.pkg"),
            ("macos", "aarch64", "-macos-universal.pkg"),
            ("linux", "x86_64", "-linux-x64.deb"),
            ("linux", "aarch64", "-linux-arm64.deb"),
        ] {
            let item = parse_release(&doc, &Version::new(1, 0, 0), suffix(os, arch).unwrap())
                .unwrap()
                .unwrap();
            assert_eq!(item.name, format!("huginn-messenger-1.2.0{ending}"));
        }
        assert!(suffix("ios", "aarch64").is_none());
        assert!(suffix("linux", "arm").is_none());
    }

    #[test]
    fn only_newer_stable_versions() {
        for (installed, tag, newer) in [
            ("1.9.0", "v1.10.0", true),
            ("1.2.0-rc.1", "1.2.0", true),
            ("1.2.0", "v1.2.0", false),
            ("1.2.0+1", "v1.2.0+99", false),
            ("1.2.0", "v1.1.9", false),
            ("1.2.0", "v2.0.0-beta.1", false),
        ] {
            let result =
                parse_release(&release(tag), &Version::parse(installed).unwrap(), ".apk").unwrap();
            assert_eq!(result.is_some(), newer, "{installed} → {tag}");
        }
        let old = Version::new(1, 0, 0);
        for flag in ["draft", "prerelease"] {
            let mut doc = release("v1.2.0");
            doc[flag] = json!(true);
            assert!(parse_release(&doc, &old, ".apk").unwrap().is_none());
        }
        for tag in ["nightly", "v1.02.0", "v1.2", "v1.2.0/../x"] {
            assert!(parse_release(&release(tag), &old, ".apk").is_err());
        }
    }

    #[test]
    fn rejects_wrong_url_size_state_and_checksum() {
        for (key, value) in [
            ("browser_download_url", json!("http://github.com/killbane1232/huginn-messenger-flutter/releases/download/v1.2.0/huginn-messenger-1.2.0.apk")),
            ("browser_download_url", json!("https://github.com/another/repo/releases/download/v1.2.0/huginn-messenger-1.2.0.apk")),
            ("state", json!("pending")),
            ("size", json!(0)),
            ("size", json!(MAX_PACKAGE_BYTES + 1)),
            ("digest", Value::Null),
            ("digest", json!("sha256:abc")),
            ("digest", json!(format!("sha256:{}", "x".repeat(64)))),
            ("digest", json!(format!("other:{}", "a".repeat(64)))),
        ] {
            let mut doc = release("v1.2.0");
            doc["assets"][0][key] = value;
            let err = parse_release(&doc, &Version::new(1, 0, 0), ".apk").unwrap_err();
            if key == "digest" {
                assert!(err.to_string().contains("нет контрольной суммы SHA-256"));
            }
        }
    }

    #[test]
    fn removes_only_packages_for_versions_already_installed() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let Some(ext) = suffix(OS, ARCH) else {
            return Ok(());
        };
        let installed = dir.path().join(format!(
            "huginn-messenger-{}{ext}",
            env!("CARGO_PKG_VERSION")
        ));
        let next = dir.path().join(format!("huginn-messenger-9.0.0{ext}"));
        let other = dir.path().join(format!("other-1.0.0{ext}"));
        for path in [&installed, &next, &other] {
            fs::write(path, b"example")?;
        }
        clear_installed(dir.path());
        assert!(!installed.exists() && next.exists() && other.exists());
        Ok(())
    }

    #[test]
    fn retry_reuses_verified_file_and_removes_tampered_copy() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let dir = temp.path().join("updates");
        let asset = test_asset();
        let mut progress = Vec::new();
        let file = download_with(&asset, &dir, |p| progress.push(p), || Ok(&b"abc"[..]))?;
        assert_eq!(file, dir.join(&asset.name));
        assert_eq!(progress.last(), Some(&100));
        assert_eq!(fs::read(&file)?, b"abc");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(file.metadata()?.permissions().mode() & 0o077, 0);
        }
        let offline = || -> Result<io::Empty> { panic!("retry must not access the network") };
        assert_eq!(download_with(&asset, &dir, |_| {}, offline)?, file);
        fs::write(&file, b"xyz")?;
        assert!(download_with(&asset, &dir, |_| {}, offline).is_err());
        assert!(!file.exists());
        Ok(())
    }

    #[test]
    fn failed_verification_never_leaves_a_package_or_reports_completion() -> Result<()> {
        let temp = tempfile::tempdir()?;
        for data in ["ab", "abcd", "xyz"] {
            let result = download_with(
                &test_asset(),
                temp.path(),
                |p| assert!(p < 100),
                || Ok(data.as_bytes()),
            );
            assert!(result.is_err());
            assert_eq!(fs::read_dir(temp.path())?.count(), 0);
        }
        Ok(())
    }

    #[test]
    #[ignore = "Downloads a real GitHub release to a temporary directory, without installing"]
    fn github_latest_download() -> Result<()> {
        let asset = check_for("1.1.7")?.context("Нет обновления для 1.1.7")?;
        let temp = tempfile::tempdir()?;
        let file = download(&asset, temp.path(), |_| {})?;
        assert_eq!(file.metadata()?.len(), asset.size);
        assert_eq!(download(&asset, temp.path(), |_| {})?, file);
        Ok(())
    }
}
