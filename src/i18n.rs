//! The program's languages: the compiled translations (translations/*.ts, see tools/update-translations.sh) are
//! built into the program, and one of them is installed as Qt's translator.

use std::ffi::{c_char, c_uchar};

include!(concat!(env!("OUT_DIR"), "/translations.rs"));

extern "C" {
    fn easyboard_set_translation(qm: *const c_uchar, len: usize);
    fn easyboard_system_locale(buf: *mut c_char, cap: i32) -> i32;
}

/// Every language the program can have, by code and its own name; English is the language of the source texts.
pub const LANGUAGES: &[(&str, &str)] = &[
    ("en", "English"),
    ("bg", "Български"),
    ("da", "Dansk"),
    ("de", "Deutsch"),
    ("es", "Español"),
    ("fr", "Français"),
    ("it", "Italiano"),
    ("ja", "日本語"),
    ("nl", "Nederlands"),
    ("pl", "Polski"),
    ("pt_BR", "Português (Brasil)"),
    ("ru", "Русский"),
    ("tr", "Türkçe"),
    ("uk", "Українська"),
    ("zh_CN", "简体中文"),
];

/// A translation with fewer bytes than this has no finished texts yet.
const EMPTY_QM: usize = 100;

fn catalog(code: &str) -> Option<&'static [u8]> {
    CATALOGS.iter().find(|(c, _)| *c == code).map(|(_, qm)| *qm).filter(|qm| qm.len() > EMPTY_QM)
}

/// The languages that can be chosen now: English and every one with finished texts, as (code, own name).
pub fn available() -> Vec<(&'static str, &'static str)> {
    LANGUAGES.iter().copied().filter(|(c, _)| *c == "en" || catalog(c).is_some()).collect()
}

fn system_locale() -> String {
    let mut buf = vec![0u8; 64];
    let n = unsafe { easyboard_system_locale(buf.as_mut_ptr().cast(), buf.len() as i32) };
    String::from_utf8_lossy(&buf[..n.max(0) as usize]).to_string()
}

/// The language to use for a setting: "" follows the system (the closest available one, else English).
pub fn resolve(setting: &str) -> &'static str {
    let setting = if setting.is_empty() { system_locale() } else { setting.to_string() };
    let setting = setting.split('.').next().unwrap_or("").replace('-', "_");
    let lang = setting.split('_').next().unwrap_or("");
    let ok = available();
    ok.iter()
        .find(|(c, _)| *c == setting)
        .or_else(|| ok.iter().find(|(c, _)| c.split('_').next() == Some(lang)))
        .map_or("en", |(c, _)| *c)
}

/// Makes the program speak the language of `setting` (see `resolve`) and has the open windows re-read their texts.
pub fn apply(setting: &str) {
    let code = resolve(setting);
    match catalog(code) {
        Some(qm) => unsafe { easyboard_set_translation(qm.as_ptr(), qm.len()) },
        None => unsafe { easyboard_set_translation(std::ptr::null(), 0) },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_codes_are_unique_and_english_comes_first() {
        assert_eq!(LANGUAGES[0].0, "en");
        let mut codes: Vec<_> = LANGUAGES.iter().map(|l| l.0).collect();
        codes.sort();
        codes.dedup();
        assert_eq!(codes.len(), LANGUAGES.len());
    }

    #[test]
    fn every_catalog_belongs_to_a_known_language() {
        for (code, _) in CATALOGS {
            assert!(LANGUAGES.iter().any(|(c, _)| c == code), "{code}");
        }
    }
}
