use super::*;

#[test]
fn settings_touch_navigation_and_device_controls() {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let (mut app, updates) = worker(dir.path());
    w.set_size(PhysicalSize::new(390, 812));
    receive(&mut app, &updates);
    event(&mut app, &updates, "disconnect", "");
    event(&mut app, &updates, "create", "Саша");
    app.page("settings");
    let ui = app.ui.clone_strong();
    ui.on_event(|kind, a, b| on_ui(move |app| app.event(&kind, a.into(), b.into())));
    ui.on_back(|| on_ui(App::back));
    APP.set(Some(app));
    let wait = || {
        on_ui(|app| {
            receive(app, &updates);
            Ok(())
        })
    };
    render(&w, "settings-menu");
    tap(&w, 180., 445.);
    assert_eq!(ui.get_settings_section(), 5);
    render(&w, "appearance");
    tap(&w, 304., 181.);
    wait();
    assert!(ui.get_dark());
    tap(&w, 291., 292.);
    wait();
    assert_eq!(ui.get_accent_index(), 5);
    w.set_size(PhysicalSize::new(1120, 800));
    render(&w, "appearance-wide");
    assert!(ui.get_wide_settings());
    tap(&w, 110., 265.);
    assert_eq!(ui.get_settings_section(), 2);
    w.set_size(PhysicalSize::new(320, 570));
    render(&w, "settings-input");
    let enter = ui.get_send_on_enter();
    tap(&w, 274., 167.);
    wait();
    assert_ne!(ui.get_send_on_enter(), enter);
    ui.set_settings_section(4);
    render(&w, "settings-data");
    tap(&w, 140., 145.);
    wait();
    assert_eq!(ui.get_page(), "storage");
    assert_eq!(ui.get_storage_count(), 0);
    render(&w, "settings-chunks");
    tap(&w, 26., 26.);
    assert_eq!(ui.get_page(), "settings");
    assert_eq!(ui.get_settings_section(), 4);
    render(&w, "settings-data-return");
    tap(&w, 26., 26.);
    assert_eq!(ui.get_page(), "settings");
    assert_eq!(ui.get_settings_section(), -1);
    on_ui(|app| app.submit(Command::End));
    ui.hide().unwrap();
    APP.set(None);
}

#[test]
fn sticker_folders_round_trip_move_merge_and_preserve_character_art() -> Result<()> {
    use crate::settings::{Preferences, StickerChange};
    let text = "  (・ω・)\n  /   \\   ";
    let mut prefs: Preferences =
        serde_json::from_value(serde_json::json!({"custom_stickers":[text,text]}))?;
    assert_eq!(prefs.packs()[0].name, "Свои");
    assert_eq!(prefs.packs()[1].name, "Радость");
    let change = |action: &str, source: &str, target: &str| StickerChange {
        action: action.into(),
        source: source.into(),
        target: target.into(),
        ..Default::default()
    };
    prefs.update_stickers(&change("pack-new", "", "Коты"))?;
    prefs.update_stickers(&change("pack-move", "Свои", "Коты"))?;
    assert_eq!(prefs.packs()[0].stickers, [text]);
    assert!(prefs
        .update_stickers(&change("pack-move", "Свои", "Коты"))
        .is_err());
    assert_eq!(prefs.packs()[0].stickers, [text]);
    prefs.update_stickers(&change("pack-merge", "Коты", "Свои"))?;
    assert_eq!(prefs.packs()[0].stickers, [text, text]);
    assert!(prefs
        .update_stickers(&change("pack-new", "", "  сВОИ  "))
        .is_err());
    prefs.update_stickers(&change("pack-down", "Свои", ""))?;
    let restored: Preferences = serde_json::from_slice(&serde_json::to_vec(&prefs)?)?;
    assert_eq!(restored.packs()[1].stickers, [text, text]);
    assert_eq!(restored.packs()[1].name, "Свои");
    assert_eq!(restored.packs()[0].name, "Радость");
    Ok(())
}

#[test]
fn sticker_picker_and_settings_share_one_library() {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let (mut app, updates) = worker(dir.path());
    w.set_size(PhysicalSize::new(390, 812));
    receive(&mut app, &updates);
    event(&mut app, &updates, "disconnect", "");
    event(&mut app, &updates, "create", "Саша");
    app.page("stickers");
    app.ui.set_source_page("settings".into());
    render(&w, "pack-picker");
    app.ui.invoke_sticker_form("new".into(), -1, "".into());
    app.ui.set_sticker_new_name("Рыбки".into());
    event(&mut app, &updates, "pack-new", "");
    assert_eq!(app.ui.get_category(), "Рыбки");
    assert_eq!(app.ui.get_stickers().row_count(), 0);
    let art = "  ><>\n   <><  ";
    app.ui.invoke_sticker_form("add".into(), -1, art.into());
    render(&w, "pack-create");
    event(&mut app, &updates, "pack-add", "");
    assert_eq!(app.ui.get_stickers().row_data(0).unwrap().title, art);
    app.ui.invoke_sticker_form("move".into(), 0, art.into());
    render(&w, "pack-move");
    event(&mut app, &updates, "pack-move", "");
    assert_eq!(app.ui.get_category(), "Радость");
    assert_eq!(app.ui.get_stickers().iter().last().unwrap().title, art);
    app.back().unwrap();
    assert_eq!(app.ui.get_page(), "settings");
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    app.ui.set_draft("черновик".into());
    event(&mut app, &updates, "send-sticker", art);
    assert_eq!(app.view.items[0]["text"], art);
    assert_eq!(app.ui.get_draft(), "черновик");
    app.tx.send(Command::End).unwrap();
    app.ui.hide().unwrap();
}

#[test]
fn update_alert_settings_and_retry_keep_the_current_chat() -> Result<()> {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir()?;
    let (mut app, messages) = worker(dir.path());
    let ui = app.ui.clone_strong();
    w.set_size(PhysicalSize::new(390, 812));
    receive(&mut app, &messages);
    // An automatic check finishes before login. No modal during onboarding.
    let asset = update_service::test_asset();
    app.checked_update(Ok(Some(asset.clone())), true);
    assert!(!ui.get_update_prompt());
    event(&mut app, &messages, "disconnect", "");
    app.foreground = false;
    event(&mut app, &messages, "create", "Саша");
    event(&mut app, &messages, "open", SAVED_MESSAGES);
    ui.set_draft("черновик".into());
    assert!(!ui.get_update_prompt());
    app.foreground = true;
    app.present_update();
    assert!(ui.get_update_prompt());
    render(&w, "update-alert");
    app.update_action("update-open");
    assert!(!ui.get_update_prompt());
    assert!(ui.get_updates_visible());
    assert_eq!(ui.get_update_info().current, env!("CARGO_PKG_VERSION"));
    assert_eq!(ui.get_update_info().version, "9.0.0");
    render(&w, "update-direct");
    app.installer_result(Ok(false), true);
    assert!(ui.get_update_info().status.contains("Разрешите"));
    assert!(!ui.get_update_info().busy);
    app.back()?;
    assert_eq!(ui.get_page(), "chat");
    assert_eq!(ui.get_draft(), "черновик");
    assert!(!ui.get_updates_visible());
    app.checked_update(Ok(Some(asset.clone())), true);
    assert!(!ui.get_update_prompt());
    app.checked_update(Err(anyhow::anyhow!("Нет соединения")), true);
    assert!(ui.get_update_info().error);
    assert!(ui.get_update_info().version.is_empty());
    assert!(ui.get_notice().is_empty());
    app.page("settings");
    ui.set_settings_section(8);
    app.checked_update(Ok(Some(asset)), false);
    assert!(!ui.get_update_prompt());
    assert!(ui.get_updates_visible());
    w.set_size(PhysicalSize::new(320, 570));
    render(&w, "update-compact");
    let mut info = ui.get_update_info();
    info.busy = true;
    info.progress = 42;
    ui.set_update_info(info);
    ui.set_settings_section(1);
    w.set_size(PhysicalSize::new(1120, 800));
    ui.set_settings_section(8);
    render(&w, "update-progress");
    assert_eq!(ui.get_update_info().progress, 42);
    app.installer_result(Ok(true), true);
    assert!(ui.get_update_info().status.contains("Установщик открыт"));
    app.checked_update(Ok(None), false);
    assert!(ui.get_update_info().version.is_empty());
    render(&w, "update-latest");
    app.submit(Command::End)?;
    ui.hide()?;
    Ok(())
}

#[test]
fn update_later_survives_restart_and_only_suppresses_that_version() -> Result<()> {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir()?;
    w.set_size(PhysicalSize::new(390, 812));
    let asset = update_service::test_asset();
    {
        let (mut app, messages) = worker(dir.path());
        receive(&mut app, &messages);
        event(&mut app, &messages, "disconnect", "");
        event(&mut app, &messages, "create", "Саша");
        app.checked_update(Ok(Some(asset.clone())), true);
        assert!(app.ui.get_update_prompt());
        app.back()?;
        assert!(!app.ui.get_update_prompt());
        assert_eq!(app.ui.get_page(), "chats");
        app.submit(Command::End)?;
        app.ui.hide()?;
    }
    let (mut app, messages) = worker(dir.path());
    receive(&mut app, &messages);
    app.checked_update(Ok(Some(asset.clone())), true);
    assert!(!app.ui.get_update_prompt());
    let mut newer = asset;
    newer.version = "9.0.1".into();
    app.checked_update(Ok(Some(newer)), true);
    assert!(app.ui.get_update_prompt());
    app.submit(Command::End)?;
    app.ui.hide()?;
    Ok(())
}
