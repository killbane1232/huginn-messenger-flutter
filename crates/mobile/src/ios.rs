//! iOS document and sharing adapter. UIKit receives no Rust-owned pointers
//! beyond the duration of a call. The native picker delivers a local copy.
use anyhow::{ensure, Result};
use std::ffi::{c_char, c_int, CStr, CString, OsStr};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

extern "C" {
    fn huginn_ios_root() -> *mut c_char;
    fn huginn_ios_free_path(path: *mut c_char);
    fn huginn_ios_pick(multiple: c_int) -> c_int;
    fn huginn_ios_share(path: *const c_char) -> c_int;
    fn huginn_ios_observe();
    fn huginn_ios_request_notifications();
    fn huginn_ios_notify(from: *const c_char, chat: *const c_char, preview: *const c_char)
        -> c_int;
    fn huginn_ios_scan() -> c_int;
}

pub fn observe() {
    // SAFETY: installs app-lifetime listeners once, on UIKit's main queue.
    unsafe { huginn_ios_observe() };
}

pub fn request_notifications() {
    // SAFETY: requests system permission asynchronously, with no borrowed data.
    unsafe { huginn_ios_request_notifications() };
}

pub fn notify(from: &str, chat: &str, preview: &str) -> bool {
    let (Ok(from), Ok(chat), Ok(preview)) = (
        CString::new(from),
        CString::new(chat),
        CString::new(preview),
    ) else {
        return false;
    };
    // SAFETY: native strings are copied before creating a notification request.
    unsafe { huginn_ios_notify(from.as_ptr(), chat.as_ptr(), preview.as_ptr()) != 0 }
}

pub fn scan() -> Result<()> {
    // SAFETY: only schedules a camera view controller on the UIKit main queue.
    ensure!(
        unsafe { huginn_ios_scan() } != 0,
        "Не удалось открыть сканер QR-кодов"
    );
    Ok(())
}

#[no_mangle]
extern "C" fn huginn_ios_foreground(active: c_int) {
    let _ = std::panic::catch_unwind(|| crate::foreground(active != 0));
}

#[no_mangle]
unsafe extern "C" fn huginn_ios_scanned(text: *const c_char) {
    let _ = std::panic::catch_unwind(|| {
        if !text.is_null() {
            // SAFETY: NSString provides UTF-8 bytes for the duration of this call.
            if let Ok(value) = unsafe { CStr::from_ptr(text) }.to_str() {
                crate::scanned(value.to_owned());
            }
        }
    });
}

pub fn data_root() -> Result<PathBuf> {
    // SAFETY: the adapter returns a strdup-owned, NUL-terminated path or NULL.
    let raw = unsafe { huginn_ios_root() };
    ensure!(!raw.is_null(), "Не удалось создать каталог приложения");
    let path = unsafe {
        let path = PathBuf::from(OsStr::from_bytes(CStr::from_ptr(raw).to_bytes()));
        huginn_ios_free_path(raw);
        path
    };
    Ok(path)
}

pub fn pick(multiple: bool) -> Result<()> {
    // SAFETY: only schedules UIKit work. The delegate owns the request.
    ensure!(
        unsafe { huginn_ios_pick(multiple.into()) } != 0,
        "Не удалось открыть выбор файла"
    );
    Ok(())
}

pub fn share(path: &Path) -> Result<()> {
    ensure!(path.is_file(), "Файл недоступен");
    let path = CString::new(path.as_os_str().as_bytes())?;
    // SAFETY: the adapter copies the URL before returning to the caller.
    ensure!(
        unsafe { huginn_ios_share(path.as_ptr()) } != 0,
        "Не удалось открыть меню отправки"
    );
    Ok(())
}

// The delegate borrows the UTF-8 array only until return.
#[no_mangle]
unsafe extern "C" fn huginn_ios_picked(paths: *const c_char, failed: c_int) {
    let _ = std::panic::catch_unwind(|| {
        if paths.is_null() {
            crate::picked(vec![], 1);
            return;
        }
        // SAFETY: the NSString guarantees NUL-terminated UTF-8 for this call.
        let json = unsafe { CStr::from_ptr(paths) }.to_bytes();
        match serde_json::from_slice(json) {
            Ok(files) => crate::picked(files, failed as usize),
            Err(_) => crate::picked(vec![], 1),
        }
    });
}
