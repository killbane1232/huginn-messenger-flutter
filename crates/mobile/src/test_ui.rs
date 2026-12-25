//! Exercise the real Slint component, worker and SQLite file without requiring
//! a simulator or an interactive desktop. Never opens a real profile.
use super::*;
use huginn_core::SAVED_MESSAGES;
use slint::{
    platform::{
        self as backend,
        software_renderer::{MinimalSoftwareWindow, RepaintBufferType},
        WindowAdapter,
    },
    Model, PhysicalSize, Rgb8Pixel,
};
use std::{rc::Rc, sync::mpsc, time::Duration};

struct TestPlatform(Rc<MinimalSoftwareWindow>);
impl backend::Platform for TestPlatform {
    fn create_window_adapter(&self) -> Result<Rc<dyn WindowAdapter>, slint::PlatformError> {
        Ok(self.0.clone())
    }
}
fn render(w: &MinimalSoftwareWindow, page: &str) {
    backend::update_timers_and_animations();
    let size = w.size();
    let mut buffer = vec![Rgb8Pixel::default(); (size.width * size.height) as usize];
    w.window().request_redraw();
    assert!(w.draw_if_needed(|r| {
        r.render(&mut buffer, size.width as usize);
    }));
    assert!(buffer.iter().any(|p| *p != buffer[0]), "blank page {page}");
    if let Some(dir) = std::env::var_os("HUGINN_TEST_RENDER") {
        let path = PathBuf::from(dir).join(format!("{page}.png"));
        let mut encoder = png::Encoder::new(
            std::fs::File::create(path).unwrap(),
            size.width,
            size.height,
        );
        encoder.set_color(png::ColorType::Rgb);
        let mut writer = encoder.write_header().unwrap();
        writer
            .write_image_data(
                &buffer
                    .iter()
                    .flat_map(|p| [p.r, p.g, p.b])
                    .collect::<Vec<_>>(),
            )
            .unwrap();
    }
}

#[test]
fn desktop_starts_in_landscape_and_still_adapts_to_a_narrow_window() -> Result<()> {
    use i_slint_core::{item_tree::ItemTreeRc, layout::Orientation, window::WindowInner};

    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone())))?;
    let ui = MainWindow::new()?;
    let preferred = || {
        let tree = WindowInner::from_pub(ui.window()).component();
        let root = ItemTreeRc::borrow_pin(&tree);
        let size = |axis| root.as_ref().layout_info(axis).preferred_bounded() as u32;
        (size(Orientation::Horizontal), size(Orientation::Vertical))
    };
    let (width, height) = preferred();
    assert_eq!((width, height), (1024, 680));
    ui.show()?;
    w.set_size(PhysicalSize::new(width, height));
    ui.set_page("settings".into());
    ui.set_settings_section(-1);
    render(&w, "settings-desktop-default");
    assert!(ui.get_wide_settings());
    tap(&w, 155., 626.);
    assert_eq!(ui.get_settings_section(), 8);
    ui.set_settings_section(-1);
    w.set_size(PhysicalSize::new(390, 812));
    render(&w, "settings-desktop-resized");
    assert!(!ui.get_wide_settings());
    ui.set_android(true);
    assert_eq!(preferred(), (414, 820));
    ui.set_android(false);
    ui.set_ios(true);
    assert_eq!(preferred(), (414, 820));
    ui.hide()?;
    Ok(())
}

type Updates = mpsc::Receiver<(Option<Snapshot>, Option<String>)>;
fn worker(dir: &std::path::Path) -> (App, Updates) {
    let ui = MainWindow::new().unwrap();
    ui.show().unwrap();
    let (to_ui, from_client) = mpsc::channel();
    let tx = client::start(dir.into(), move |v, e| {
        let _ = to_ui.send((v, e));
    });
    (App::new(ui, tx, dir.into()), from_client)
}
fn receive_until(app: &mut App, updates: &Updates, done: impl Fn(&Snapshot) -> bool) -> Result<()> {
    loop {
        let (snapshot, err) = updates.recv_timeout(Duration::from_secs(8))?;
        assert_eq!(err, None);
        let received = snapshot.as_ref().is_some_and(&done);
        app.update(snapshot, err);
        if received {
            return Ok(());
        }
    }
}

fn receive(app: &mut App, updates: &Updates) {
    while app.ui.get_busy() {
        let (snapshot, err) = updates
            .recv_timeout(Duration::from_secs(8))
            .expect("client timed out");
        assert_eq!(err, None);
        app.update(snapshot, err);
    }
}
fn event(app: &mut App, updates: &Updates, k: &str, a: &str) {
    app.event(k, a.into(), String::new()).unwrap();
    receive(app, updates);
}
#[test]
fn profile_saved_group_restart() {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let (mut app, updates) = worker(dir.path());
    w.set_size(PhysicalSize::new(390, 812));
    receive(&mut app, &updates);
    assert_eq!(app.ui.get_page(), "network");
    render(&w, "first-network");
    event(&mut app, &updates, "disconnect", "");
    assert_eq!(app.ui.get_page(), "welcome");
    render(&w, "welcome");
    event(&mut app, &updates, "create", "Ира");
    assert_eq!(app.ui.get_page(), "chats");
    assert_eq!(app.ui.get_chats().row_count(), 1);
    let account = app.ui.get_my_link();
    assert!(account.starts_with("huginn://peer/"));
    render(&w, "home");
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    assert_eq!(app.ui.get_page(), "chat");
    assert!(!app.ui.get_chat_title().is_empty());
    render(&w, "empty");
    app.ui.set_draft("Встреча в среду".into());
    event(&mut app, &updates, "send", "");
    assert!(app.ui.get_draft().is_empty());
    let first = app.ui.get_messages().row_data(0).unwrap();
    assert_eq!(first.body, "Встреча в среду");
    assert!(first.mine && first.editable);
    app.ui.set_selected(first);
    app.ui.set_draft("черновик".into());
    event(&mut app, &updates, "edit", "");
    app.ui.set_draft("Встреча в четверг".into());
    event(&mut app, &updates, "send", "");
    assert_eq!(app.ui.get_draft(), "черновик");
    let edited = app.ui.get_messages().row_data(0).unwrap();
    assert_eq!(edited.body, "Встреча в четверг");
    app.ui.set_selected(edited);
    event(&mut app, &updates, "reply", "");
    let file = dir.path().join("Расписание.txt");
    std::fs::write(&file, b"Thursday").unwrap();
    app.picked(file).unwrap();
    app.ui
        .set_draft("Сохранил актуальное расписание на следующую неделю".into());
    event(&mut app, &updates, "send", "");
    let reply = app.ui.get_messages().row_data(1).unwrap();
    assert_eq!(reply.files.row_count(), 1);
    assert!(reply.quote.contains("четверг"));
    render(&w, "messages");
    app.ui.set_draft("на потом".into());
    app.back().unwrap();
    receive(&mut app, &updates);
    event(&mut app, &updates, "group", "Волонтёры");
    assert!(app.ui.get_group());
    assert!(app.ui.get_draft().is_empty());
    app.back().unwrap();
    receive(&mut app, &updates);
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    assert_eq!(app.ui.get_draft(), "на потом");
    app.back().unwrap();
    receive(&mut app, &updates);
    event(&mut app, &updates, "dark", "");
    event(&mut app, &updates, "new-folder", "Мои");
    for page in [
        "chats",
        "settings",
        "share",
        "network",
        "new",
        "pairing",
        "stickers",
        "downloads",
        "manage",
        "actions",
        "forward",
        "folder",
    ] {
        app.page(page);
        render(&w, page);
    }
    app.tx.send(Command::End).unwrap();
    app.ui.hide().unwrap();
    drop(app);
    while updates.recv_timeout(Duration::from_secs(2)).is_ok() {}
    let (mut app, updates) = worker(dir.path());
    receive(&mut app, &updates);
    assert_eq!(app.ui.get_page(), "chats");
    assert!(app.ui.get_dark());
    assert_eq!(app.ui.get_my_link(), account);
    assert_eq!(app.ui.get_folders().row_count(), 5);
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    assert_eq!(app.ui.get_messages().row_count(), 2);
    app.tx.send(Command::End).unwrap();
    app.ui.hide().unwrap();
}

fn tap(w: &MinimalSoftwareWindow, x: f32, y: f32) {
    use slint::platform::{PointerEventButton, WindowEvent};
    let position = slint::LogicalPosition::new(x, y);
    let button = PointerEventButton::Left;
    for event in [
        WindowEvent::PointerMoved { position },
        WindowEvent::PointerPressed { position, button },
        WindowEvent::PointerReleased { position, button },
    ] {
        w.window().dispatch_event(event);
    }
    backend::update_timers_and_animations();
}
#[test]
fn send_stays_above_the_keyboard_and_navigation_bar() -> Result<()> {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let ui = MainWindow::new()?;
    ui.set_android(true);
    ui.set_page("chat".into());
    ui.set_draft("Черновик".into());
    let (tx, rx) = mpsc::channel();
    ui.on_event(move |kind, _, _| {
        if kind != "visibility" {
            tx.send(kind).unwrap();
        }
    });
    ui.show()?;
    // The IME includes the navigation strip. Test actual hit targets, including
    // after a resize and after the keyboard is dismissed again.
    for (name, width, height, nav, top, ime, bottom) in [
        ("buttons", 390, 812, 48., 0., 0., 764.),
        ("buttons-ime", 390, 812, 48., 486., 326., 486.),
        ("resized-ime", 390, 486, 0., 486., 326., 486.),
        ("landscape-side-bar", 812, 390, 0., 0., 390., 390.),
        ("landscape-ime", 812, 390, 0., 116., 274., 116.),
        ("gestures-ime", 390, 812, 24., 510., 302., 510.),
        ("gestures", 390, 812, 24., 0., 0., 788.),
    ] {
        w.set_size(PhysicalSize::new(width, height));
        ui.set_navigation_bottom(nav);
        ui.set_keyboard_top(top);
        ui.set_keyboard_height(ime);
        render(&w, name);
        let x = width as f32 - 31.;
        tap(&w, x, bottom + 6.);
        assert!(rx.try_recv().is_err(), "{name}: tap under keyboard or bar");
        tap(&w, x, bottom - 35.);
        assert_eq!(rx.try_recv().as_deref(), Ok("send"), "{name}");
        assert_eq!(ui.get_draft(), "Черновик");
    }
    ui.hide()?;
    Ok(())
}

#[test]
fn tap_through_chat() {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let (app, updates) = worker(dir.path());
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
    w.set_size(PhysicalSize::new(390, 812));
    wait();
    assert_eq!(ui.get_page(), "network");
    ui.invoke_back();
    assert_eq!(ui.get_page(), "welcome");
    ui.set_login("Саша".into());
    render(&w, "signup");
    tap(&w, 192., 463.);
    wait();
    assert_eq!(ui.get_page(), "chats");
    render(&w, "list");
    tap(&w, 170., 246.);
    wait();
    assert_eq!(ui.get_active(), SAVED_MESSAGES);
    ui.set_draft("привет".into());
    render(&w, "draft");
    tap(&w, 360., 772.);
    wait();
    assert_eq!(ui.get_messages().row_count(), 1);
    render(&w, "note");
    tap(&w, 330., 707.);
    assert_eq!(ui.get_page(), "actions");
    assert_eq!(ui.get_selected().body, "привет");
    render(&w, "options");
    tap(&w, 26., 22.);
    assert_eq!(ui.get_page(), "chat");
    w.set_size(PhysicalSize::new(320, 530));
    render(&w, "compact");
    tap(&w, 25., 21.);
    wait();
    assert_eq!(ui.get_page(), "chats");
    on_ui(|app| app.submit(Command::End));
    ui.hide().unwrap();
    APP.set(None);
}

#[path = "draft_tests.rs"]
mod draft_tests;

#[path = "image_tests.rs"]
mod image_tests;

#[path = "chat_tests.rs"]
mod chat_tests;

#[path = "settings_test.rs"]
mod settings_test;

#[path = "touch_tests.rs"]
mod touch_tests;

#[test]
fn back_unwinds_one_layer_at_a_time() -> Result<()> {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir()?;
    let (mut app, updates) = worker(dir.path());
    w.set_size(PhysicalSize::new(390, 812));
    receive(&mut app, &updates);
    let ui = app.ui.clone_strong();
    ui.set_source_page("restore".into());
    app.page("nodes");
    for expected in ["network", "restore", "welcome"] {
        app.back()?;
        assert_eq!(ui.get_page(), expected);
    }

    event(&mut app, &updates, "create", "Саша");
    ui.set_query("example".into());
    ui.set_context_menu(true);
    ui.set_context_action("folders".into());
    app.back()?;
    assert!(ui.get_context_menu() && ui.get_context_action().is_empty());
    app.back()?;
    assert!(!ui.get_context_menu());
    assert_eq!(ui.get_query(), "example");
    app.back()?;
    assert!(ui.get_query().is_empty());
    assert_eq!(ui.get_page(), "chats");
    for page in ["folder", "storage", "manage"] {
        app.page(page);
        ui.set_deleting(true);
        app.back()?;
        assert!(!ui.get_deleting());
        assert_eq!(ui.get_page(), page);
    }
    app.page("settings");
    ui.set_settings_section(0);
    app.back()?;
    assert_eq!(ui.get_settings_section(), -1);
    assert_eq!(ui.get_page(), "settings");
    app.back()?;
    assert_eq!(ui.get_page(), "chats");

    event(&mut app, &updates, "open", SAVED_MESSAGES);
    ui.set_draft("черновик".into());
    ui.set_discarding(true);
    app.back()?;
    assert!(!ui.get_discarding());
    assert_eq!(ui.get_page(), "chat");
    app.back()?;
    receive(&mut app, &updates);
    assert_eq!(ui.get_page(), "chats");
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    assert_eq!(ui.get_draft(), "черновик");
    app.tx.send(Command::End).unwrap();
    ui.hide()?;
    Ok(())
}

#[test]
fn first_run_configuration_preserves_login_before_profile_creation() {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let (mut app, updates) = worker(dir.path());
    receive(&mut app, &updates);
    let u = app.ui.clone_strong();
    w.set_size(PhysicalSize::new(390, 812));
    u.set_login("Мария".into());
    u.set_auto(false);
    u.set_destination("rns://0123456789abcdef0123456789abcdef".into());
    u.set_host("127.0.0.1".into());
    event(&mut app, &updates, "connect", "");
    assert!(u.get_configured());
    assert_eq!(u.get_page(), "welcome");
    assert!(!dir.path().join("huginn.db").exists());
    app.page("restore");
    render(&w, "first-restore");
    app.back().unwrap();
    app.page("network");
    event(&mut app, &updates, "disconnect", "");
    assert_eq!(u.get_page(), "welcome");
    assert_eq!(u.get_login(), "Мария");
    assert!(!u.get_configured());
    assert!(!dir.path().join("huginn.db").exists());
    app.tx.send(Command::End).unwrap();
    u.hide().unwrap();
}

#[test]
fn offline_new_peer_keeps_failed_message_until_retry() -> Result<()> {
    use huginn_core::Core;
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone())))?;
    let dir = tempfile::tempdir()?;
    let core = Core::open(dir.path().join("huginn.db"), "Ира")?;
    let other = Core::open(":memory:", "Михаил")?;
    let key = other.me()?["peer_key"].as_str().unwrap().to_owned();
    let (mut app, updates) = worker(dir.path());
    w.set_size(PhysicalSize::new(390, 812));
    receive(&mut app, &updates);
    event(&mut app, &updates, "resolve", &settings::peer_link(&key));
    let ui = app.ui.clone_strong();
    assert_eq!(ui.get_chats().row_count(), 1);
    ui.set_draft("Привет!".into());
    event(&mut app, &updates, "send", "");
    let failed = ui.get_messages().row_data(0).unwrap();
    assert!(failed.failed && !failed.expired);
    assert!(ui.get_draft().is_empty());
    assert_eq!(ui.get_chats().row_count(), 2);
    render(&w, "failed-message");
    event(&mut app, &updates, "discard", &failed.key);
    assert_eq!(ui.get_messages().row_count(), 0);
    let file = dir.path().join("Встреча.txt");
    std::fs::write(&file, b"Friday")?;
    app.picked(file)?;
    event(&mut app, &updates, "send", "");
    let pending = ui.get_messages().row_data(0).unwrap();
    assert!(pending.failed);
    assert_eq!(pending.files.row_count(), 1);
    core.upsert_peer(&other.set_peer_id("phone")?)?;
    event(&mut app, &updates, "retry", &pending.key);
    assert_eq!(ui.get_messages().row_count(), 1);
    let queued = ui.get_messages().row_data(0).unwrap();
    assert_eq!(queued.key, pending.key);
    assert_eq!(queued.files.row_count(), 1);
    assert!(!queued.failed);
    assert_eq!(core.message(&queued.key)?["delivery_status"], "queued");
    app.submit(Command::End)?;
    ui.hide()?;
    Ok(())
}

// Advance gestures and animations independently of the test machine's speed.
fn timed_window() -> Result<(Rc<MinimalSoftwareWindow>, Rc<std::cell::Cell<Duration>>)> {
    use std::cell::Cell;
    struct ScrollPlatform(Rc<MinimalSoftwareWindow>, Rc<Cell<Duration>>);
    impl backend::Platform for ScrollPlatform {
        fn create_window_adapter(&self) -> Result<Rc<dyn WindowAdapter>, slint::PlatformError> {
            Ok(self.0.clone())
        }
        fn duration_since_start(&self) -> Duration {
            self.1.get()
        }
    }
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    let clock = Rc::new(Cell::new(Duration::ZERO));
    backend::set_platform(Box::new(ScrollPlatform(w.clone(), clock.clone())))?;
    Ok((w, clock))
}

#[test]
fn rapid_chat_scroll_recycles_rows_and_opens_the_visible_chat() -> Result<()> {
    use std::collections::HashSet;
    let (w, clock) = timed_window()?;
    let ui = MainWindow::new()?;
    ui.show()?;
    w.set_size(PhysicalSize::new(390, 812));
    ui.set_android(true);
    ui.set_page("chats".into());
    let reads = Rc::new(RefCell::new(HashSet::new()));
    let seen = reads.clone();
    let rows = slint::ModelExt::map(10_000usize, move |i| {
        seen.borrow_mut().insert(i);
        Row {
            key: i.to_string().into(),
            title: format!("Чат {i}").into(),
            group: i < 50,
            header: match i {
                0 => "Группы",
                50 => "Пиры",
                _ => "",
            }
            .into(),
            sections: if i < 50 { 1 } else { 2 },
            ..Default::default()
        }
    });
    ui.set_chats(Rc::new(rows).into());
    let (tx, rx) = mpsc::channel();
    ui.on_event(move |kind, key, _| {
        if kind != "visibility" {
            tx.send((kind.to_string(), key.to_string())).unwrap();
        }
    });
    render(&w, "many-chats");
    assert!(reads.borrow().len() < 24);
    let scroll = |delta_y, expected: i32, budget| {
        reads.borrow_mut().clear();
        w.window()
            .dispatch_event(backend::WindowEvent::PointerScrolled {
                position: slint::LogicalPosition::new(130., 475.),
                delta_x: 0.,
                delta_y,
            });
        clock.set(clock.get() + Duration::from_millis(300));
        render(&w, "scrolled-chats");
        tap(&w, 125., 246.);
        assert_eq!(
            rx.try_recv().unwrap(),
            ("open".into(), expected.to_string())
        );
        assert!(reads.borrow().len() <= budget, "{:?}", reads.borrow());
    };
    // Jump across both 37px headers, then advance only one 72px row.
    scroll(-(5000. * 72. + 74.), 5000, 20);
    scroll(-72., 5001, 1);
    scroll(-8., 5001, 0);
    scroll(8., 5001, 0);
    scroll(5000. * 72. + 37., 1, 20);
    // Narrow the view while scrolled: no stale recycled click targets.
    ui.set_query("единственный".into());
    ui.set_chats(model([Row {
        key: "only".into(),
        title: "Единственный".into(),
        ..Default::default()
    }]));
    render(&w, "filtered-chats");
    tap(&w, 125., 246.);
    assert_eq!(rx.try_recv()?, ("open".into(), "only".into()));
    ui.hide()?;
    Ok(())
}

#[test]
fn home_sections_swipe_context_menu_and_links() -> Result<()> {
    use huginn_core::Core;
    use serde_json::json;
    use slint::platform::{PointerEventButton, WindowEvent};
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone())))?;
    let dir = tempfile::tempdir()?;
    let core = Core::open(dir.path().join("huginn.db"), "Ира")?;
    let other = Core::open(":memory:", "Анна")?;
    let key = other.me()?["peer_key"].as_str().unwrap().to_owned();
    core.upsert_peer(&other.set_peer_id("phone")?)?;
    core.rename_peer(&key, "Аня")?;
    let group = core.create_group("Волонтёры")?;
    let group_id = group["uid"].as_str().unwrap();
    core.send(SAVED_MESSAGES, "Встреча в четверг")?;
    let time = chrono::Utc::now().to_rfc3339();
    for (id, chat, text) in [
        ("team", group_id, "Буду к восьми"),
        ("hello", key.as_str(), "До встречи!"),
    ] {
        core.receive(
            &json!({"msg_id":id,"author_key":key,"chat_id":chat,"text":text,"timestamp":time}),
        )?;
    }
    drop(core);
    let (app, updates) = worker(dir.path());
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
    wait();
    w.set_size(PhysicalSize::new(1024, 680));
    render(&w, "inbox-desktop-default");
    w.set_size(PhysicalSize::new(390, 812));
    ui.set_android(true);
    let rows = ui.get_chats();
    assert_eq!(rows.row_count(), 3);
    assert_eq!(rows.row_data(0).unwrap().key, SAVED_MESSAGES);
    assert_eq!(
        rows.iter().map(|r| r.sections).collect::<Vec<_>>(),
        [0, 1, 2]
    );
    assert_eq!(rows.row_data(1).unwrap().note, "Аня: Буду к восьми");
    assert_eq!(rows.row_data(2).unwrap().title, "Аня");
    assert_eq!(ui.get_folders().row_data(0).unwrap().badge, "2");
    render(&w, "inbox");
    let start = slint::LogicalPosition::new(316., 634.);
    let end = slint::LogicalPosition::new(45., 634.);
    let button = PointerEventButton::Left;
    for event in [
        WindowEvent::PointerMoved { position: start },
        WindowEvent::PointerPressed {
            position: start,
            button,
        },
        WindowEvent::PointerMoved {
            position: slint::LogicalPosition::new(270., 634.),
        },
        WindowEvent::PointerMoved { position: end },
        WindowEvent::PointerReleased {
            position: end,
            button,
        },
    ] {
        w.window().dispatch_event(event);
        backend::update_timers_and_animations();
    }
    assert_eq!(ui.get_filter(), "unread");
    assert_eq!(ui.get_chats().row_count(), 2);
    ui.invoke_event("filter".into(), "all".into(), "".into());
    render(&w, "after-swipe");
    let position = slint::LogicalPosition::new(120., 461.);
    w.window()
        .dispatch_event(WindowEvent::PointerPressed { position, button });
    for _ in 0..11 {
        std::thread::sleep(Duration::from_millis(85));
        backend::update_timers_and_animations();
        if ui.get_context_menu() {
            break;
        }
    }
    w.window()
        .dispatch_event(WindowEvent::PointerReleased { position, button });
    assert!(ui.get_context_menu());
    assert_eq!(ui.get_context_row().key, key);
    assert_eq!(ui.get_page(), "chats");
    render(&w, "chat-context");
    ui.invoke_event("new-folder".into(), "Друзья".into(), key.clone().into());
    wait();
    assert_eq!(
        ui.get_context_folders().row_data(0).unwrap().title,
        "✓  Друзья"
    );
    ui.invoke_back();
    ui.invoke_event("filter".into(), "custom:Друзья".into(), "".into());
    assert_eq!(ui.get_chats().row_count(), 1);
    assert_eq!(ui.get_chats().row_data(0).unwrap().sections, 1);
    render(&w, "friends");
    w.set_size(PhysicalSize::new(820, 390));
    render(&w, "landscape");
    w.set_size(PhysicalSize::new(390, 812));
    let target = Core::open(":memory:", "Михаил")?.me()?;
    let link = settings::peer_link(field(&target, "peer_key"));
    ui.set_query(link.as_str().into());
    ui.invoke_event("filter".into(), "personal".into(), "".into());
    assert_eq!(ui.get_filter(), "all");
    assert_eq!(ui.get_link_target(), "Михаил");
    render(&w, "link");
    tap(&w, 180., 241.);
    wait();
    assert_eq!(ui.get_active(), field(&target, "peer_key"));
    assert_eq!(ui.get_chat_title(), "Михаил");
    ui.invoke_back();
    wait();
    assert!(ui.get_query().is_empty());
    assert_eq!(ui.get_chats().row_count(), 3);
    tap(&w, 365., 26.);
    assert_eq!(ui.get_page(), "settings");
    ui.invoke_back();
    render(&w, "back-home");
    tap(&w, 311., 26.);
    assert_eq!(ui.get_page(), "downloads");
    ui.invoke_back();
    assert_eq!(ui.get_page(), "chats");
    on_ui(|app| app.submit(Command::End));
    ui.hide()?;
    APP.set(None);
    Ok(())
}
