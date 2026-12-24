//! Update state belongs to the running app, independent of chat and settings routes.
use crate::update_service::{self, Asset};
use crate::{on_ui, platform, settings, App, MainWindow, UpdateInfo};
use anyhow::{ensure, Result};
use serde::{Deserialize, Serialize};
use slint::{ComponentHandle, Timer, TimerMode};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

const DAY: Duration = Duration::from_secs(24 * 60 * 60);
const REMINDER: &str = "update-reminder.json";
static OPEN_REQUESTED: AtomicBool = AtomicBool::new(false);

// Android can deliver the launch intent before Slint or the profile is ready.
#[cfg(any(target_os = "android", target_os = "macos", target_os = "linux"))]
pub(super) fn open_updates() {
    OPEN_REQUESTED.store(true, Ordering::Release);
    crate::dispatch(|app| {
        #[cfg(any(target_os = "macos", target_os = "linux"))]
        {
            use slint::winit_030::WinitWindowAccessor;
            app.ui.window().with_winit_window(|window| {
                window.set_minimized(false);
                window.focus_window();
            });
        }
        app.present_update();
        Ok(())
    });
}

#[derive(Serialize, Deserialize)]
struct Reminder {
    version: String,
    until: i64,
}

pub(super) struct Monitor {
    asset: Option<Asset>,
    reminder: Option<Reminder>,
    pending: bool,
    last_check: Option<Instant>,
    last_alert: Option<(String, Instant)>,
}

impl Monitor {
    pub fn new(ui: &MainWindow, root: &Path) -> Self {
        let supported = update_service::supported();
        ui.set_update_info(UpdateInfo {
            current: env!("CARGO_PKG_VERSION").into(),
            status: if supported {
                "Проверка обновлений на GitHub"
            } else {
                "Установка обновлений с GitHub на этой платформе недоступна."
            }
            .into(),
            progress: -1,
            supported,
            ..Default::default()
        });
        Self {
            asset: None,
            reminder: settings::read(&root.join(REMINDER)).ok().flatten(),
            pending: false,
            last_check: None,
            last_alert: None,
        }
    }

    fn should_alert(&self, version: &str, now: i64) -> bool {
        !self
            .reminder
            .as_ref()
            .is_some_and(|r| r.version == version && r.until > now)
            && !self
                .last_alert
                .as_ref()
                .is_some_and(|(v, time)| v == version && time.elapsed() < DAY)
    }
}

pub(super) fn start(ui: &MainWindow) -> Timer {
    let timer = Timer::default();
    if !ui.get_update_info().supported {
        return timer;
    }
    #[cfg(target_os = "macos")]
    platform::init_update_notifications();
    #[cfg(any(target_os = "macos", target_os = "linux"))]
    {
        use slint::winit_030::{winit::event::WindowEvent, EventResult, WinitWindowAccessor};
        ui.window().on_winit_window_event(|_, event| {
            if let WindowEvent::Focused(active) = event {
                crate::foreground(*active);
            }
            EventResult::Propagate
        });
    }
    let check = || {
        on_ui(|app| {
            app.check_update(true);
            Ok(())
        })
    };
    timer.start(TimerMode::Repeated, DAY, check);
    // Launch from the event loop so even an immediate result has a live dispatcher.
    Timer::single_shot(Duration::ZERO, check);
    timer
}

impl App {
    pub(super) fn resume_updates(&mut self) {
        self.present_update();
        // Window focus can also change when opening a file picker, permission
        // dialog or installer. Avoid bursts of identical API calls.
        if self
            .updates
            .last_check
            .is_none_or(|t| t.elapsed() >= Duration::from_secs(60))
        {
            self.check_update(true);
        }
    }

    pub(super) fn present_update(&mut self) {
        let u = &self.ui;
        if !self.foreground || self.view.me.is_null() || u.get_busy() || u.get_page() == "pairing" {
            return;
        }
        if OPEN_REQUESTED.swap(false, Ordering::AcqRel) {
            self.update_action("update-open");
        } else if u.get_updates_visible() {
            self.updates.pending = false;
        } else if self.updates.pending
            && !u.get_context_menu()
            && !u.get_deleting()
            && !u.get_discarding()
        {
            self.updates.pending = false;
            u.set_update_prompt(true);
            self.focus();
        }
    }

    pub(super) fn close_updates(&mut self) -> bool {
        if self.ui.get_update_prompt() {
            self.ui.set_update_prompt(false);
            if let Some(asset) = &self.updates.asset {
                let reminder = Reminder {
                    version: asset.version.clone(),
                    until: chrono::Utc::now().timestamp() + DAY.as_secs() as i64,
                };
                if let Ok(bytes) = serde_json::to_vec(&reminder) {
                    let _ = settings::save(&self.root.join(REMINDER), bytes);
                }
                self.updates.reminder = Some(reminder);
            }
        } else if self.ui.get_update_open() {
            self.ui.set_update_open(false);
        } else {
            return false;
        }
        self.focus();
        true
    }

    pub(super) fn update_action(&mut self, kind: &str) {
        match kind {
            "update-open" => {
                self.updates.pending = false;
                self.ui.set_update_prompt(false);
                if !self.ui.get_updates_visible() {
                    self.ui.set_update_open(true);
                }
                self.focus();
                if self.updates.asset.is_none() {
                    self.check_update(false);
                }
            }
            "update-check" => self.check_update(false),
            "update-install" => self.install_update(),
            #[cfg(target_os = "macos")]
            "update-security" => {
                if let Err(e) = platform::open_security_settings() {
                    self.update_status(Err(e));
                }
            }
            _ => {}
        }
    }

    fn check_update(&mut self, automatic: bool) {
        let mut info = self.ui.get_update_info();
        if !info.supported || info.busy || self.ui.get_update_prompt() {
            return;
        }
        let first = self.updates.last_check.replace(Instant::now()).is_none();
        info.busy = true;
        info.error = false;
        info.status = "Проверяем обновления…".into();
        self.ui.set_update_info(info);
        let ui = self.ui.as_weak();
        std::thread::spawn(move || {
            if first {
                if let Ok(dir) = platform::update_dir() {
                    update_service::clear_installed(&dir);
                }
            }
            let result = update_service::check();
            let _ = ui.upgrade_in_event_loop(move |_| {
                on_ui(|app| {
                    app.checked_update(result, automatic);
                    Ok(())
                })
            });
        });
    }

    pub(super) fn checked_update(&mut self, result: Result<Option<Asset>>, automatic: bool) {
        let mut info = self.ui.get_update_info();
        info.security = false;
        info.version = Default::default();
        self.updates.asset = None;
        self.updates.pending = false;
        let status = match result {
            Ok(Some(asset)) => {
                let version = asset.version.clone();
                let size = asset.size as f64 / (1024.0 * 1024.0);
                info.version = version.as_str().into();
                self.updates.asset = Some(asset);
                if automatic
                    && !OPEN_REQUESTED.load(Ordering::Acquire)
                    && !self.ui.get_updates_visible()
                    && self
                        .updates
                        .should_alert(&version, chrono::Utc::now().timestamp())
                {
                    self.updates.pending = true;
                    self.updates.last_alert = Some((version.clone(), Instant::now()));
                    #[cfg(any(target_os = "android", target_os = "macos", target_os = "linux"))]
                    if !cfg!(test) {
                        let notify_version = version.clone();
                        std::thread::spawn(move || {
                            let _ = platform::notify_update(&notify_version);
                        });
                    }
                }
                Ok(format!("Доступна версия {version} ({size:.1} МБ)."))
            }
            Ok(None) => Ok("Обновлений нет. У вас актуальная версия Huginn.".to_owned()),
            Err(e) => Err(e),
        };
        self.ui.set_update_info(info);
        self.update_status(status);
        self.present_update();
    }

    fn update_status(&self, status: Result<String>) {
        let mut info = self.ui.get_update_info();
        info.busy = false;
        info.progress = -1;
        info.error = status.is_err();
        info.status = status.unwrap_or_else(|e| e.to_string()).into();
        self.ui.set_update_info(info);
    }

    fn install_update(&mut self) {
        let mut info = self.ui.get_update_info();
        if info.busy || !self.ui.get_updates_visible() {
            return;
        }
        let Some(asset) = self.updates.asset.clone() else {
            return;
        };
        info.busy = true;
        info.error = false;
        info.progress = 0;
        info.status = "Проверяем выпуск, загружаем пакет и сверяем SHA-256…".into();
        self.ui.set_update_info(info);
        let ui = self.ui.as_weak();
        std::thread::spawn(move || {
            let mut verified = false;
            let result = (|| {
                // A release can be withdrawn after the alert or while the user
                // grants Android's permission. Never install a stale cached file.
                ensure!(
                    update_service::check()?.as_ref() == Some(&asset),
                    "Выпуск изменился или отозван. Проверьте обновления ещё раз."
                );
                let path = update_service::download(&asset, &platform::update_dir()?, |percent| {
                    let _ = ui.upgrade_in_event_loop(move |window| {
                        let mut info = window.get_update_info();
                        info.progress = percent.into();
                        window.set_update_info(info);
                    });
                })?;
                verified = true;
                platform::install_update(&path)
            })();
            let _ = ui.upgrade_in_event_loop(move |_| {
                on_ui(|app| {
                    app.installer_result(result, verified);
                    Ok(())
                })
            });
        });
    }

    pub(super) fn installer_result(&self, result: Result<bool>, verified: bool) {
        let mut info = self.ui.get_update_info();
        info.security = verified && cfg!(target_os = "macos");
        self.ui.set_update_info(info);
        self.update_status(result.map(|opened| {
            if opened {
                "Установщик открыт. Завершите установку и перезапустите Huginn."
            } else {
                "Разрешите Huginn установку приложений, затем снова нажмите «Установить обновление»."
            }.to_owned()
        }));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reminder_expires_after_one_day_and_allows_newer_versions() {
        let state = Monitor {
            reminder: Some(Reminder {
                version: "2.0.0".into(),
                until: 86_400,
            }),
            asset: None,
            pending: false,
            last_check: None,
            last_alert: None,
        };
        assert!(!state.should_alert("2.0.0", 86_399));
        assert!(state.should_alert("2.0.0", 86_400));
        assert!(state.should_alert("2.0.1", 1));
    }
}
