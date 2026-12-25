use super::*;
use huginn_core::Core;

#[test]
fn saved_image_preview_opens_viewer_and_filename_opens_details() -> Result<()> {
    let (w, clock) = timed_window()?;
    let root = tempfile::tempdir()?;
    let core = Core::open(root.path().join("huginn.db"), "Ира")?;
    let path = root.path().join("Ворон.PNG");
    std::fs::write(&path, include_bytes!("../resources/raven.png"))?;
    let (mut app, updates) = worker(root.path());
    w.set_size(PhysicalSize::new(390, 812));
    let ui = app.ui.clone_strong();
    receive(&mut app, &updates);
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    app.picked(path.clone())?;
    ui.set_draft("Готовый значок".into());
    event(&mut app, &updates, "send", "");
    std::fs::remove_file(path)?;
    let file = || {
        ui.get_messages()
            .row_data(0)
            .unwrap()
            .files
            .row_data(0)
            .unwrap()
    };
    assert!(file().badge.is_empty());
    let (tx, actions) = mpsc::channel();
    ui.on_event(move |kind, a, b| {
        if kind != "visibility" {
            tx.send((kind, a, b)).unwrap();
        }
    });
    render(&w, "image-loading");
    clock.set(Duration::from_millis(150));
    backend::update_timers_and_animations();
    let (kind, message, key) = actions.try_recv()?;
    assert_eq!(kind, "preview");
    app.event(&kind, message.into(), key.into())?;
    assert!(!ui.get_busy());
    receive_until(&mut app, &updates, |s| s.preview.is_some())?;
    assert_eq!(file().preview.size().to_array(), [192, 192]);
    assert!(!root.path().join("exports").exists());
    render(&w, "image-saved");
    tap(&w, 225., 510.);
    let (kind, message, key) = actions.try_recv()?;
    assert_eq!(kind, "view-photo");
    app.event(&kind, message.into(), key.into())?;
    assert_eq!(ui.get_page(), "photo");
    assert_eq!(ui.get_photo().source, file().preview);
    assert!(!app.focused);
    let (back, closed) = mpsc::channel();
    ui.on_back(move || back.send(()).unwrap());
    render(&w, "image-fullscreen");
    tap(&w, 355., 35.);
    closed.try_recv()?;
    app.back()?;
    assert_eq!(ui.get_page(), "chat");
    assert_eq!(ui.get_photo().source.size().width, 0);
    render(&w, "image-return");
    tap(&w, 225., 657.);
    let (kind, message, key) = actions.try_recv()?;
    assert_eq!(kind, "file-info");
    app.event(&kind, message.into(), key.into())?;
    receive(&mut app, &updates);
    assert_eq!(ui.get_page(), "attachment");
    assert_eq!(ui.get_file_info().badge, "ready");
    app.back()?;
    let preview = file().preview;
    ui.set_selected(ui.get_messages().row_data(0).unwrap());
    event(&mut app, &updates, "edit", "");
    ui.set_draft("Готовый значок для чата".into());
    event(&mut app, &updates, "send", "");
    assert_eq!(file().preview, preview, "caption edits keep the thumbnail");
    app.open_photo(&ui.get_messages().row_data(0).unwrap().key, &file().key);
    assert_eq!(ui.get_page(), "photo");
    core.clear_personal_chunks(&[file().key.to_string()])?;
    event(&mut app, &updates, "downloads-refresh", "");
    assert_eq!(ui.get_page(), "chat");
    assert_eq!(ui.get_photo().source.size().width, 0);
    assert!(!file().can_preview);
    assert_eq!(file().preview.size().width, 0);
    app.tx.send(Command::End)?;
    ui.hide()?;
    Ok(())
}

#[test]
fn image_preview_upgrades_in_viewer_without_changing_the_chat() -> Result<()> {
    use slint::platform::{Key, WindowEvent};
    let (w, _) = timed_window()?;
    let root = tempfile::tempdir()?;
    let core = Core::open(root.path().join("huginn.db"), "Ира")?;
    let path = root.path().join("Панорама.png");
    image::RgbImage::from_fn(1200, 600, |x, y| {
        image::Rgb([(x / 5) as u8, (y / 3) as u8, 160])
    })
    .save(&path)?;
    let msg = core.send_json(&serde_json::json!({"chat_id":SAVED_MESSAGES,"files":[path]}))?;
    std::fs::remove_file(path)?;
    let (mut app, updates) = worker(root.path());
    let ui = app.ui.clone_strong();
    w.set_size(PhysicalSize::new(900, 520));
    receive(&mut app, &updates);
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    let id = field(&msg, "msg_id");
    let file = field(&msg["files"][0], "file_id");
    app.preview(id, file, true);
    receive_until(&mut app, &updates, |s| s.preview.is_some())?;
    ui.set_draft("Черновик".into());
    ui.set_send_on_enter(true);
    render(&w, "image-before-open");
    tap(&w, 400., 482.);
    let (back, closed) = mpsc::channel();
    ui.on_back(move || back.send(()).unwrap());
    app.open_photo(id, file);
    assert_eq!(ui.get_photo().source.size().to_array(), [504, 252]);
    receive_until(&mut app, &updates, |s| s.preview.is_some())?;
    assert_eq!(ui.get_photo().source.size().to_array(), [1200, 600]);
    render(&w, "image-landscape");
    w.set_size(PhysicalSize::new(360, 720));
    render(&w, "image-portrait");
    for text in [
        SharedString::from("a"),
        Key::Return.into(),
        Key::Escape.into(),
    ] {
        w.window()
            .dispatch_event(WindowEvent::KeyPressed { text: text.clone() });
        w.window().dispatch_event(WindowEvent::KeyReleased { text });
        backend::update_timers_and_animations();
    }
    closed.try_recv()?;
    app.back()?;
    assert_eq!(ui.get_page(), "chat");
    assert_eq!(ui.get_draft(), "Черновик");
    let row = ui.get_messages().row_data(0).unwrap();
    assert_eq!(row.files.row_data(0).unwrap().preview.size().width, 504);
    // Closing before the full-size decode finishes must discard that result.
    app.open_photo(id, file);
    app.back()?;
    receive_until(&mut app, &updates, |s| s.preview.is_some())?;
    assert_eq!(ui.get_page(), "chat");
    assert_eq!(ui.get_photo().source.size().width, 0);
    app.tx.send(Command::End)?;
    ui.hide()?;
    Ok(())
}

#[test]
fn photo_swipes_preserve_order_across_files_messages_and_history_pages() -> Result<()> {
    use serde_json::json;
    use slint::platform::{Key, WindowEvent};
    let (w, clock) = timed_window()?;
    let root = tempfile::tempdir()?;
    let core = Core::open(root.path().join("huginn.db"), "Ира")?.with_manual_downloads();
    let picture = |name: &str, rgb| -> Result<_> {
        let path = root.path().join(name);
        image::RgbImage::from_pixel(50, 50, image::Rgb(rgb)).save(&path)?;
        Ok(path)
    };
    let a = picture("1.png", [20, 120, 170])?;
    let b = picture("2.png", [100, 40, 190])?;
    let c = picture("3.png", [236, 160, 50])?;
    let d = picture("4.png", [30, 190, 130])?;
    let doc = root.path().join("заметка.txt");
    let bad = root.path().join("пусто.jpg");
    std::fs::write(&doc, "текст")?;
    std::fs::write(&bad, "not an image")?;
    core.send_json(&json!({"chat_id":SAVED_MESSAGES,"files":[a]}))?;
    for n in 0..135 {
        core.send(SAVED_MESSAGES, &n.to_string())?;
    }
    let album = core.send_json(&json!({"chat_id":SAVED_MESSAGES,"files":[b,doc,bad,c]}))?;
    core.send(SAVED_MESSAGES, "подпись")?;
    core.send_json(&json!({"chat_id":SAVED_MESSAGES,"files":[d]}))?;
    let removed = core.send_json(&json!({"chat_id":SAVED_MESSAGES,"files":[a]}))?;
    core.clear_personal_chunks(&[field(&removed["files"][0], "file_id").into()])?;
    let group = core.create_group("Отдельная группа")?;
    core.send_json(&json!({"chat_id":group["uid"],"files":[a]}))?;

    let (mut app, updates) = worker(root.path());
    w.set_size(PhysicalSize::new(390, 812));
    let ui = app.ui.clone_strong();
    receive(&mut app, &updates);
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    let original = app.view.items.clone();
    assert!(app.view.more && original.len() == 64);
    let id = field(&album, "msg_id");
    let key = field(&album["files"][0], "file_id");
    app.preview(id, key, true);
    receive_until(&mut app, &updates, |s| s.preview.is_some())?;
    app.open_photo(id, key);
    let (tx, actions) = mpsc::channel();
    ui.on_event(move |kind, a, _| {
        if kind == "step-photo" {
            tx.send(a).unwrap();
        }
    });
    render(&w, "gallery-open");
    let advance = |app: &mut App, arrow: Key, expected: &str| -> Result<()> {
        let text = SharedString::from(arrow);
        w.window()
            .dispatch_event(WindowEvent::KeyPressed { text: text.clone() });
        w.window().dispatch_event(WindowEvent::KeyReleased { text });
        app.event("step-photo", actions.try_recv()?.into(), String::new())?;
        receive_until(app, &updates, |s| s.preview.is_some())?;
        assert_eq!(ui.get_page(), "photo");
        assert_eq!(ui.get_photo().title, expected);
        backend::update_timers_and_animations();
        clock.set(clock.get() + Duration::from_millis(40));
        render(&w, &format!("gallery-slide-{expected}"));
        clock.set(clock.get() + Duration::from_millis(200));
        backend::update_timers_and_animations();
        Ok(())
    };
    advance(&mut app, Key::RightArrow, "3.png")?;
    assert_eq!(ui.get_photo().message, id);
    advance(&mut app, Key::RightArrow, "4.png")?;
    advance(&mut app, Key::RightArrow, "4.png")?;
    advance(&mut app, Key::LeftArrow, "3.png")?;
    advance(&mut app, Key::LeftArrow, "2.png")?;
    advance(&mut app, Key::LeftArrow, "1.png")?;
    advance(&mut app, Key::LeftArrow, "1.png")?;
    app.step_photo(true);
    app.step_photo(true);
    for _ in 0..2 {
        receive_until(&mut app, &updates, |s| s.preview.is_some())?;
    }
    assert_eq!(ui.get_photo().title, "3.png");
    assert_eq!(app.view.items, original);
    app.step_photo(true);
    app.back()?;
    receive_until(&mut app, &updates, |s| s.preview.is_some())?;
    assert_eq!(ui.get_page(), "chat");
    assert_eq!(ui.get_photo().source.size().width, 0);
    app.tx.send(Command::End)?;
    ui.hide()?;
    Ok(())
}

#[test]
fn incoming_image_preview_appears_only_after_manual_download() -> Result<()> {
    use base64::{engine::general_purpose::STANDARD, Engine};
    use serde_json::json;
    let (w, _) = timed_window()?;
    let root = tempfile::tempdir()?;
    let bob = Core::open(root.path().join("huginn.db"), "Боб")?.with_manual_downloads();
    let alice = Core::open(":memory:", "Алиса")?;
    let target = bob.set_peer_id("phone")?;
    alice.upsert_peer(&target)?;
    let path = root.path().join("Закат.bmp");
    image::RgbImage::from_fn(32, 18, |x, y| image::Rgb([255, x as u8 * 8, y as u8 * 14]))
        .save(&path)?;
    let mut sent = alice.send_json(&json!({"chat_id":target["peer_key"],"files":[path]}))?;
    sent["chat_id"] = sent["author_key"].clone();
    bob.receive(&sent)?;
    let id = field(&sent["files"][0], "file_id");
    let message = field(&sent, "msg_id");
    let (mut app, updates) = worker(root.path());
    w.set_size(PhysicalSize::new(360, 720));
    let ui = app.ui.clone_strong();
    receive(&mut app, &updates);
    event(&mut app, &updates, "open", field(&sent, "chat_id"));
    let file = || {
        ui.get_messages()
            .row_data(0)
            .unwrap()
            .files
            .row_data(0)
            .unwrap()
    };
    assert_eq!(file().badge, "available");
    assert!(!file().can_preview && !bob.download_allowed(id)?);
    app.event("file-download", message.into(), id.into())?;
    receive(&mut app, &updates);
    for i in 0..2 {
        let data = STANDARD.decode(field(&alice.chunk(id, i)?, "data"))?;
        bob.store_chunk(id, i, &data, 3600)?;
        ui.set_online(true);
        event(&mut app, &updates, "downloads-poll", "");
        receive_until(&mut app, &updates, |s| s.done == "downloads-poll")?;
        assert_eq!(file().can_preview, i == 1);
    }
    app.preview(message, id, true);
    receive_until(&mut app, &updates, |s| s.preview.is_some())?;
    assert_eq!(file().preview.size().to_array(), [32, 18]);
    render(&w, "image-received");
    app.preview(message, id, false);
    assert_eq!(file().preview.size().width, 0);
    app.preview(message, id, true);
    app.preview(message, id, false);
    receive_until(&mut app, &updates, |s| s.preview.is_some())?;
    assert_eq!(file().preview.size().width, 0, "late result after release");
    app.tx.send(Command::End)?;
    ui.hide()?;
    Ok(())
}
