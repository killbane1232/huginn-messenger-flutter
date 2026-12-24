//! Use the actual Slint event route, including the scrollable history and
//! composer. Run without a network or account, recording worker actions.
use super::*;
use slint::platform::{Key, PointerEventButton, WindowEvent};

#[test]
fn timeline_tracks_edits_quotes_delivery_and_account_changes() {
    use serde_json::json;
    let rows = slint::VecModel::default();
    let mut previous = Snapshot::default();
    let mut apply = |items: Vec<serde_json::Value>, key: &str| {
        let next = Snapshot {
            active: "chat".into(),
            me: json!({"peer_key":key}),
            items,
            ..Default::default()
        };
        model::update_messages(&rows, &previous, &next, false);
        assert_eq!(rows.row_count(), next.items.len());
        for (i, item) in next.items.iter().enumerate() {
            let row = rows.row_data(i).unwrap();
            let expected = model::bubble(item, &next);
            assert_eq!(row.key, expected.key);
            assert_eq!(row.mine, expected.mine);
            assert_eq!(row.body, expected.body);
            assert_eq!(row.status, expected.status);
            assert_eq!(row.quote, expected.quote);
        }
        previous = next;
    };
    let mut a = json!({"msg_id":"a","text":"hello","author_key":"p"});
    let b = json!({"msg_id":"b","text":"reply","reply_parameters":{"message_id":"a"}});
    let c = json!({"msg_id":"c","text":"new"});
    apply(vec![a.clone()], "p");
    apply(vec![a.clone(), b.clone()], "p");
    a["text"] = json!("edited");
    a["delivery_status"] = json!("queued");
    apply(vec![a.clone(), b.clone()], "p");
    apply(vec![b.clone(), c.clone()], "p");
    apply(vec![a.clone(), b.clone(), c.clone()], "p");
    apply(vec![a, b, c], "other");
    apply(vec![], "other");
}

fn key(window: &MinimalSoftwareWindow, text: SharedString) {
    window
        .window()
        .dispatch_event(WindowEvent::KeyPressed { text: text.clone() });
    window
        .window()
        .dispatch_event(WindowEvent::KeyReleased { text });
    backend::update_timers_and_animations();
}
#[test]
fn composer_and_history_gestures() {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let ui = MainWindow::new().unwrap();
    ui.show().unwrap();
    w.set_size(PhysicalSize::new(390, 812));
    let (tx, rx) = mpsc::channel();
    ui.on_event(move |kind, _, _| {
        if kind != "visibility" {
            tx.send(kind.to_string()).unwrap();
        }
    });
    ui.set_page("chat".into());
    ui.set_chat_title("Избранное".into());
    ui.set_active(SAVED_MESSAGES.into());
    let msg = serde_json::json!({"msg_id":"first","chat_id":SAVED_MESSAGES,"text":"Давайте завтра", "timestamp":"2026-03-11T09:10:11.456789Z"});
    ui.set_messages(model([model::bubble(&msg, &Snapshot::default())]));
    ui.set_send_on_enter(false);
    render(&w, "gesture");
    tap(&w, 175., 772.);
    key(&w, "текст".into());
    key(&w, Key::Return.into());
    key(&w, "ответ".into());
    assert_eq!(ui.get_draft(), "текст\nответ");
    assert!(rx.try_recv().is_err());
    ui.set_send_on_enter(true);
    key(&w, Key::Return.into());
    assert_eq!(rx.try_recv().unwrap(), "send");
    // An update alert may arrive while the composer has keyboard focus.
    ui.set_update_prompt(true);
    render(&w, "update-composer");
    key(&w, Key::Return.into());
    key(&w, "x".into());
    assert!(
        rx.try_recv().is_err(),
        "Enter sent a draft behind the update prompt"
    );
    assert_eq!(ui.get_draft(), "текст\nответ");
    ui.set_update_open(true);
    ui.set_update_prompt(false);
    render(&w, "update-over-chat");
    key(&w, Key::Return.into());
    assert!(rx.try_recv().is_err());
    ui.set_update_open(false);
    ui.set_draft("".into());
    render(&w, "gesture");
    let button = PointerEventButton::Left;
    let start = slint::LogicalPosition::new(330., 707.);
    let end = slint::LogicalPosition::new(200., 707.);
    for event in [
        WindowEvent::PointerMoved { position: start },
        WindowEvent::PointerPressed {
            position: start,
            button,
        },
        WindowEvent::PointerMoved {
            position: slint::LogicalPosition::new(310., 707.),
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
    assert_eq!(rx.try_recv().unwrap(), "reply");
    assert_eq!(ui.get_selected().key, "first");
    assert_eq!(ui.get_page(), "chat");
    w.window().dispatch_event(WindowEvent::PointerPressed {
        position: start,
        button,
    });
    backend::update_timers_and_animations();
    // The swipe recognizer defers forwarding a press to its child. Pump the
    // callbacks for both the gesture timeout and the subsequent long press.
    for _ in 0..10 {
        std::thread::sleep(Duration::from_millis(90));
        backend::update_timers_and_animations();
        if ui.get_page() == "actions" {
            break;
        }
    }
    assert_eq!(ui.get_page(), "actions");
    w.window().dispatch_event(WindowEvent::PointerReleased {
        position: start,
        button,
    });
    ui.hide().unwrap();
}

#[test]
fn masked_reply_and_stable_edit_caption() {
    let w = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    backend::set_platform(Box::new(TestPlatform(w.clone()))).unwrap();
    let dir = tempfile::tempdir().unwrap();
    drop(huginn_core::Core::open(dir.path().join("huginn.db"), "alice").unwrap());
    let (mut app, updates) = worker(dir.path());
    receive(&mut app, &updates);
    event(&mut app, &updates, "open", SAVED_MESSAGES);
    let ui = app.ui.clone_strong();
    for text in ["Первая ||тайна||", "Вторая"] {
        ui.set_draft(text.into());
        event(&mut app, &updates, "send", "");
    }
    ui.set_selected(ui.get_messages().row_data(0).unwrap());
    event(&mut app, &updates, "reply", "");
    assert_eq!(ui.get_reply_title(), "Первая [Спойлер]");
    ui.set_selected(ui.get_messages().row_data(1).unwrap());
    event(&mut app, &updates, "edit", "");
    ui.set_selected(ui.get_messages().row_data(0).unwrap());
    assert_eq!(ui.get_reply_title(), "Вторая");
    assert_eq!(ui.get_draft(), "Вторая");
    event(&mut app, &updates, "cancel-edit", "");
    assert_eq!(ui.get_reply_title(), "Первая [Спойлер]");
    app.tx.send(Command::End).unwrap();
    ui.hide().unwrap();
}
