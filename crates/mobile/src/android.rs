//! NativeActivity lifecycle and the small subset of services requiring a Java context.
use android_activity::{AndroidApp, MainEvent, PollEvent};
use anyhow::{Context, Result};
use jni::objects::{GlobalRef, JClass, JObject, JString, JValue};
use jni::{JNIEnv, JavaVM};
use std::path::Path;
use std::sync::Mutex;

static ACTIVITY: Mutex<Option<(JavaVM, GlobalRef)>> = Mutex::new(None);

fn call<T>(f: impl FnOnce(&mut JNIEnv, &JObject) -> Result<T>) -> Result<T> {
    let guard = ACTIVITY.lock().unwrap();
    let (vm, activity) = guard.as_ref().context("Activity unavailable")?;
    let mut env = vm.attach_current_thread()?;
    let res = env.with_local_frame(12, |env| f(env, activity.as_obj()));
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
    let _ = call(|env, obj| {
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
pub fn notify(from: &str, chat: &str, preview: &str) -> bool {
    call(|env, obj| {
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
        crate::dispatch(|app| app.open_notification());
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
    *ACTIVITY.lock().unwrap() = Some((vm, activity));
    slint::android::init_with_event_listener(app, |event| {
        let active = match event {
            PollEvent::Main(MainEvent::Pause) => false,
            PollEvent::Main(MainEvent::Resume { .. }) => true,
            _ => return,
        };
        crate::on_ui(|app| {
            app.foreground = active;
            app.focus();
            Ok(())
        });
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
    network(false, false);
    ACTIVITY.lock().unwrap().take();
}
