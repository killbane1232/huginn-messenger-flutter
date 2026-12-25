use super::*;

/// The writer runs in a separate process. Both ends use a private tempdir.
/// Loading the previous framework requires an explicit path from the caller.
#[test]
#[ignore = "requires a previous macOS Huginn framework"]
fn previous_release_upgrade() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let docs = dir.path().join("documents");
    let base = dir.path().join("rust");
    let support = dir.path().join("support");
    let script =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../scripts/write-upgrade-fixture.py");
    let status = std::process::Command::new("python3")
        .arg(script)
        .arg(&docs)
        .env("HOME", dir.path())
        .current_dir(dir.path())
        .status()?;
    ensure!(status.success(), "Fixture writer failed");
    let previous = Db::open_with_flags(docs.join(DB), OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    let keys = config(&previous, "crypto_keys")?.context("expected account keys")?;
    let before = fs::read(docs.join(DB))?;
    let path = resolve(&base, || {
        Ok(Some(Flutter {
            documents: docs.clone(),
            support,
        }))
    })?;
    ensure!(path == base.join(IMPORT), "skipped migration");
    let identity = fs::read(docs.join("huginn.db.rns/identity"))?;
    ensure!(
        fs::read(path.join("rns/huginn.identity"))? == identity,
        "RNS identity changed"
    );
    for _ in 0..2 {
        let path = resolve(&base, || anyhow::bail!("repeated import"))?;
        let copy = Db::open(path.join(DB))?;
        ensure!(
            config(&copy, "crypto_keys")?.as_ref() == Some(&keys),
            "account changed"
        );
        let core = Core::open(path.join(DB), "")?;
        assert_eq!(core.me()?["username"], "rust-upgrade-example");
        let group = core.groups()?[0]["uid"]
            .as_str()
            .context("missing group")?
            .to_owned();
        assert_eq!(
            core.history(&group, 10, None)?["messages"][0]["text"],
            "История Flutter"
        );
        let saved = core.history(huginn_core::SAVED_MESSAGES, 1, None)?;
        let photo = &saved["messages"][0]["files"][0];
        assert!(crate::thumbnail::eligible(photo));
        let request = crate::thumbnail::Request::new(String::new(), String::new(), photo);
        assert!(
            request.load(&core).is_some(),
            "missing Flutter image preview"
        );
    }
    ensure!(before == fs::read(docs.join(DB))?, "old database modified");
    Ok(())
}
