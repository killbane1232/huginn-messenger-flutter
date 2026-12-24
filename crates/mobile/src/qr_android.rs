//! Decode only the tightly packed luminance plane of an in-memory preview.
//! The Java camera worker owns this thread, and its scratch space dies with it.
use std::cell::RefCell;

thread_local! {
    static DECODER: RefCell<quircs::Quirc> = RefCell::new(quircs::Quirc::default());
}

fn decode(luma: &[u8], width: usize, height: usize) -> Option<String> {
    if !(21..=1920).contains(&width)
        || !(21..=1920).contains(&height)
        || width * height != luma.len()
    {
        return None;
    }
    DECODER.with_borrow_mut(|decoder| {
        decoder
            .identify(width, height, luma)
            .flatten()
            .find_map(|code| {
                let text = String::from_utf8(code.decode().ok()?.payload).ok()?;
                (!text.is_empty() && !text.contains(char::is_control)).then_some(text)
            })
    })
}

#[cfg(target_os = "android")]
#[no_mangle]
extern "system" fn Java_com_huginn_rustclient_QrActivity_decode(
    env: jni::JNIEnv,
    _: jni::objects::JClass,
    plane: jni::objects::JByteArray,
    width: jni::sys::jint,
    height: jni::sys::jint,
) -> jni::sys::jstring {
    // No unwinding across JNI, including for a damaged or unreadable image.
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let luma = env.convert_byte_array(&plane).ok()?;
        let text = decode(&luma, width as usize, height as usize)?;
        Some(env.new_string(text).ok()?.into_raw())
    }))
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{engine::general_purpose::STANDARD, Engine};
    #[test]
    fn scan_contact_and_rotated_pairing_code() {
        let contact = crate::settings::peer_link(&format!("Маша:{}", STANDARD.encode([255; 32])));
        let pairing = format!(
            "{}:{}.{}",
            "0".repeat(32),
            STANDARD.encode([1; 32]),
            STANDARD.encode([2; 64])
        );
        for (text, rotate) in [(contact.as_str(), false), (pairing.as_str(), true)] {
            let code = qrcode::QrCode::new(text).unwrap();
            let (width, height) = (640, 480);
            let mut plane = vec![235; width * height];
            let side = code.width() * 6;
            for y in 0..side {
                for x in 0..side {
                    if code[(x / 6, y / 6)] == qrcode::Color::Dark {
                        let (col, row) = if rotate { (side - 1 - y, x) } else { (x, y) };
                        plane[(row + (height - side) / 2) * width + col + (width - side) / 2] = 16;
                    }
                }
            }
            assert_eq!(decode(&plane, width, height).as_deref(), Some(text));
        }
    }
    #[test]
    fn blank_and_incomplete_frames_are_ignored() {
        assert_eq!(decode(&[0; 320 * 240], 320, 240), None);
        assert_eq!(decode(&[0; 100], 640, 480), None);
        assert_eq!(decode(&[], usize::MAX, usize::MAX), None);
    }
}
