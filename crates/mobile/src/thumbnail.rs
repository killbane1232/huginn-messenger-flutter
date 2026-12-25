use crate::{
    client::{field, list},
    gallery,
};
use huginn_core::Core;
use huginn_wire::{compute_hash, CHUNK_SIZE};
use image::{metadata::Orientation, DynamicImage, ImageDecoder, ImageFormat, ImageReader, Limits};
use serde_json::Value;
use slint::{Image, Model, Rgba8Pixel, SharedPixelBuffer};
use std::io::Cursor;

const MAX_BYTES: usize = 16 * 1024 * 1024;
const MAX_CHUNKS: usize = MAX_BYTES / CHUNK_SIZE;
const PREVIEW_SIZE: (u32, u32) = (504, 560);
const VIEWER_SIZE: (u32, u32) = (2560, 2560);

pub fn eligible(file: &Value) -> bool {
    !field(file, "file_id").is_empty()
        && !field(file, "file_hash").is_empty()
        && file["total_chunks"]
            .as_u64()
            .is_some_and(|n| (1..=MAX_CHUNKS as u64).contains(&n))
        && is_image(field(file, "filename"))
}

// Outgoing files may have no transfer record. The decoder still checks
// the local chunk count and verifies the contents before displaying them.
pub fn available(message: &Value, file: &Value, download: Option<&Value>) -> bool {
    eligible(file)
        && download.is_none_or(|d| {
            matches!(field(d, "status"), "ready" | "completed")
                && d["author_key"] == message["author_key"]
                && d["total_chunks"] == file["total_chunks"]
        })
}

#[derive(Debug)]
pub struct Request {
    ticket: String,
    message: String,
    file: String,
    hash: String,
    chunks: usize,
    fullscreen: bool,
}

#[derive(Debug)]
pub enum Job {
    Image(Request),
    Slide(Box<gallery::Step>),
}

impl Job {
    pub fn render(&mut self, core: &Core) -> Option<SharedPixelBuffer<Rgba8Pixel>> {
        match self {
            Self::Image(request) => request.load(core),
            Self::Slide(step) => step.load(core),
        }
    }
}

pub struct Response {
    pub request: Job,
    pub pixels: Option<SharedPixelBuffer<Rgba8Pixel>>,
}

impl Request {
    pub fn new(ticket: String, message: String, meta: &Value) -> Self {
        Self {
            ticket,
            message,
            file: field(meta, "file_id").into(),
            hash: field(meta, "file_hash").into(),
            chunks: meta["total_chunks"].as_u64().unwrap_or_default() as usize,
            fullscreen: false,
        }
    }

    pub fn fullscreen(mut self) -> Self {
        self.fullscreen = true;
        self
    }

    pub fn load(&self, core: &Core) -> Option<SharedPixelBuffer<Rgba8Pixel>> {
        // Only use authenticated local chunks. Never open a path from a message
        // or export the decrypted original just to render a preview.
        if !(1..=MAX_CHUNKS).contains(&self.chunks)
            || core.stored_chunk_count(&self.file).ok()? != self.chunks
        {
            return None;
        }
        let bytes = core.file_content(&self.file).ok()?;
        // The core looks up an attachment by ID. Also bind these bytes to the
        // exact file metadata from the displayed message.
        if compute_hash(&bytes) != self.hash {
            return None;
        }
        decode(
            &bytes,
            if self.fullscreen {
                VIEWER_SIZE
            } else {
                PREVIEW_SIZE
            },
        )
    }
}

impl crate::App {
    fn photo_attachment(&self, message: &str, file: &str) -> Option<(crate::Attachment, &Value)> {
        let (row, item) = self
            .timeline
            .iter()
            .zip(&self.view.items)
            .find(|(row, _)| row.key == message)?;
        let (i, attachment) = row
            .files
            .iter()
            .enumerate()
            .find(|(_, f)| f.key == file && f.can_preview)?;
        Some((attachment, &item["files"][i]))
    }

    pub(super) fn photo_available(&self, previous: &crate::Snapshot) -> bool {
        let photo = self.ui.get_photo();
        if self
            .view
            .items
            .iter()
            .any(|m| m["msg_id"] == photo.message.as_str())
        {
            return self.photo_attachment(&photo.message, &photo.file).is_some();
        }
        // A slide can go further back than the chat's current history window.
        self.view.more
            && !previous
                .items
                .iter()
                .any(|m| m["msg_id"] == photo.message.as_str())
            && list(&self.view.downloads)
                .iter()
                .find(|f| f["file_id"] == photo.file.as_str())
                .is_none_or(|d| matches!(field(d, "status"), "ready" | "completed"))
    }

    pub(super) fn open_photo(&mut self, message: &str, file: &str) {
        if self.ui.get_page() != "chat" || self.ui.get_update_open() || self.ui.get_update_prompt()
        {
            return;
        }
        let Some((attachment, _)) = self.photo_attachment(message, file) else {
            return;
        };
        let size = attachment.preview.size();
        if size.width == 0 {
            return;
        }
        // Show the existing frame immediately. Only re-read the original if
        // the inline thumbnail could have been scaled down.
        let ticket = if size.width >= PREVIEW_SIZE.0 || size.height >= PREVIEW_SIZE.1 {
            uuid::Uuid::new_v4().to_string()
        } else {
            String::new()
        };
        self.ui.set_photo(crate::Photo {
            message: message.into(),
            file: file.into(),
            title: attachment.title,
            source: attachment.preview,
            ticket: ticket.into(),
            ..Default::default()
        });
        self.page("photo");
        self.focus();
        self.load_next_preview();
    }

    pub(super) fn preview(&mut self, message: &str, file: &str, show: bool) {
        let Some(row) = self.timeline.iter().find(|m| m.key == message) else {
            return;
        };
        let Some((i, mut attachment)) = row.files.iter().enumerate().find(|(_, f)| f.key == file)
        else {
            return;
        };
        if !show {
            attachment.pending = Default::default();
            attachment.preview = Image::default();
        } else {
            if !attachment.can_preview
                || !attachment.pending.is_empty()
                || attachment.preview.size().width > 0
            {
                return;
            }
            attachment.pending = uuid::Uuid::new_v4().to_string().into();
        }
        row.files.set_row_data(i, attachment);
        self.load_next_preview();
    }

    // Keep the queue in the visible rows themselves. Scrolling past an image
    // or leaving a chat cancels its pending work before any decryption.
    pub(super) fn load_next_preview(&mut self) {
        if self.preview_busy {
            return;
        }
        if let Some(request) = self.next_preview() {
            self.preview_busy = self
                .tx
                .send(crate::client::Command::Preview(request))
                .is_ok();
        }
    }

    fn next_preview(&self) -> Option<Job> {
        // Prioritize an open photo over thumbnails behind the viewer.
        let photo = self.ui.get_photo();
        if photo.step != 0 {
            return Some(Job::Slide(Box::new(gallery::Step::new(
                &photo,
                self.view.active.clone(),
                self.gallery.take(),
            ))));
        }
        if !photo.ticket.is_empty() {
            if let Some((_, meta)) = self.photo_attachment(&photo.message, &photo.file) {
                let request = Request::new(photo.ticket.into(), photo.message.into(), meta);
                return Some(Job::Image(request.fullscreen()));
            }
        }
        for (row, message) in self.timeline.iter().zip(&self.view.items) {
            if let Some((i, file)) = row
                .files
                .iter()
                .enumerate()
                .find(|(_, f)| !f.pending.is_empty())
            {
                let meta = &message["files"][i];
                return Some(Job::Image(Request::new(
                    file.pending.into(),
                    row.key.into(),
                    meta,
                )));
            }
        }
        None
    }

    pub(super) fn apply_preview(&mut self, response: Response) {
        self.finish_preview(response);
        self.preview_busy = false;
        self.load_next_preview();
    }

    fn finish_preview(&self, response: Response) {
        let request = match response.request {
            Job::Image(request) => request,
            Job::Slide(step) => {
                self.finish_slide(*step, response.pixels);
                return;
            }
        };
        if request.fullscreen {
            let mut photo = self.ui.get_photo();
            if photo.ticket == request.ticket {
                photo.ticket = Default::default();
                if let Some(pixels) = response.pixels {
                    photo.source = Image::from_rgba8(pixels);
                }
                self.ui.set_photo(photo);
            }
            return;
        }
        let Some(row) = self.timeline.iter().find(|m| m.key == request.message) else {
            return;
        };
        // Releasing the bitmap, changing profile/chat or rebuilding this row
        // invalidates its ticket. A late result must never repopulate it.
        let Some((i, mut attachment)) = row
            .files
            .iter()
            .enumerate()
            .find(|(_, f)| f.pending == request.ticket && f.key == request.file)
        else {
            return;
        };
        attachment.pending = Default::default();
        if let Some(pixels) = response.pixels {
            attachment.aspect = pixels.height() as f32 / pixels.width() as f32;
            attachment.preview = Image::from_rgba8(pixels);
        } else {
            attachment.can_preview = false;
            attachment.aspect = 0.;
        }
        row.files.set_row_data(i, attachment);
    }
}

fn is_image(filename: &str) -> bool {
    use ImageFormat::{Bmp, Gif, Jpeg, Png, WebP};
    matches!(
        ImageFormat::from_path(filename),
        Ok(Jpeg | Png | Gif | Bmp | WebP)
    )
}

fn decode(bytes: &[u8], bounds: (u32, u32)) -> Option<SharedPixelBuffer<Rgba8Pixel>> {
    if bytes.len() > MAX_BYTES {
        return None;
    }
    let mut limits = Limits::default();
    limits.max_image_width = Some(8192);
    limits.max_image_height = Some(8192);
    limits.max_alloc = Some(64 * 1024 * 1024);
    let mut reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .ok()?;
    reader.limits(limits.clone());
    let mut decoder = reader.into_decoder().ok()?;
    let (width, height) = decoder.dimensions();
    if width == 0 || height == 0 || width.saturating_mul(height) > 4096 * 4096 {
        return None;
    }
    // Account for the output buffer even when the codec ignores allocation limits.
    limits.reserve(decoder.total_bytes()).ok()?;
    decoder.set_limits(limits).ok()?;
    let orientation = decoder.orientation().ok()?;
    let mut image = DynamicImage::from_decoder(decoder).ok()?;

    // Rotate only the thumbnail to avoid a second full-size photo in memory.
    let (max_width, max_height) = match orientation {
        Orientation::Rotate90
        | Orientation::Rotate270
        | Orientation::Rotate90FlipH
        | Orientation::Rotate270FlipH => (bounds.1, bounds.0),
        _ => bounds,
    };
    if width > max_width || height > max_height {
        image = image.thumbnail(max_width, max_height);
    }
    image.apply_orientation(orientation);
    let rgba = image.into_rgba8();
    Some(SharedPixelBuffer::clone_from_slice(
        rgba.as_raw(),
        rgba.width(),
        rgba.height(),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{codecs::jpeg::JpegEncoder, ImageEncoder};

    #[test]
    fn supported_formats_keep_small_images_at_original_size() {
        for name in ["фото.JPG", "a.jpeg", "a.png", "a.GIF", "a.bmp", "a.webp"] {
            assert!(is_image(name));
            let mut data = Cursor::new(Vec::new());
            DynamicImage::new_rgba8(8, 3)
                .write_to(&mut data, ImageFormat::from_path(name).unwrap())
                .unwrap();
            let pixels = decode(data.get_ref(), PREVIEW_SIZE).unwrap();
            assert_eq!((pixels.width(), pixels.height()), (8, 3));
            if name == "a.png" {
                assert_eq!(pixels.as_bytes()[3], 0);
            }
        }
        assert!(!is_image("photo.png.zip"));
        assert!(!is_image("document"));
    }

    #[test]
    fn exif_rotation_uses_portrait_bounds() {
        let mut data = Vec::new();
        let mut encoder = JpegEncoder::new(&mut data);
        // Little-endian TIFF with a single Orientation tag, 6 = 90° clockwise.
        encoder
            .set_exif_metadata(vec![
                73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0,
            ])
            .unwrap();
        DynamicImage::new_rgb8(840, 60)
            .write_with_encoder(encoder)
            .unwrap();
        let pixels = decode(&data, PREVIEW_SIZE).unwrap();
        assert_eq!((pixels.width(), pixels.height()), (40, 560));
    }

    #[test]
    fn malformed_or_oversized_images_fall_back_to_file_rows() {
        assert!(decode(b"GIF89a", PREVIEW_SIZE).is_none());
        let mut data = Cursor::new(Vec::new());
        DynamicImage::new_rgb8(8193, 1)
            .write_to(&mut data, ImageFormat::Png)
            .unwrap();
        assert!(decode(data.get_ref(), PREVIEW_SIZE).is_none());
    }
}
