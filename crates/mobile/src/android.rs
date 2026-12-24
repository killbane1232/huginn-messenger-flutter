//! NativeActivity lifecycle and the small subset of services requiring a Java context.
use crate::client::{self, Command};
use android_activity::{AndroidApp, MainEvent, PollEvent};
use anyhow::{bail, ensure, Context, Result};
use jni::objects::{GlobalRef, JClass, JObject, JString, JValue};
use jni::{JNIEnv, JavaVM};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc::Sender, Arc, Mutex, OnceLock};
use std::thread::ThreadId;

type ContextRef = (JavaVM, GlobalRef);
struct Activity {
    thread: ThreadId,
    context: Arc<ContextRef>,
}
static ACTIVITY: Mutex<Option<Activity>> = Mutex::new(None);
static APPLICATION: OnceLock<ContextRef> = OnceLock::new();
static CLIENT: OnceLock<Sender<Command>> = OnceLock::new();
static RESUMED: AtomicBool = AtomicBool::new(false);

#[no_mangle]
extern "system" fn Java_com_huginn_rustclient_HuginnApplication_initialize(
    mut env: JNIEnv,
    application: JObject,
) {
    match env
        .get_java_vm()
        .and_then(|vm| Ok((vm, env.new_global_ref(application)?)))
    {
        Ok(context) => {
            let _ = APPLICATION.set(context);
        }
        Err(_) => {
            let _ = env.throw_new(
                "java/lang/IllegalStateException",
                "Missing application context",
            );
        }
    }
}

// Activity creation and sticky service restart can race. Only the first
// caller opens the database and starts the network worker for this process.
pub fn client(root: PathBuf) -> &'static Sender<Command> {
    CLIENT.get_or_init(|| {
        client::spawn(root, None, |window, view, error| {
            // A slow command can outlive its Activity. Slint's dispatcher is
            // process-wide, but each NativeActivity has a new android_main thread.
            if current(window) {
                crate::dispatch(move |app| {
                    if std::thread::current().id() == window {
                        app.update(view, error);
                    }
                    Ok(())
                });
            }
        })
    })
}

#[no_mangle]
extern "system" fn Java_com_huginn_rustclient_NetworkService_ensureClient(
    mut env: JNIEnv,
    _: JClass,
    root: JString,
) {
    if let Ok(path) = env.get_string(&root).map(String::from) {
        client(path.into());
    } else {
        network(false, false);
    }
}

fn current(window: ThreadId) -> bool {
    ACTIVITY
        .lock()
        .unwrap()
        .as_ref()
        .is_some_and(|a| a.thread == window)
}
pub fn resumed(window: ThreadId) -> bool {
    RESUMED.load(Ordering::Acquire) && current(window)
}

fn call<T>(f: impl FnOnce(&mut JNIEnv, &JObject) -> Result<T>) -> Result<T> {
    // APK validation may take time and launching the installer requires the
    // Java UI thread. Keep the Activity alive without blocking lifecycle calls.
    let current = ACTIVITY
        .lock()
        .unwrap()
        .as_ref()
        .map(|a| a.context.clone())
        .context("Activity unavailable")?;
    call_on(&current, f)
}
fn application<T>(f: impl FnOnce(&mut JNIEnv, &JObject) -> Result<T>) -> Result<T> {
    call_on(APPLICATION.get().context("Application unavailable")?, f)
}
fn call_on<T>(
    (vm, context): &ContextRef,
    f: impl FnOnce(&mut JNIEnv, &JObject) -> Result<T>,
) -> Result<T> {
    let mut env = vm.attach_current_thread()?;
    let res = env.with_local_frame(12, |env| f(env, context.as_obj()));
    if env.exception_check()? {
        env.exception_clear()?;
    }
    res
}
fn action(name: &str) -> Result<()> {
    call(|env, obj| {
        env.call_method(obj, name, "()V", &[])?;
        Ok(())
    })
}
pub fn scan() -> Result<()> {
    action("scanCode")
}
pub fn pick(multiple: bool) -> Result<()> {
    call(|env, obj| {
        env.call_method(obj, "chooseFile", "(Z)V", &[JValue::Bool(multiple.into())])?;
        Ok(())
    })
}
pub fn share(path: &Path) -> Result<()> {
    call(|env, obj| {
        let path = env.new_string(path.to_string_lossy())?;
        env.call_method(
            obj,
            "saveFile",
            "(Ljava/lang/String;)V",
            &[JValue::Object(&path)],
        )?;
        Ok(())
    })
}
pub fn background() {
    let _ = action("background");
}
pub fn request_notifications() {
    let _ = action("requestAlerts");
}
pub fn network(enabled: bool, auto: bool) {
    let _ = application(|env, obj| {
        env.call_method(
            obj,
            "setNetwork",
            "(ZZ)V",
            &[JValue::Bool(enabled.into()), JValue::Bool(auto.into())],
        )?;
        Ok(())
    });
}
pub fn alert_settings() -> Result<()> {
    action("alertSettings")
}
pub fn update_dir() -> Result<PathBuf> {
    call(|env, obj| {
        let directory = env
            .call_method(obj, "updateDirectory", "()Ljava/lang/String;", &[])?
            .l()?;
        let path: String = env.get_string(&JString::from(directory))?.into();
        Ok(PathBuf::from(path))
    })
    .context("Не удалось открыть папку обновлений")
}
pub fn install_update(path: &Path) -> Result<bool> {
    let status = call(|env, obj| {
        let path = env.new_string(path.to_str().context("Некорректный путь к APK")?)?;
        Ok(env
            .call_method(
                obj,
                "installUpdate",
                "(Ljava/lang/String;)I",
                &[JValue::Object(&path)],
            )?
            .i()?)
    })
    .context("Не удалось запустить установщик Android")?;
    match status {
        1 => Ok(true),
        0 => Ok(false),
        -1 => bail!("APK повреждён или предназначен для другого приложения"),
        -2 => bail!("Подпись APK не совпадает с подписью установленного Huginn"),
        -3 => bail!("Установлена та же или более новая сборка Huginn"),
        _ => bail!("Не удалось открыть установщик или настройки Android"),
    }
}
pub fn notify_update(version: &str) -> Result<()> {
    let sent = call(|env, obj| {
        let version = env.new_string(version)?;
        Ok(env
            .call_method(
                obj,
                "notifyUpdate",
                "(Ljava/lang/String;)Z",
                &[JValue::Object(&version)],
            )?
            .z()?)
    })
    .context("Не удалось показать уведомление об обновлении")?;
    ensure!(sent, "Уведомления об обновлениях отключены");
    Ok(())
}
pub fn notify(from: &str, chat: &str, preview: &str) -> bool {
    application(|env, obj| {
        let from = env.new_string(from)?;
        let chat = env.new_string(chat)?;
        let preview = env.new_string(preview)?;
        Ok(env
            .call_method(
                obj,
                "newMessage",
                "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Z",
                &[
                    JValue::Object(&from),
                    JValue::Object(&chat),
                    JValue::Object(&preview),
                ],
            )?
            .z()?)
    })
    .unwrap_or(false)
}

#[no_mangle]
extern "system" fn Java_com_huginn_rustclient_HuginnActivity_scanned(
    mut env: JNIEnv,
    _: JClass,
    text: JString,
) {
    if !text.is_null() {
        let value = env.get_string(&text).map(String::from);
        if let Ok(value) = value {
            crate::scanned(value)
        }
    }
}
#[no_mangle]
extern "system" fn Java_com_huginn_rustclient_HuginnActivity_picked(
    mut env: JNIEnv,
    _: JClass,
    paths: JString,
    failed: i32,
) {
    match env
        .get_string(&paths)
        .ok()
        .map(String::from)
        .and_then(|json| serde_json::from_str(&json).ok())
    {
        Some(files) => crate::picked(files, failed as usize),
        None => crate::picked(vec![], 1),
    }
}
#[no_mangle]
extern "system" fn Java_com_huginn_rustclient_HuginnActivity_goBack(_: JNIEnv, _: JClass) {
    crate::dispatch(crate::App::back);
}
#[no_mangle]
extern "system" fn Java_com_huginn_rustclient_HuginnActivity_openUpdates(_: JNIEnv, _: JClass) {
    crate::open_updates();
}
static PENDING_CHAT: Mutex<Option<String>> = Mutex::new(None);
pub fn take_notification() -> Option<String> {
    PENDING_CHAT.lock().ok()?.take()
}
#[no_mangle]
extern "system" fn Java_com_huginn_rustclient_HuginnActivity_openChat(
    mut env: JNIEnv,
    _: JClass,
    chat: JString,
) {
    let chat = env.get_string(&chat).map(String::from);
    if let Ok(chat) = chat {
        if let Ok(mut pending) = PENDING_CHAT.lock() {
            *pending = Some(chat);
        }
        // The current view may predate a chat received while the UI was
        // suspended. Consume the route only after a fresh inbox snapshot.
        if let Some(tx) = CLIENT.get() {
            let _ = tx.send(Command::Refresh);
        }
    }
}
fn run(app: AndroidApp) -> Result<()> {
    let root = app
        .internal_data_path()
        .context("Missing app files directory")?;
    // Both JNI pointers are borrowed from the live NativeActivity. Keep our
    // own global reference for calls from the SQLite and networking worker.
    let vm = unsafe { JavaVM::from_raw(app.vm_as_ptr().cast())? };
    let obj = unsafe { JObject::from_raw(app.activity_as_ptr().cast()) };
    let activity = vm.attach_current_thread()?.new_global_ref(&obj)?;
    *ACTIVITY.lock().unwrap() = Some(Activity {
        thread: std::thread::current().id(),
        context: Arc::new((vm, activity)),
    });
    slint::android::init_with_event_listener(app, |event| {
        let active = match event {
            PollEvent::Main(MainEvent::Pause | MainEvent::Stop | MainEvent::Destroy) => false,
            PollEvent::Main(MainEvent::Resume { .. }) => true,
            _ => return,
        };
        RESUMED.store(active, Ordering::Release);
        crate::foreground(active);
    })?;
    // Slint installs its own Back callback during initialization. Register last
    // so Back reaches App::back even when no Slint item has keyboard focus.
    action("installBackHandler")?;
    crate::start(root)
}
#[no_mangle]
fn android_main(app: AndroidApp) {
    if let Err(e) = run(app) {
        eprintln!("Huginn: {e:#}");
    }
    RESUMED.store(false, Ordering::Release);
    ACTIVITY.lock().unwrap().take();
}
