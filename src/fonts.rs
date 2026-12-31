//! The fonts for the scripts the main font (Assistant) doesn't have: Noto Sans for Cyrillic, and Noto Sans CJK for
//! Japanese, Korean and Chinese (all of them, for the language names in the language menu). They are subsets: the characters of
//! the translations and the common sets (JIS X 0208 level 1, KS X 1001 Hangul, GB 2312 level 1). Anything else, like a
//! rare character in a sound's name, falls back to the system's fonts. The files are scaled down (`unitsPerEm`) so that
//! their letters look as big as Assistant's.

use std::ffi::{c_char, c_ulong};
use std::sync::Mutex;

extern "C" {
    fn easyboard_add_font(data: *const u8, len: c_ulong);
    fn easyboard_set_script_fallback(script: *const c_char, families: *const c_char);
}

const NOTO_SANS: &[&[u8]] = &[
    include_bytes!("../assets/fonts/NotoSans-Light.ttf"),
    include_bytes!("../assets/fonts/NotoSans-Regular.ttf"),
    include_bytes!("../assets/fonts/NotoSans-SemiBold.ttf"),
    include_bytes!("../assets/fonts/NotoSans-Bold.ttf"),
];
const CJK_JP: &[&[u8]] = &[include_bytes!("../assets/fonts/NotoSansCJKJP-Regular.otf"), include_bytes!("../assets/fonts/NotoSansCJKJP-Bold.otf")];
const CJK_KR: &[&[u8]] = &[include_bytes!("../assets/fonts/NotoSansCJKKR-Regular.otf"), include_bytes!("../assets/fonts/NotoSansCJKKR-Bold.otf")];
const CJK_SC: &[&[u8]] = &[include_bytes!("../assets/fonts/NotoSansCJKSC-Regular.otf"), include_bytes!("../assets/fonts/NotoSansCJKSC-Bold.otf")];

/// Which font sets are loaded: Noto Sans, then JP, KR and SC.
static LOADED: Mutex<[bool; 4]> = Mutex::new([false; 4]);

fn load(slot: usize, files: &[&[u8]]) {
    let mut loaded = LOADED.lock().unwrap();
    if !std::mem::replace(&mut loaded[slot], true) {
        for f in files {
            unsafe { easyboard_add_font(f.as_ptr(), f.len() as c_ulong) };
        }
    }
}

fn fallback(script: &str, families: &str) {
    let (s, f) = (std::ffi::CString::new(script).unwrap(), std::ffi::CString::new(families).unwrap());
    unsafe { easyboard_set_script_fallback(s.as_ptr(), f.as_ptr()) };
}

/// Sets the fallback fonts for a language (a code from `i18n::LANGUAGES`).
pub fn apply(code: &str) {
    load(0, NOTO_SANS);
    load(1, CJK_JP);
    load(2, CJK_KR);
    load(3, CJK_SC);
    fallback("cyrillic", "EasyBoard Noto Sans");
    // the Han characters follow the language in use (Chinese for the others: the language menu needs them too)
    let han = match code.split('_').next().unwrap_or("") {
        "ja" => "EasyBoard Noto Sans CJK JP",
        "ko" => "EasyBoard Noto Sans CJK KR",
        _ => "EasyBoard Noto Sans CJK SC",
    };
    fallback("han", han);
    fallback("hiragana", "EasyBoard Noto Sans CJK JP");
    fallback("katakana", "EasyBoard Noto Sans CJK JP");
    fallback("hangul", "EasyBoard Noto Sans CJK KR");
}
