//! Pictures for the sound editor that come from a web link or a file Qt can't show: fetched or
//! converted in the background; the UI polls `image_fetch_state()` like a download.

use parking_lot::Mutex;
use serde_json::json;
use std::io::Read;

/// (state "" | "loading" | "done" | "error", local path, error message)
static IMAGE_FETCH: Mutex<(String, String, String)> = Mutex::new((String::new(), String::new(), String::new()));
/// Counts picture requests, so a slow earlier one never overwrites the answer to a newer one.
static IMAGE_SEQ: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

fn image_request() -> u64 {
    let seq = IMAGE_SEQ.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1;
    *IMAGE_FETCH.lock() = ("loading".into(), String::new(), String::new());
    seq
}

fn image_answer(seq: u64, result: Result<String, String>) {
    let mut g = IMAGE_FETCH.lock();
    if IMAGE_SEQ.load(std::sync::atomic::Ordering::SeqCst) != seq {
        return;
    }
    *g = match result {
        Ok(p) => ("done".into(), p, String::new()),
        Err(e) => ("error".into(), String::new(), e),
    };
}

/// A picture chosen or dropped from disk: used as it is when Qt can show it, otherwise converted
/// (in the background) to a PNG copy. The answer comes through `image_fetch_state` like a download.
pub fn prepare_image(path: &str) {
    let seq = image_request();
    let path = std::path::PathBuf::from(path);
    if crate::pictures::readable(&path) {
        image_answer(seq, Ok(path.to_string_lossy().to_string()));
        return;
    }
    std::thread::spawn(move || {
        let r = crate::pictures::displayable(&path).map(|p| p.to_string_lossy().to_string());
        image_answer(seq, r);
    });
}

/// File extension for picture data, judged by its first bytes ("" = not a picture we know).
fn sniff_image(head: &[u8]) -> &'static str {
    if head.starts_with(&[0x89, b'P', b'N', b'G']) {
        "png"
    } else if head.starts_with(&[0xFF, 0xD8, 0xFF]) {
        "jpg"
    } else if head.starts_with(b"GIF8") {
        "gif"
    } else if head.starts_with(b"BM") {
        "bmp"
    } else if head.len() >= 12 && &head[0..4] == b"RIFF" && &head[8..12] == b"WEBP" {
        "webp"
    } else if head.len() >= 12 && &head[4..8] == b"ftyp" {
        // ISO media pictures: AVIF and HEIC/HEIF (judged by the brands listed in the header)
        let size = (u32::from_be_bytes([head[0], head[1], head[2], head[3]]) as usize).clamp(12, head.len());
        let brands: Vec<&[u8]> = std::iter::once(&head[8..12]).chain(head[16.min(size)..size].as_chunks::<4>().0.iter().map(|c| &c[..])).collect();
        if brands.iter().any(|b| *b == b"avif" || *b == b"avis") {
            "avif"
        } else if brands.iter().any(|b| matches!(*b, b"heic" | b"heix" | b"heim" | b"heis" | b"hevc" | b"hevx" | b"mif1" | b"msf1")) {
            "heic"
        } else {
            ""
        }
    } else {
        let t = String::from_utf8_lossy(head);
        let t = t.trim_start();
        if t.starts_with("<svg") || (t.starts_with("<?xml") && t.contains("<svg")) { "svg" } else { "" }
    }
}

/// Downloads the picture behind `url` into a scratch folder in the background; the key editor
/// then uses it like a chosen file (it is copied into the images folder when the sound is saved).
pub fn fetch_image(url: &str) {
    let url = url.trim().to_string();
    let seq = image_request();
    std::thread::spawn(move || {
        let result = (|| -> Result<String, String> {
            if !(url.starts_with("http://") || url.starts_with("https://")) {
                return Err(tr!("That is not a web link."));
            }
            use std::hash::{Hash, Hasher};
            let mut h = std::collections::hash_map::DefaultHasher::new();
            url.hash(&mut h);
            let dir = crate::config::scratch_dir().join("dropped");
            let tmp = dir.join(format!("{:016x}.download", h.finish()));
            crate::library::fetch_to(&url, &tmp, None)?;
            let mut head = [0u8; 512];
            let n = std::fs::File::open(&tmp).and_then(|mut f| f.read(&mut head)).unwrap_or(0);
            let ext = sniff_image(&head[..n]);
            if ext.is_empty() {
                let _ = std::fs::remove_file(&tmp);
                return Err(tr!("That link is not a picture."));
            }
            let dest = tmp.with_extension(ext);
            std::fs::rename(&tmp, &dest).map_err(|e| tr!("Could not save the picture: %1", e))?;
            let shown = crate::pictures::displayable(&dest)?;
            Ok(shown.to_string_lossy().to_string())
        })();
        image_answer(seq, result);
    });
}

pub fn image_fetch_state() -> String {
    let g = IMAGE_FETCH.lock();
    json!({ "state": g.0, "path": g.1, "error": g.2 }).to_string()
}
