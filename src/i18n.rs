//! The program's languages: the compiled translations (translations/*.ts, see tools/update-translations.sh) are
//! built into the program, and one of them is installed as Qt's translator.

use std::ffi::{c_char, c_uchar};

include!(concat!(env!("OUT_DIR"), "/translations.rs"));

extern "C" {
    fn easyboard_set_translation(qm: *const c_uchar, len: usize);
    fn easyboard_system_locale(buf: *mut c_char, cap: i32) -> i32;
    fn easyboard_translate(source: *const c_char, buf: *mut c_char, cap: i32) -> i32;
}

/// A text the program shows from the Rust side, in the language in use: `tr!("Could not save: %1", error)`. The
/// source text is English; `%1`, `%2`... are filled in from the arguments. The texts are collected for translation
/// by tools/update-translations.sh (so each one has to be a plain string literal).
#[macro_export]
macro_rules! tr {
    ($text:literal $(, $arg:expr)* $(,)?) => {
        $crate::i18n::translate($text, &[$(&$arg as &dyn ::std::fmt::Display),*])
    };
}

pub fn translate(source: &str, args: &[&dyn std::fmt::Display]) -> String {
    let mut text = match std::ffi::CString::new(source) {
        Ok(c) => {
            let mut buf = vec![0u8; source.len() * 6 + 256];
            let n = unsafe { easyboard_translate(c.as_ptr(), buf.as_mut_ptr().cast(), buf.len() as i32) };
            String::from_utf8_lossy(&buf[..n.max(0) as usize]).into_owned()
        }
        Err(_) => source.to_string(),
    };
    if !args.is_empty() {
        let mut out = String::with_capacity(text.len() + 32);
        let mut rest = text.as_str();
        while let Some(i) = rest.find('%') {
            out.push_str(&rest[..i]);
            let digit = rest[i + 1..].chars().next().and_then(|c| c.to_digit(10)).filter(|d| *d >= 1);
            match digit.and_then(|d| args.get(d as usize - 1)) {
                Some(a) => {
                    out.push_str(&a.to_string());
                    rest = &rest[i + 2..];
                }
                None => {
                    out.push('%');
                    rest = &rest[i + 1..];
                }
            }
        }
        out.push_str(rest);
        text = out;
    }
    text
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
    ("ko", "한국어"),
    ("nl", "Nederlands"),
    ("pl", "Polski"),
    ("pt_BR", "Português (Brasil)"),
    ("ru", "Русский"),
    ("sv", "Svenska"),
    ("tr", "Türkçe"),
    ("uk", "Українська"),
    ("zh_CN", "简体中文"),
];

static CURRENT: std::sync::Mutex<&'static str> = std::sync::Mutex::new("en");

/// The code of the language in use (what `resolve` picked last time `apply` ran).
pub fn current() -> &'static str {
    *CURRENT.lock().unwrap()
}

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
    *CURRENT.lock().unwrap() = code;
    crate::fonts::apply(code);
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

    #[test]
    fn every_rust_text_is_in_the_translation_template() {
        let template = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/translations/rust_texts.cpp")).unwrap();
        let mut stack = vec![std::path::PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/src"))];
        while let Some(dir) = stack.pop() {
            for entry in std::fs::read_dir(dir).unwrap().flatten() {
                let path = entry.path();
                if path.is_dir() {
                    stack.push(path);
                } else if path.extension().is_some_and(|e| e == "rs") {
                    let code = std::fs::read_to_string(&path).unwrap();
                    for (at, _) in code.match_indices(concat!("tr", "!(")) {
                        if code[..at].ends_with(|c: char| c.is_alphanumeric() || c == '_') {
                            continue;
                        }
                        if code[..at].rsplit('\n').next().is_some_and(|l| l.trim_start().starts_with("//")) {
                            continue;
                        }
                        let part = code[at + 4..].trim_start();
                        if let Some(rest) = part.strip_prefix('"') {
                            let mut end = 0;
                            while rest.as_bytes()[end] != b'"' {
                                end += if rest.as_bytes()[end] == b'\\' { 2 } else { 1 };
                            }
                            let text = &rest[..end];
                            let line = format!("QT_TRANSLATE_NOOP(\"Rust\", \"{text}\")");
                            assert!(template.contains(&line), "run tools/update-translations.sh: {text}");
                        }
                    }
                }
            }
        }
    }
}
