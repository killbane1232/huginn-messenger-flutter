//! Drive Slint through its touch path. Mouse drags do not pan a ScrollView.
use super::*;
use i_slint_core::input::TouchPhase::{self, Ended, Moved, Started};
use slint::platform::{InternalEvent, WindowEvent};
use std::cell::Cell;

struct Screen {
    ui: MainWindow,
    window: Rc<MinimalSoftwareWindow>,
    clock: Rc<Cell<Duration>>,
    events: mpsc::Receiver<(String, String)>,
}

impl Screen {
    fn new(page: &str, rows: usize) -> Result<Self> {
        let (window, clock) = timed_window()?;
        let ui = MainWindow::new()?;
        ui.show()?;
        window.set_size(PhysicalSize::new(390, 812));
        ui.set_android(true);
        ui.set_page(page.into());
        ui.set_settings_section(-1);
        ui.set_chats(model((0..rows).map(|i| Row {
            key: i.to_string().into(),
            title: format!("Чат {i}").into(),
            ..Default::default()
        })));
        let (tx, events) = mpsc::channel();
        ui.on_event(move |kind, key, _| {
            if kind != "visibility" {
                tx.send((kind.to_string(), key.to_string())).unwrap();
            }
        });
        render(&window, &format!("touch-{page}-{rows}"));
        Ok(Self {
            ui,
            window,
            clock,
            events,
        })
    }
    fn advance(&self, ms: u64) {
        self.clock.set(self.clock.get() + Duration::from_millis(ms));
        backend::update_timers_and_animations();
    }
    fn touch(&self, phase: TouchPhase, x: f32, y: f32) {
        self.window
            .window()
            .dispatch_event(WindowEvent::internal(InternalEvent::Touch {
                id: 0,
                position: i_slint_core::lengths::LogicalPoint::new(x, y),
                phase,
                event_time: None,
                history: Default::default(),
            }));
        self.advance(1);
    }
    fn no_action(&self) {
        assert_eq!(self.events.try_recv(), Err(mpsc::TryRecvError::Empty));
    }
}

#[test]
fn chat_tap_waits_for_release_and_rejects_movement_inside_the_row() -> Result<()> {
    let s = Screen::new("chats", 3)?;
    // A fast flick may reach the list as just Down and Up.
    s.touch(Started, 120., 246.);
    s.touch(Ended, 120., 267.);
    s.no_action();
    // Returning to the original point must not re-arm a tap or long press.
    s.touch(Started, 120., 246.);
    s.advance(160);
    s.touch(Moved, 120., 266.);
    s.touch(Moved, 120., 246.);
    s.advance(600);
    s.touch(Ended, 120., 246.);
    s.no_action();
    s.touch(Started, 120., 246.);
    s.advance(175);
    s.touch(Moved, 122., 248.);
    s.no_action();
    s.touch(Ended, 122., 248.);
    assert_eq!(s.events.try_recv()?, ("open".into(), "0".into()));
    s.no_action();
    Ok(())
}

#[test]
fn settings_drag_does_not_open_a_section_or_toggle_a_switch() -> Result<()> {
    let s = Screen::new("settings", 0)?;
    s.touch(Started, 180., 445.);
    s.advance(180);
    s.touch(Moved, 180., 428.);
    s.touch(Moved, 180., 445.);
    s.touch(Ended, 180., 445.);
    assert_eq!(s.ui.get_settings_section(), -1);
    s.touch(Started, 180., 445.);
    s.advance(120);
    assert_eq!(s.ui.get_settings_section(), -1);
    s.touch(Ended, 180., 445.);
    assert_eq!(s.ui.get_settings_section(), 5);
    s.ui.set_settings_section(2);
    render(&s.window, "touch-switch");
    s.touch(Started, 280., 167.);
    s.touch(Ended, 250., 167.);
    s.no_action();
    s.touch(Started, 280., 167.);
    s.touch(Ended, 281., 167.);
    assert_eq!(s.events.try_recv()?.0, "send-enter");
    s.no_action();
    Ok(())
}

#[test]
fn short_settings_screen_ignores_a_drag_and_accepts_a_later_tap() -> Result<()> {
    let s = Screen::new("settings", 0)?;
    s.window.set_size(PhysicalSize::new(390, 480));
    render(&s.window, "touch-compact-settings");
    s.touch(Started, 180., 385.);
    s.advance(20);
    s.touch(Moved, 150., 385.);
    s.advance(20);
    s.touch(Moved, 180., 385.);
    s.touch(Ended, 180., 385.);
    assert_eq!(s.ui.get_settings_section(), -1);
    s.touch(Started, 180., 385.);
    s.advance(20);
    s.touch(Moved, 180., 321.);
    s.advance(20);
    s.touch(Moved, 180., 240.);
    s.advance(20);
    s.touch(Ended, 180., 190.);
    s.advance(2400);
    render(&s.window, "touch-compact-settings-scrolled");
    s.advance(300);
    assert_eq!(s.ui.get_settings_section(), -1);
    s.touch(Started, 180., 385.);
    s.touch(Ended, 180., 385.);
    assert!(s.ui.get_settings_section() > 4);
    s.no_action();
    Ok(())
}

#[test]
fn short_vertical_flick_moves_chats_and_sideways_swipe_changes_folder() -> Result<()> {
    let s = Screen::new("chats", 80)?;
    s.touch(Started, 165., 631.);
    s.advance(20);
    s.touch(Moved, 165., 589.);
    s.advance(20);
    s.touch(Moved, 165., 391.);
    s.advance(20);
    s.touch(Ended, 165., 320.);
    s.no_action();
    s.advance(2400);
    render(&s.window, "touch-scrolled");
    s.advance(300);
    s.touch(Started, 120., 246.);
    s.touch(Ended, 120., 246.);
    let (kind, key) = s.events.try_recv()?;
    assert_eq!(kind, "open");
    assert_ne!(key, "0", "the first 60ms of the drag were lost");
    s.touch(Started, 285., 440.);
    s.advance(20);
    s.touch(Moved, 222., 440.);
    s.advance(20);
    s.touch(Ended, 90., 440.);
    assert_eq!(s.events.try_recv()?, ("step-folder".into(), "next".into()));
    s.no_action();
    Ok(())
}

#[test]
fn photo_swipes_step_once_and_only_a_tap_closes_the_viewer() -> Result<()> {
    let s = Screen::new("photo", 0)?;
    let (back, closed) = mpsc::channel();
    s.ui.on_back(move || back.send(()).unwrap());
    s.touch(Started, 285., 440.);
    s.advance(20);
    s.touch(Moved, 200., 436.);
    s.no_action();
    s.touch(Ended, 90., 426.);
    assert_eq!(s.events.try_recv()?, ("step-photo".into(), "next".into()));
    // A quick flick can arrive without a separate Move.
    s.touch(Started, 90., 440.);
    s.touch(Ended, 285., 440.);
    assert_eq!(s.events.try_recv()?, ("step-photo".into(), "prev".into()));
    s.touch(Started, 195., 510.);
    s.touch(Moved, 205., 412.);
    s.touch(Ended, 209., 300.);
    s.no_action();
    assert_eq!(closed.try_recv(), Err(mpsc::TryRecvError::Empty));
    s.touch(Started, 195., 405.);
    s.touch(Ended, 197., 406.);
    closed.try_recv()?;
    s.no_action();
    Ok(())
}

#[test]
fn folder_swipe_tolerates_vertical_drift() -> Result<()> {
    let s = Screen::new("chats", 80)?;
    s.touch(Started, 285., 440.);
    s.advance(20);
    s.touch(Moved, 222., 436.);
    s.advance(20);
    s.touch(Moved, 135., 428.);
    s.advance(20);
    s.touch(Ended, 90., 426.);
    assert_eq!(s.events.try_recv()?, ("step-folder".into(), "next".into()));
    s.no_action();
    s.advance(2400);
    s.touch(Started, 90., 440.);
    s.advance(20);
    s.touch(Moved, 140., 445.);
    s.advance(20);
    s.touch(Moved, 200., 455.);
    s.advance(20);
    s.touch(Ended, 260., 460.);
    assert_eq!(s.events.try_recv()?, ("step-folder".into(), "prev".into()));
    s.no_action();
    Ok(())
}

#[test]
fn delayed_press_does_not_turn_a_drag_into_a_tap() -> Result<()> {
    let s = Screen::new("chats", 80)?;
    s.touch(Started, 120., 246.);
    s.advance(20);
    s.touch(Moved, 148., 246.);
    s.advance(20);
    s.touch(Moved, 120., 246.);
    s.touch(Ended, 120., 246.);
    s.no_action();
    s.touch(Started, 260., 318.);
    s.touch(Ended, 260., 318.);
    assert_eq!(s.events.try_recv()?, ("open".into(), "1".into()));
    Ok(())
}

#[test]
fn delayed_press_does_not_open_a_replacement_chat() -> Result<()> {
    let s = Screen::new("chats", 80)?;
    s.touch(Started, 120., 246.);
    s.advance(20);
    s.ui.set_chats(model((0..80).map(|i| Row {
        key: format!("replacement-{i}").into(),
        ..Default::default()
    })));
    s.advance(20);
    s.touch(Ended, 120., 246.);
    s.no_action();
    s.touch(Started, 120., 246.);
    s.touch(Ended, 120., 246.);
    assert_eq!(
        s.events.try_recv()?,
        ("open".into(), "replacement-0".into())
    );
    Ok(())
}

#[test]
fn touching_a_moving_list_stops_it_without_opening_a_chat() -> Result<()> {
    let s = Screen::new("chats", 80)?;
    s.touch(Started, 165., 631.);
    for y in [605., 535., 470., 410.] {
        s.advance(16);
        s.touch(Moved, 165., y);
    }
    s.touch(Ended, 165., 390.);
    for _ in 0..8 {
        s.advance(16);
        render(&s.window, "inertia");
    }
    s.touch(Started, 120., 355.);
    s.advance(140);
    s.touch(Ended, 120., 355.);
    s.no_action();
    s.touch(Started, 120., 355.);
    s.touch(Ended, 120., 355.);
    assert_eq!(s.events.try_recv()?.0, "open");
    s.no_action();
    Ok(())
}

#[test]
fn holding_a_chat_opens_only_the_menu_and_recycled_rows_ignore_old_touches() -> Result<()> {
    let s = Screen::new("chats", 3)?;
    s.touch(Started, 120., 246.);
    s.advance(520);
    assert_eq!(s.events.try_recv()?, ("context".into(), "0".into()));
    s.touch(Ended, 120., 246.);
    s.no_action();
    s.touch(Started, 120., 246.);
    s.ui.set_chats(model([Row {
        key: "replacement".into(),
        ..Default::default()
    }]));
    render(&s.window, "replacement");
    s.touch(Ended, 120., 246.);
    s.no_action();
    Ok(())
}
