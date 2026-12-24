use super::*;
use crate::client::{self, Command};
use serde_json::json;
use std::time::Duration;

fn frontend(path: &Path) -> Result<Db> {
    fs::create_dir_all(path)?;
    let db = Db::open(path.join("frontend.sqlite"))?;
    db.execute_batch(
        "PRAGMA user_version=2;
         CREATE TABLE frontend_cache(scope TEXT,key TEXT,value TEXT,PRIMARY KEY(scope,key));
         CREATE TABLE sticker_categories(id INTEGER PRIMARY KEY,name TEXT,position INTEGER);
         CREATE TABLE stickers(id INTEGER PRIMARY KEY,category_id INTEGER,text TEXT,position INTEGER);
         INSERT INTO sticker_categories VALUES (1,'Пусто',1),(2,'Свои',0);
         INSERT INTO stickers VALUES (1,2,'😀',1),(2,2,'🕊',0);
         INSERT INTO frontend_cache VALUES ('appearance','theme','dark'),
            ('appearance','colorful_menu','false'),('device_settings','send_on_enter','false'),
            ('device_settings','notification_previews','true');")?;
    db.execute(
        "INSERT INTO frontend_cache VALUES ('appearance','accent',?)",
        [0xffe65186u32.to_string()],
    )?;
    Ok(db)
}

#[test]
fn android_imports_committed_wal_and_publishes_all_files_once() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let base = dir.path().join("files");
    let source = Flutter::android(&base).unwrap();
    let path = source.documents.join(DB);
    let account = Core::open(&path, "анна")?;
    let me = account.set_peer_id("phone")?;
    let group = account.create_group("группа")?;
    let id = group["uid"].as_str().unwrap();
    account.send(id, "первое сообщение")?;
    let queue = account.outbox(10)?;
    drop(account);
    // Keep an old database with uncheckpointed schema and settings live.
    let old = Db::open(&path)?;
    old.execute_batch(
        "PRAGMA journal_mode=WAL;
        DROP TRIGGER delete_pending_group_invitation;
        DROP TABLE pending_group_invitations;
        DROP TABLE inactive_pending_group_invitations;
        DELETE FROM schema_version WHERE id='028';
        UPDATE config_values SET value='1m' WHERE name='chunk_ttl';",
    )?;
    let ui = frontend(&source.support)?;
    ui.execute_batch("PRAGMA journal_mode=WAL;")?;
    let scope = scope_key(&path, me["peer_key"].as_str().unwrap(), "анна")?;
    let folders = json!({"version":1,"folders":[
        {"id":"a","name":"Работа","type":"custom","chat_ids":[id]},
        {"id":"b","name":"Все группы","type":"groups","chat_ids":[]},
        {"id":"c","name":"Новое","type":"unread","chat_ids":[]}
    ]});
    ui.execute(
        "INSERT INTO frontend_cache VALUES (?,'chat_folders',?)",
        [&scope, &folders.to_string()],
    )?;
    ui.execute(
        "INSERT INTO frontend_cache VALUES (?,'unread_chats',?)",
        [&scope, &json!([id]).to_string()],
    )?;
    ui.execute(
        "INSERT INTO frontend_cache VALUES (?,'notified_messages',?)",
        [&scope, &json!(["previous-alert"]).to_string()],
    )?;
    fs::create_dir(source.documents.join("huginn.db.rns"))?;
    fs::write(source.documents.join("huginn.db.rns/identity"), [73; 64])?;
    let connection = json!({"destination":"rns://0123456789abcdef0123456789abcdef","mode":"autoAndPublic","host":"node.example","port":4242,"node_name":"old","node_latency_ms":42});
    fs::create_dir(base.join("rns"))?;
    fs::write(base.join("rns/connection.json"), connection.to_string())?;
    let original = fs::read(&path)?;
    let original_wal = fs::read(path.with_extension("db-wal"))?;
    let frontend = fs::read(base.join("frontend.sqlite"))?;
    let migrated = resolve(&base, || Ok(Some(source)))?;
    assert_eq!(migrated, base.join(IMPORT));
    assert_eq!(original, fs::read(&path)?);
    assert_eq!(original_wal, fs::read(path.with_extension("db-wal"))?);
    assert_eq!(frontend, fs::read(base.join("frontend.sqlite"))?);
    assert_eq!(
        old.query_row(
            "SELECT count(*) FROM schema_version WHERE id='028'",
            [],
            |r| r.get::<_, i64>(0)
        )?,
        0
    );
    let profile = Core::open(migrated.join(DB), "")?;
    assert_eq!(profile.me()?, me);
    assert_eq!(profile.groups()?[0]["uid"], id);
    assert_eq!(
        profile.history(id, 10, None)?["messages"][0]["text"],
        "первое сообщение"
    );
    assert_eq!(profile.config()?["chunk_ttl"], "1m");
    // Outbox TTL counts down in wall-clock seconds even on an offline device.
    let restored = profile.outbox(10)?;
    assert_eq!(restored.as_array().unwrap().len(), 1);
    assert_eq!(restored[0]["file_id"], queue[0]["file_id"]);
    assert_eq!(restored[0]["data"], queue[0]["data"]);
    assert_eq!(restored[0]["signature"], queue[0]["signature"]);
    assert!(restored[0]["ttl_seconds"].as_i64().unwrap() > 0);
    assert_eq!(profile.unread_count(id)?, 1);
    assert_eq!(fs::read(migrated.join("rns/huginn.identity"))?, [73; 64]);
    let saved: Connection = settings::read(&migrated.join("rns/connection.json"))?.unwrap();
    assert!(saved.config()?.contains("target_host = node.example"));
    assert_eq!(serde_json::to_value(saved)?, connection);
    let prefs: Preferences = settings::read(&migrated.join("preferences.json"))?.unwrap();
    assert!(prefs.previous_alerts.contains("previous-alert"));
    assert!(prefs
        .previous_alerts
        .contains(queue[0]["file_id"].as_str().unwrap()));
    assert_eq!(prefs.folders[0].name, "Работа");
    assert!(prefs.folders[0].contains(id, true, false));
    assert!(prefs.folders[1].contains("new-group", true, false));
    assert!(!prefs.folders[1].contains("user", false, true));
    assert!(prefs.folders[2].contains("user", false, true));
    assert_eq!(prefs.packs()[0].stickers, ["🕊", "😀"]);
    assert_eq!(prefs.packs()[1].name, "Пусто");
    assert!(prefs.packs()[1].stickers.is_empty());
    assert_eq!(
        DeviceSettings::load(&migrated, false)?,
        DeviceSettings {
            theme: 2,
            accent: 3,
            colorful_menu: false,
            send_on_enter: false,
            previews: true
        }
    );
    profile.send(id, "новое сообщение")?;
    drop(profile);
    let next = resolve(&base, || panic!("must not reimport"))?;
    assert_eq!(
        Core::open(next.join(DB), "")?
            .outbox(10)?
            .as_array()
            .unwrap()
            .len(),
        2
    );
    assert_eq!(
        old.query_row("SELECT count(*) FROM messages", [], |r| r.get::<_, i64>(0))?,
        1
    );
    Ok(())
}

#[test]
fn cache_scopes_match_dart_and_respect_legacy_owners() -> Result<()> {
    assert_eq!(
        scope_key(Path::new("/tmp/huginn.db"), "user:key", "user")?,
        "eecd6b819982bf032ed3ee50d4e0694eadf7e9c4842fe125ce67ca95e4a68671"
    );
    let dir = tempfile::tempdir()?;
    let base = dir.path().join("Library/Application Support/Huginn");
    let src = Flutter::ios(&base).unwrap();
    assert_eq!(src.documents, dir.path().join("Documents"));
    let old_path = "/old/container/Documents/huginn.db";
    let db_path = src.documents.join(DB);
    let core = Core::open(&db_path, "user")?;
    let me = core.set_peer_id("phone")?;
    let key = me["peer_key"].as_str().unwrap();
    core.save_config(
        &json!({"rns_config":"/old/container/Library/Application Support/rns/config"}),
    )?;
    drop(core);
    let db = Db::open(&db_path)?;
    db.execute(
        "INSERT INTO config_values(name,value) VALUES ('legacy_device',?)",
        [json!({"peer_id":"uuid","peer_key":key}).to_string()],
    )?;
    let ui = frontend(&src.support)?;
    let previous = scope_key(Path::new(old_path), "uuid", "user")?;
    let auth = format!("legacy-owner:{previous}");
    let current = scope_key(&db_path, key, "user")?;
    ui.execute(
        "INSERT INTO frontend_cache VALUES (?,'chat_folders','{}')",
        [&previous],
    )?;
    ui.execute(
        "INSERT INTO frontend_cache VALUES (?,'account_owner','other')",
        [&auth],
    )?;
    assert_eq!(src.scope(&ui, &db, "user", key)?, None);
    ui.execute("DELETE FROM frontend_cache WHERE scope=?", [&auth])?;
    assert_eq!(src.scope(&ui, &db, "user", "other")?, None);
    assert_eq!(src.scope(&ui, &db, "user", key)?, Some(previous));
    ui.execute(
        "INSERT INTO frontend_cache VALUES (?,'peers','[]')",
        [&current],
    )?;
    assert_eq!(src.scope(&ui, &db, "user", key)?, Some(current));
    Ok(())
}

#[test]
fn failure_rolls_back_partial_files_and_retry_opens_profile() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let home = dir.path();
    let base = home.join(".huginn-rust");
    let src = Flutter::mac(home)?;
    assert_eq!(
        src.documents,
        home.join("Library/Containers/com.huginn.huginnMessenger/Data/Documents")
    );
    let sandboxed = Flutter::mac(src.documents.parent().unwrap())?;
    assert_eq!(sandboxed.documents, src.documents);
    assert_eq!(sandboxed.support, src.support);
    let path = src.documents.join(DB);
    let me = Core::open(&path, "user")?.me()?;
    let original = fs::read(&path)?;
    let ui = frontend(&src.support)?;
    ui.execute_batch("PRAGMA user_version=3;")?;
    let discover = || Flutter::mac(home).map(Some);
    assert!(resolve(&base, discover).is_err());
    assert_eq!(fs::read_dir(&base)?.count(), 0);
    assert_eq!(fs::read(&path)?, original);
    // cargo run / the test binary must not auto-discover this installation.
    assert_eq!(profile(&base)?, base);
    ui.execute_batch("PRAGMA user_version=2;")?;
    resolve(&base, discover)?;
    let (tx, rx) = std::sync::mpsc::channel();
    let service = client::start(base.clone(), move |s, e| {
        let _ = tx.send((s, e));
    });
    let (snapshot, error) = rx.recv_timeout(Duration::from_secs(10))?;
    service.send(Command::End)?;
    assert!(error.is_none(), "{error:?}");
    assert_eq!(snapshot.unwrap().me, me);
    assert!(!base.join(DB).exists());
    Ok(())
}

#[test]
fn existing_rust_profiles_and_missing_sources_are_untouched() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let base = dir.path().join("files");
    assert_eq!(resolve(&base, || Ok(Flutter::android(&base)))?, base);
    assert!(!base.exists());
    let me = Core::open(base.join(DB), "Rust")?.me()?;
    assert_eq!(resolve(&base, || panic!("existing profile"))?, base);
    assert_eq!(Core::open(base.join(DB), "")?.me()?, me);
    fs::write(dir.path().join("profiles.json"), "{}")?;
    assert_eq!(
        resolve(dir.path(), || panic!("existing catalog"))?,
        dir.path()
    );
    Ok(())
}

#[test]
fn rejects_broken_identity_without_generating_a_replacement() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let base = dir.path().join("files");
    let src = Flutter::android(&base).unwrap();
    let db = src.documents.join(DB);
    Core::open(&db, "user")?;
    let network = src.documents.join("huginn.db.rns");
    fs::create_dir(&network)?;
    fs::write(network.join("identity"), "bad")?;
    let detect = || Ok(Flutter::android(&base));
    assert!(resolve(&base, detect).is_err());
    assert!(!base.join(IMPORT).exists());
    fs::write(network.join("identity"), [42; 64])?;
    let db = Db::open(db)?;
    db.execute("DELETE FROM config_values WHERE name='crypto_keys'", [])?;
    assert!(resolve(&base, detect).is_err());
    assert!(!base.join(IMPORT).exists());
    assert_eq!(config(&db, "crypto_keys")?, None);
    Ok(())
}

#[test]
fn linux_xdg_support_and_legacy_sticker_library() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let home = dir.path();
    let base = home.join(".huginn-rust");
    Core::open(home.join(DB), "user")?;
    assert!(Flutter::linux(home, None)?.is_none());
    let xdg = home.join("custom");
    let support = xdg.join("huginn_messenger");
    fs::create_dir_all(&support)?;
    fs::write(
        support.join("stickers.json"),
        json!({"version":1,"categories":[{"name":"old","stickers":["x"]}]}).to_string(),
    )?;
    let migrated = resolve(&base, || Flutter::linux(home, Some(xdg)))?;
    let prefs: Preferences = settings::read(&migrated.join("preferences.json"))?.unwrap();
    assert_eq!(prefs.packs()[0].name, "old");
    let default = home.join(".local/share/com.example.huginn_messenger");
    frontend(&default)?;
    assert_eq!(Flutter::linux(home, None)?.unwrap().support, default);
    Ok(())
}

#[test]
fn failed_open_blocks_new_account_until_retry() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let base = dir.path();
    fs::create_dir(base.join(IMPORT))?;
    let (tx, rx) = std::sync::mpsc::channel();
    let service = client::start(base.to_owned(), move |s, e| {
        let _ = tx.send((s, e));
    });
    let (view, error) = rx.recv_timeout(Duration::from_secs(10))?;
    assert!(view.is_none() && error.is_some());
    service.send(Command::Create("unwanted".into()))?;
    let me = Core::open(base.join(IMPORT).join(DB), "original")?.me()?;
    service.send(Command::Boot)?;
    let (s, e) = rx.recv_timeout(Duration::from_secs(10))?;
    service.send(Command::End)?;
    assert!(e.is_none(), "{e:?}");
    assert_eq!(s.unwrap().me, me);
    assert!(!base.join(DB).exists());
    Ok(())
}
