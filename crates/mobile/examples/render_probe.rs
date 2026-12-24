//! Exercise the real Slint window and renderer without opening a user profile.
//! Run with SLINT_BACKEND=winit-software or winit-skia-wgpu on macOS.
//! All inputs are internal Slint events. No files, network or system input.
use huginn_mobile::{Bubble, MainWindow};
use slint::{
    platform::{PointerEventButton, WindowEvent},
    ComponentHandle, LogicalPosition, LogicalSize, StyledText, Timer, VecModel,
};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

fn mark(phase: &str) {
    let time = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
    println!("{} {:.3} {phase}", std::process::id(), time.as_secs_f64());
}

fn messages(window: &MainWindow, start: usize) {
    let rows = (start..start + 64).map(|i| {
        let body = format!("Сообщение {i} • тест отрисовки");
        let text = StyledText::from_plain_text(&body);
        Bubble {
            key: i.to_string().into(),
            body: body.into(),
            mine: i.is_multiple_of(2),
            stamp: "12:00".into(),
            styled: text.clone(),
            masked: text,
            ..Default::default()
        }
    });
    window.set_messages(std::rc::Rc::new(rows.collect::<VecModel<_>>()).into());
}

fn focus_composer(ui: &MainWindow) {
    let w = ui.window();
    let size = w.size().to_logical(w.scale_factor());
    let position = LogicalPosition::new(220., size.height - 36.);
    let button = PointerEventButton::Left;
    w.dispatch_event(WindowEvent::PointerMoved { position });
    w.dispatch_event(WindowEvent::PointerPressed { position, button });
    w.dispatch_event(WindowEvent::PointerReleased { position, button });
    w.dispatch_event(WindowEvent::KeyPressed { text: "x".into() });
    w.dispatch_event(WindowEvent::KeyReleased { text: "x".into() });
    assert_eq!(ui.get_draft(), "x", "composer must have focus");
    ui.set_draft("".into());
}

fn step(weak: slint::Weak<MainWindow>, n: usize, batches: usize) {
    let Some(ui) = weak.upgrade() else { return };
    let ms = match n {
        0 => {
            mark("ready");
            3000
        }
        1 => {
            let w = ui.window();
            let size = w.size().to_logical(w.scale_factor());
            println!("logical size {} x {}", size.width, size.height);
            focus_composer(&ui);
            mark("cursor");
            12000
        }
        2..=101 => {
            if n == 2 {
                mark("input");
            }
            ui.set_draft(format!("Строка {n}").into());
            50
        }
        102 => {
            ui.set_draft("".into());
            ui.set_page("chats".into());
            mark("warm");
            5000
        }
        _ => {
            let run = n - 103;
            let batch = run / 251;
            let i = run % 251;
            if batch == batches {
                mark("done");
                slint::quit_event_loop().unwrap();
                return;
            }
            if i == 0 {
                mark(&format!("batch-{}", batch + 1));
            }
            if i == 250 {
                mark(&format!("rest-{}", batch + 1));
                7000
            } else {
                match i % 5 {
                    0 => {
                        let size = if (i / 5).is_multiple_of(2) {
                            (860., 600.)
                        } else {
                            (1600., 900.)
                        };
                        ui.window().set_size(LogicalSize::new(size.0, size.1));
                        messages(&ui, batch * 50 + i / 5);
                        ui.set_page("chat".into());
                    }
                    1 => focus_composer(&ui),
                    2 => ui.set_page("settings".into()),
                    3 => ui.set_page("chat".into()),
                    _ => {
                        ui.set_page("chats".into());
                        ui.set_messages(Default::default());
                    }
                }
                40
            }
        }
    };
    Timer::single_shot(Duration::from_millis(ms), move || {
        step(weak, n + 1, batches)
    });
}

fn main() -> anyhow::Result<()> {
    let batches = std::env::args()
        .nth(1)
        .map(|s| s.parse::<usize>())
        .transpose()?
        .unwrap_or(3);
    let ui = MainWindow::new()?;
    ui.set_cache_history(
        cfg!(target_os = "macos")
            && std::env::var("SLINT_BACKEND").as_deref() != Ok("winit-software"),
    );
    ui.set_page("chat".into());
    ui.set_chat_title("Проверка графики".into());
    ui.set_active("__saved_messages__".into());
    ui.set_offline(true);
    messages(&ui, 0);
    ui.show()?;
    ui.window().set_size(LogicalSize::new(2560., 1282.));
    let weak = ui.as_weak();
    Timer::single_shot(Duration::from_secs(2), move || step(weak, 0, batches));
    slint::run_event_loop()?;
    ui.hide()?;
    Ok(())
}
