use super::*;
use huginn_core::Core;

#[test]
fn draft_scope_picker_and_edit_roundtrip() {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    // Two accounts with the same display name, different keys and the same
    // Saved Messages chat ID must not share drafts.
    let mut catalog = profiles::Catalog::default().with_new("alice", "alice");
    let other = std::mem::take(&mut catalog.active);
    let path = catalog.path(root, &other).unwrap();
    drop(Core::open(root.join("huginn.db"), "alice").unwrap());
    drop(Core::open(path.join("huginn.db"), "alice").unwrap());
    catalog.save(root).unwrap();

    let (mut app, updates) = worker(root);
    w.set_size(PhysicalSize::new(390, 812));
    let ui = app.ui.clone_strong();
    receive(&mut app, &updates);
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    ui.set_draft("Вопрос".into());
    event(&mut app, &updates, "send", "");
    ui.set_selected(ui.get_messages().row_data(0).unwrap());
    event(&mut app, &updates, "reply", "");
    ui.set_draft("строка 1\nстрока 2".into());
    let path = root.join("тест.txt");
    std::fs::write(&path, "документ").unwrap();
    app.picked(path.clone()).unwrap();
    event(&mut app, &updates, "edit", "");
    assert_eq!(ui.get_attachments().row_count(), 0);
    event(&mut app, &updates, "cancel-edit", "");
    assert_eq!(ui.get_draft(), "строка 1\nстрока 2");
    assert_eq!(ui.get_attachments().row_count(), 1);
    assert!(!ui.get_reply().is_empty());

    app.picker = Some((
        (
            field(&app.view.me, "peer_key").to_owned(),
            SAVED_MESSAGES.to_string(),
        ),
        "chat".into(),
        false,
    ));
    event(&mut app, &updates, "open", "");
    event(&mut app, &updates, "switch", &other);
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    app.finish_pick(vec![path.clone()], 0).unwrap();
    assert!(ui.get_draft().is_empty() && ui.get_reply().is_empty());
    assert_eq!(ui.get_attachments().row_count(), 0);
    ui.set_draft("Другая запись".into());
    event(&mut app, &updates, "open", "");
    event(&mut app, &updates, "switch", "");
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    assert_eq!(ui.get_draft(), "строка 1\nстрока 2");
    assert_eq!(ui.get_attachments().row_count(), 1);
    assert!(!ui.get_reply().is_empty());
    app.page("stickers");
    event(&mut app, &updates, "send-sticker", "(•‿•)");
    assert_eq!(ui.get_page(), "chat");
    assert!(ui.get_reply().is_empty());
    assert_eq!(ui.get_draft(), "строка 1\nстрока 2");
    assert_eq!(ui.get_attachments().row_count(), 1);
    assert!(ui
        .get_messages()
        .row_data(1)
        .unwrap()
        .quote
        .contains("Вопрос"));
    event(&mut app, &updates, "discard-draft", "");
    assert_eq!(ui.get_attachments().row_count(), 0);
    assert!(ui.get_draft().is_empty() && path.is_file());
    app.tx.send(Command::End).unwrap();
    ui.hide().unwrap();
}

#[test]
fn file_selection_stop_resume_and_unavailable_files() {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let (mut app, updates) = worker(dir.path());
    w.set_size(PhysicalSize::new(390, 812));
    let ui = app.ui.clone_strong();
    receive(&mut app, &updates);
    if ui.get_page() == "network" {
        event(&mut app, &updates, "disconnect", "");
    }
    event(&mut app, &updates, "create", "ira");
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    ui.set_draft("Подпись".into());
    for name in ["один.txt", "два.txt", "три.txt", "нет.txt"] {
        let path = dir.path().join(name);
        if name != "нет.txt" {
            std::fs::write(&path, name).unwrap();
        }
        app.picked(path).unwrap();
    }
    assert!(app.event("send", String::new(), String::new()).is_err());
    assert_eq!(ui.get_messages().row_count(), 0);
    assert!(ui
        .get_attachments()
        .row_data(3)
        .unwrap()
        .title
        .contains("Недоступен"));
    event(&mut app, &updates, "remove-file", "3");
    render(&w, "selected-files");
    app.event("send", String::new(), String::new()).unwrap();
    assert!(ui.get_batch_progress().contains("1/3"));
    ui.set_draft("Новый текст".into());
    event(&mut app, &updates, "stop-batch", "");
    assert_eq!(ui.get_messages().row_count(), 1);
    assert_eq!(ui.get_attachments().row_count(), 2);
    assert_eq!(ui.get_draft(), "Новый текст");
    event(&mut app, &updates, "send", "");
    assert_eq!(ui.get_messages().row_count(), 3);
    assert_eq!(ui.get_attachments().row_count(), 0);
    assert!(ui.get_draft().is_empty());
    for (i, file) in ["один.txt", "два.txt", "три.txt"].iter().enumerate() {
        let m = ui.get_messages().row_data(i).unwrap();
        assert_eq!(
            m.body,
            if i == 0 {
                "Подпись"
            } else {
                "Новый текст"
            }
        );
        assert_eq!(m.files.row_data(0).unwrap().title, *file);
    }
    app.tx.send(Command::End).unwrap();
    ui.hide().unwrap();
}

#[test]
fn incoming_attachments_wait_for_the_download_button() -> Result<()> {
    use base64::{engine::general_purpose::STANDARD, Engine};
    use serde_json::json;
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir()?;
    let db = dir.path().join("huginn.db");
    let bob = Core::open(&db, "bob")?.with_manual_downloads();
    let alice = Core::open(":memory:", "alice")?;
    let target = bob.set_peer_id("phone")?;
    alice.upsert_peer(&target)?;
    let first = dir.path().join("Расписание.pdf");
    let second = dir.path().join("Архив с фотографиями.zip");
    std::fs::write(&first, [42u8; 1550])?;
    std::fs::write(&second, b"second")?;
    let mut sent =
        alice.send_json(&json!({"chat_id":target["peer_key"],"files":[first,second]}))?;
    sent["chat_id"] = sent["author_key"].clone();
    bob.receive(&sent)?;
    let chat = sent["chat_id"].as_str().unwrap();
    let message = sent["msg_id"].as_str().unwrap();
    let key = sent["files"][0]["file_id"].as_str().unwrap();
    let other = sent["files"][1]["file_id"].as_str().unwrap();
    let (mut app, updates) = worker(dir.path());
    w.set_size(PhysicalSize::new(360, 720));
    let ui = app.ui.clone_strong();
    receive(&mut app, &updates);
    event(&mut app, &updates, "open", chat);
    let files = || ui.get_messages().row_data(0).unwrap().files;
    let chip = || files().row_data(0).unwrap();
    let (tx, clicks) = mpsc::channel();
    ui.on_event(move |kind, a, b| {
        if kind.starts_with("file-") {
            tx.send((kind, a, b)).unwrap();
        }
    });
    let click = |app: &mut App, x, y, action: &str, id: &str| -> Result<()> {
        tap(&w, x, y);
        let (kind, a, b) = clicks.try_recv()?;
        assert_eq!(
            (kind.as_str(), a.as_str(), b.as_str()),
            (action, message, id)
        );
        app.event(&kind, a.into(), b.into())?;
        receive(app, &updates);
        Ok(())
    };
    assert_eq!(chip().badge, "available");
    assert_eq!(ui.get_downloads().row_count(), 0);
    assert!(!ui.get_chat_downloading());
    render(&w, "file-download-buttons");
    click(&mut app, 95., 528., "file-info", key)?;
    assert_eq!(ui.get_file_info().badge, "available");
    render(&w, "file-download-details");
    app.back()?;
    event(&mut app, &updates, "downloads-refresh", "");
    assert!(!bob.download_allowed(key)?);
    assert!(!bob.download_allowed(other)?);
    render(&w, "file-download-return");
    click(&mut app, 218., 528., "file-download", key)?;
    assert_eq!(ui.get_page(), "chat");
    assert!(bob.download_allowed(key)?);
    assert_eq!(chip().badge, "downloading");
    assert!(ui.get_chat_downloading());
    assert_eq!(ui.get_downloads().row_count(), 1);
    for (index, percent) in ["50", "100"].into_iter().enumerate() {
        let bytes = STANDARD.decode(alice.chunk(key, index)?["data"].as_str().unwrap())?;
        bob.store_chunk(key, index, &bytes, 3600)?;
        ui.set_online(true);
        event(&mut app, &updates, "downloads-poll", "");
        loop {
            let (snapshot, err) = updates.recv_timeout(Duration::from_secs(8))?;
            let polled = snapshot
                .as_ref()
                .is_some_and(|s| s.done == "downloads-poll");
            assert_eq!(err, None);
            app.update(snapshot, err);
            if polled {
                break;
            }
        }
        assert_eq!(chip().count, percent);
        if index == 0 {
            render(&w, "file-half-downloaded");
        }
    }
    assert_eq!(chip().badge, "ready");
    assert!(!ui.get_chat_downloading());
    assert_eq!(files().row_data(1).unwrap().badge, "available");
    assert!(!bob.download_allowed(other)?);
    render(&w, "file-one-ready");
    click(&mut app, 95., 584., "file-info", other)?;
    render(&w, "file-second-details");
    click(&mut app, 180., 584., "file-retry", other)?;
    assert!(bob.download_allowed(other)?);
    assert_eq!(ui.get_file_info().badge, "downloading");
    app.tx.send(Command::End).unwrap();
    ui.hide()?;
    Ok(())
}

#[test]
fn downloads_progress_cancel_retry_and_export() -> Result<()> {
    use base64::{engine::general_purpose::STANDARD, Engine};
    use serde_json::json;
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir()?;
    let root = dir.path();
    let bob = Core::open(root.join("huginn.db"), "bob")?.with_manual_downloads();
    let alice = Core::open(":memory:", "alice")?;
    let target = bob.set_peer_id("phone")?;
    alice.upsert_peer(&target)?;
    let source = root.join("Расписание.pdf");
    std::fs::write(&source, [42u8; 2300])?;
    let mut sent = alice.send_json(&json!({"chat_id":target["peer_key"],"files":[source]}))?;
    sent["chat_id"] = sent["author_key"].clone();
    bob.receive(&sent)?;
    let key = sent["files"][0]["file_id"].as_str().unwrap();
    bob.retry_download(key)?;
    let store = |index| -> Result<()> {
        let bytes = STANDARD.decode(alice.chunk(key, index)?["data"].as_str().unwrap())?;
        bob.store_chunk(key, index, &bytes, 3600)?;
        Ok(())
    };
    store(0)?;
    let (mut app, updates) = worker(root);
    w.set_size(PhysicalSize::new(390, 812));
    let ui = app.ui.clone_strong();
    receive(&mut app, &updates);
    app.page("downloads");
    let row = || ui.get_downloads().row_data(0).unwrap();
    assert_eq!(row().title, "Расписание.pdf");
    assert_eq!(row().count, "33");
    render(&w, "downloads-in-progress");
    event(&mut app, &updates, "download-cancel", key);
    assert_eq!(row().badge, "cancelled");
    assert!(!bob.download_allowed(key)?);
    event(&mut app, &updates, "download-retry", key);
    assert!(bob.download_allowed(key)?);
    store(1)?;
    let identity = app.view.me.clone();
    ui.set_online(true);
    app.foreground = false;
    app.focus();
    assert!(!ui.get_downloads_foreground());
    event(&mut app, &updates, "downloads-poll", "");
    assert!(updates.try_recv().is_err());
    app.foreground = true;
    app.focus();
    event(&mut app, &updates, "downloads-poll", "");
    let (progress, error) = updates.recv_timeout(Duration::from_secs(8))?;
    assert_eq!(error, None);
    assert_eq!(progress.as_ref().unwrap().done, "downloads-poll");
    ui.set_busy(true);
    app.update(progress, error);
    assert!(ui.get_busy(), "progress completed an unrelated action");
    ui.set_busy(false);
    assert_eq!(app.view.me, identity);
    assert_eq!(row().count, "66");
    let chat = sent["chat_id"].as_str().unwrap();
    let message = sent["msg_id"].as_str().unwrap();
    event(&mut app, &updates, "open", chat);
    let details = |app: &mut App, kind: &str| {
        app.event(kind, message.into(), key.into()).unwrap();
        receive(app, &updates);
    };
    details(&mut app, "file-info");
    assert_eq!(ui.get_page(), "attachment");
    assert_eq!(ui.get_file_info().count, "66");
    render(&w, "file-details");
    details(&mut app, "file-cancel");
    assert_eq!(ui.get_file_info().badge, "cancelled");
    assert!(!bob.download_allowed(key)?);
    details(&mut app, "file-retry");
    assert_eq!(ui.get_file_info().badge, "downloading");
    assert!(bob.download_allowed(key)?);
    store(2)?;
    details(&mut app, "file-info");
    assert_eq!(ui.get_file_info().badge, "ready");
    render(&w, "file-details-ready");
    details(&mut app, "export");
    assert_eq!(ui.get_page(), "chat");
    app.page("downloads");
    event(&mut app, &updates, "downloads-refresh", "");
    assert_eq!(row().count, "100");
    assert_eq!(row().badge, "ready");
    render(&w, "downloads-ready");
    event(&mut app, &updates, "download-export", key);
    let path = std::fs::read_dir(root.join("exports"))?
        .next()
        .unwrap()?
        .path()
        .join("Расписание.pdf");
    assert_eq!(std::fs::read(path)?, [42u8; 2300]);
    // A forged file ID or a message belonging to another chat must not export anything.
    for (chat_id, file_id) in [(chat, "../other"), (SAVED_MESSAGES, key)] {
        event(&mut app, &updates, "open", chat_id);
        app.event("export", message.into(), file_id.into())?;
        while ui.get_busy() {
            let (snapshot, err) = updates.recv_timeout(Duration::from_secs(8))?;
            app.update(snapshot, err);
        }
        assert!(!ui.get_notice().is_empty());
        assert_eq!(std::fs::read_dir(root.join("exports"))?.count(), 2);
    }
    app.tx.send(Command::End).unwrap();
    ui.hide().unwrap();
    Ok(())
}
