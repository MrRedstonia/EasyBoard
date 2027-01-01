//! The program's languages: lang/<locale>.json ("id": "text", see lang/en_US.json for the ids) is built into the program
//! and installed as Qt's translator, and a file of the same name in the user's lang folder goes over it.

use std::collections::BTreeMap;
use std::ffi::c_char;

include!(concat!(env!("OUT_DIR"), "/translations.rs"));

extern "C" {
    fn easyboard_set_translation(builtin_json: *const c_char, user_json: *const c_char);
    fn easyboard_system_locale(buf: *mut c_char, cap: i32) -> i32;
    fn easyboard_translate(source: *const c_char, buf: *mut c_char, cap: i32) -> i32;
}

/// A text the program shows from the Rust side, in the language in use: `tr!(text, arguments)`. The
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
    ("en_US", "English (US)"),
    ("en_GB", "English (UK)"),
    ("bg_BG", "Български"),
    ("da_DK", "Dansk"),
    ("de_DE", "Deutsch"),
    ("es_ES", "Español"),
    ("fr_FR", "Français"),
    ("it_IT", "Italiano"),
    ("ja_JP", "日本語"),
    ("ko_KR", "한국어"),
    ("nl_NL", "Nederlands"),
    ("pl_PL", "Polski"),
    ("pt_BR", "Português (Brasil)"),
    ("ru_RU", "Русский"),
    ("sv_SE", "Svenska"),
    ("tr_TR", "Türkçe"),
    ("uk_UA", "Українська"),
    ("zh_CN", "简体中文"),
];

static CURRENT: std::sync::Mutex<&'static str> = std::sync::Mutex::new("en_US");

/// The code of the language in use (what `resolve` picked last time `apply` ran).
pub fn current() -> &'static str {
    *CURRENT.lock().unwrap()
}

/// A text of the program by id ("colors.red" -> "Red"): lang/en_US.json. The ids are what the language files use, so
/// they stay the same when a text is reworded.
fn ids() -> &'static BTreeMap<String, String> {
    static IDS: std::sync::OnceLock<BTreeMap<String, String>> = std::sync::OnceLock::new();
    IDS.get_or_init(|| serde_json::from_str(include_str!("../lang/en_US.json")).unwrap_or_default())
}

/// A language with fewer texts than this has no finished translation yet.
const MIN_TEXTS: usize = 10;

fn catalog(code: &str) -> Option<&'static str> {
    CATALOGS.iter().find(|(c, _)| *c == code).map(|(_, json)| *json).filter(|json| json.matches("\": \"").count() >= MIN_TEXTS)
}

/// The languages that can be chosen now: English, every one with finished texts, and the ones people added to the
/// languages folder, as (code, own name).
pub fn available() -> Vec<(&'static str, &'static str)> {
    LANGUAGES.iter().copied().filter(|(c, _)| *c == "en_US" || catalog(c).is_some()).chain(custom_languages()).collect()
}

/// The language files in `dir` that are not built-in ones, as (code, name), by name. The code is the file's name; the
/// name is its `"_name"` line (else the code). A file that cannot be read, or has an odd name, is not a language.
fn scan_custom(dir: &std::path::Path) -> Vec<(String, String)> {
    let mut found = Vec::new();
    for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = entry.path();
        let Some(code) = path.file_stem().and_then(|s| s.to_str()).filter(|_| path.extension().is_some_and(|e| e == "json")) else { continue };
        if code.is_empty() || !code.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') || LANGUAGES.iter().any(|(c, _)| *c == code) {
            continue;
        }
        let Some(file) = std::fs::read_to_string(&path).ok().and_then(|t| serde_json::from_str::<serde_json::Map<String, serde_json::Value>>(&t).ok()) else { continue };
        let name = file.get("_name").and_then(|n| n.as_str()).map(str::trim).filter(|n| !n.is_empty()).unwrap_or(code);
        found.push((code.to_string(), name.to_string()));
    }
    found.sort_by_cached_key(|(c, n)| (n.to_lowercase(), c.clone()));
    found
}

/// `scan_custom` of the languages folder, with texts that live as long as the program (there are few of them).
fn custom_languages() -> Vec<(&'static str, &'static str)> {
    static KEPT: std::sync::Mutex<Vec<(&'static str, &'static str)>> = std::sync::Mutex::new(Vec::new());
    let mut kept = KEPT.lock().unwrap();
    scan_custom(&lang_dir())
        .into_iter()
        .map(|(code, name)| match kept.iter().find(|(c, n)| *c == code && *n == name) {
            Some(k) => *k,
            None => {
                let k: (&'static str, &'static str) = (Box::leak(code.into_boxed_str()), Box::leak(name.into_boxed_str()));
                kept.push(k);
                k
            }
        })
        .collect()
}

/// Every language of the menu: the built-in ones, then the ones people added.
pub fn all() -> Vec<(&'static str, &'static str)> {
    LANGUAGES.iter().copied().chain(custom_languages()).collect()
}

/// The built-in texts a language starts from: its own, else those of the built-in language with the same start
/// ("de_AT" starts from "de_DE": a file for it only needs the words that differ).
fn base_catalog(code: &str) -> Option<&'static str> {
    let lang = code.split('_').next().unwrap_or("");
    catalog(code).or_else(|| LANGUAGES.iter().find(|(c, _)| c.split('_').next() == Some(lang)).and_then(|(c, _)| catalog(c)))
}

fn system_locale() -> String {
    let mut buf = vec![0u8; 64];
    let n = unsafe { easyboard_system_locale(buf.as_mut_ptr().cast(), buf.len() as i32) };
    String::from_utf8_lossy(&buf[..n.max(0) as usize]).to_string()
}

/// The language to use for a setting: "" follows the system (the closest available one, else English). A short code
/// ("de") finds the language with that start ("de_DE").
pub fn resolve(setting: &str) -> &'static str {
    let setting = if setting.is_empty() { system_locale() } else { setting.to_string() };
    let setting = setting.split('.').next().unwrap_or("").replace('-', "_");
    let lang = setting.split('_').next().unwrap_or("");
    let ok = available();
    ok.iter()
        .find(|(c, _)| *c == setting)
        .or_else(|| ok.iter().find(|(c, _)| c.split('_').next() == Some(lang)))
        .map_or("en_US", |(c, _)| *c)
}

/// A saved language setting as the menu knows it: "" (system) stays, a short code ("de") becomes its locale ("de_DE").
pub fn canonical(setting: &str) -> String {
    if setting.is_empty() {
        return String::new();
    }
    let all = all();
    all.iter().map(|(c, _)| *c).find(|c| *c == setting).or_else(|| all.iter().map(|(c, _)| *c).find(|c| c.split('_').next() == Some(setting))).unwrap_or(setting).to_string()
}

/// Makes the program speak the language of `setting` (see `resolve`) and has the open windows re-read their texts.
pub fn apply(setting: &str) {
    let code = resolve(setting);
    *CURRENT.lock().unwrap() = code;
    crate::fonts::apply(code);
    static SYNCED: std::sync::Once = std::sync::Once::new();
    SYNCED.call_once(|| sync_folder(&lang_dir(), env!("CARGO_PKG_VERSION")));
    // the built-in texts, and the user's own (lang/<code>.json in the data folder) over them
    let builtin = base_catalog(code).and_then(|j| by_source(j, code, false));
    let user = std::fs::read_to_string(lang_dir().join(format!("{code}.json"))).ok().and_then(|j| by_source(&j, code, true));
    let c = |j: Option<String>| j.and_then(|j| std::ffi::CString::new(j).ok());
    let (builtin, user) = (c(builtin), c(user));
    let ptr = |c: &Option<std::ffi::CString>| c.as_ref().map_or(std::ptr::null(), |c| c.as_ptr());
    unsafe { easyboard_set_translation(ptr(&builtin), ptr(&user)) };
}

/// The folder where people put their own translation files.
pub fn lang_dir() -> std::path::PathBuf {
    crate::config::data_dir().join("lang")
}

/// A picture people put in the `flags` folder for a language, named like its file in `lang` (`de_DE.svg`, `pirate.png`; `auto` is
/// the globe): it replaces the built-in flag, and gives a language of their own one.
pub fn flag_file(dir: &std::path::Path, code: &str) -> Option<std::path::PathBuf> {
    if code.is_empty() || !code.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') {
        return None;
    }
    ["svg", "png", "jpg", "jpeg"].iter().map(|ext| dir.join(format!("{code}.{ext}"))).find(|p| p.is_file())
}

pub fn flags_dir() -> std::path::PathBuf {
    crate::config::data_dir().join("flags")
}

/// A language file ({"id": "text"}) as {"English text": "text"}, which is what the translator looks up (None: nothing
/// usable in it). A text that is the English one is left out; `user` files get a note about what is wrong with them.
fn by_source(json: &str, code: &str, user: bool) -> Option<String> {
    let file: serde_json::Map<String, serde_json::Value> = match serde_json::from_str(json) {
        Ok(f) => f,
        Err(e) => {
            if user {
                eprintln!("EasyBoard: cannot read lang/{code}.json: {e}");
            }
            return None;
        }
    };
    let mut out = serde_json::Map::new();
    for (id, text) in file {
        match (ids().get(&id), text.as_str()) {
            (Some(source), Some(t)) if !t.is_empty() && t != source => {
                out.insert(source.clone(), text);
            }
            (None, _) if user && !id.starts_with('_') => eprintln!("EasyBoard: lang/{code}.json: unknown id {id}"),
            _ => {}
        }
    }
    (!out.is_empty()).then(|| serde_json::Value::Object(out).to_string())
}

/// Puts the built-in languages into the languages folder: a file that is missing is written from the copy built into
/// the program. A file that is there is the user's, and stays as it is, with two exceptions:
/// * the lines it does not have yet (texts new in this version) are added at the bottom;
/// * the first time a new `version` starts, a file whose texts differ from the built-in ones (changes of the user's,
///   or texts reworded in the update) is copied to `backup/<the version that wrote it>/` and replaced by the new built-in file.
///
/// A file that cannot be read is left alone (its texts come from the built-in copy anyway).
fn sync_folder(dir: &std::path::Path, version: &str) {
    if std::fs::create_dir_all(dir).is_err() {
        return;
    }
    let marker = dir.join(".version");
    let before = std::fs::read_to_string(&marker).ok().map(|v| v.trim().to_string());
    let updated = before.as_deref() != Some(version);
    for (code, json) in CATALOGS {
        let file = dir.join(format!("{code}.json"));
        let Ok(current) = std::fs::read_to_string(&file) else {
            if !file.exists() {
                let _ = std::fs::write(file, json);
            }
            continue;
        };
        let (Ok(mine), Ok(built_in)) = (serde_json::from_str::<BTreeMap<String, String>>(&current), serde_json::from_str::<BTreeMap<String, String>>(json)) else { continue };
        if updated && mine.iter().any(|(id, text)| built_in.get(id).is_some_and(|b| b != text)) {
            // (folders of versions before this one was kept are called "older")
            let backup = dir.join("backup").join(before.as_deref().filter(|v| !v.is_empty()).unwrap_or("older"));
            let saved = std::fs::create_dir_all(&backup).is_ok() && (backup.join(format!("{code}.json")).exists() || std::fs::write(backup.join(format!("{code}.json")), &current).is_ok());
            if saved {
                let _ = std::fs::write(file, json);
            }
            continue;
        }
        let missing: Vec<_> = built_in.iter().filter(|(id, _)| !mine.contains_key(*id)).collect();
        let Some(end) = current.rfind('}').filter(|_| !missing.is_empty()) else { continue };
        let (body, tail) = current.split_at(end);
        let mut out = body.trim_end().to_string();
        for (i, (id, text)) in missing.iter().enumerate() {
            let comma = if i > 0 || !out.ends_with('{') { "," } else { "" };
            out.push_str(&format!("{comma}\n  {}: {}", serde_json::Value::from(id.as_str()), serde_json::Value::from(text.as_str())));
        }
        out.push('\n');
        out.push_str(tail);
        let _ = std::fs::write(file, out);
    }
    if updated {
        let _ = std::fs::write(marker, version);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_flag_is_found_by_the_name_of_the_language_file() {
        let d = std::env::temp_dir().join(format!("easyboard-flags-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        for f in ["pirate.png", "de_DE.svg", "de_DE.png", "notes.txt", "x.svg"] {
            std::fs::write(d.join(f), "x").unwrap();
        }
        assert_eq!(flag_file(&d, "pirate"), Some(d.join("pirate.png")));
        assert_eq!(flag_file(&d, "de_DE"), Some(d.join("de_DE.svg")), "svg before png");
        assert_eq!(flag_file(&d, "notes"), None);
        assert_eq!(flag_file(&d, "fr_FR"), None);
        assert_eq!(flag_file(&d, "../x"), None);
        assert_eq!(flag_file(&d, ""), None);
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn the_codes_are_unique_and_english_comes_first() {
        assert_eq!(LANGUAGES[0].0, "en_US");
        let mut codes: Vec<_> = LANGUAGES.iter().map(|l| l.0).collect();
        codes.sort();
        codes.dedup();
        assert_eq!(codes.len(), LANGUAGES.len());
    }

    #[test]
    fn every_catalog_belongs_to_a_known_language_and_has_every_id() {
        for (code, json) in CATALOGS {
            assert!(LANGUAGES.iter().any(|(c, _)| c == code), "{code}");
            let file: BTreeMap<String, String> = serde_json::from_str(json).unwrap_or_else(|e| panic!("{code}: {e}"));
            assert!(file.keys().eq(ids().keys()), "{code} does not have the ids of en_US.json: run tools/update-translations.sh");
            assert!(file.values().all(|t| !t.is_empty()), "{code} has an empty text");
        }
        for (code, _) in LANGUAGES {
            assert!(CATALOGS.iter().any(|(c, _)| c == code), "lang/{code}.json is missing");
        }
    }

    #[test]
    fn every_translation_keeps_the_numbers_of_its_text() {
        let marks = |s: &str| {
            let mut m: Vec<_> = s.match_indices('%').filter_map(|(i, _)| s[i + 1..].chars().next().filter(char::is_ascii_digit)).collect();
            m.sort();
            m
        };
        for (code, json) in CATALOGS {
            let file: BTreeMap<String, String> = serde_json::from_str(json).unwrap();
            for (id, text) in file {
                assert_eq!(marks(&text), marks(&ids()[&id]), "{code} {id}");
            }
        }
    }

    /// The texts written in the code: the `tr!` calls in src/ and the `qsTr` calls in qml/ (plain string literals).
    fn source_texts() -> std::collections::BTreeSet<String> {
        let mut found = std::collections::BTreeSet::new();
        for (dir, ext, call) in [("src", "rs", concat!("tr", "!(")), ("qml", "qml", "qsTr(")] {
            let mut stack = vec![std::path::PathBuf::from(format!("{}/{dir}", env!("CARGO_MANIFEST_DIR")))];
            while let Some(dir) = stack.pop() {
                for entry in std::fs::read_dir(dir).unwrap().flatten() {
                    let path = entry.path();
                    if path.is_dir() {
                        stack.push(path);
                    } else if path.extension().is_some_and(|e| e == ext) {
                        let code = std::fs::read_to_string(&path).unwrap();
                        for (at, _) in code.match_indices(call) {
                            if code[..at].ends_with(|c: char| c.is_alphanumeric() || c == '_') || code[..at].rsplit('\n').next().is_some_and(|l| l.trim_start().starts_with("//")) {
                                continue;
                            }
                            if let Some(rest) = code[at + call.len()..].trim_start().strip_prefix('"') {
                                let (mut text, mut chars) = (String::new(), rest.chars());
                                while let Some(c) = chars.next() {
                                    match c {
                                        '"' => break,
                                        '\\' => match chars.next() {
                                            Some('n') => text.push('\n'),
                                            Some(e) => text.push(e),
                                            None => break,
                                        },
                                        c => text.push(c),
                                    }
                                }
                                found.insert(text);
                            }
                        }
                    }
                }
            }
        }
        found
    }

    #[test]
    fn every_text_has_an_id() {
        let known: std::collections::HashSet<&str> = ids().values().map(|s| s.as_str()).collect();
        let sources = source_texts();
        for s in &sources {
            assert!(known.contains(s.as_str()), "run tools/update-translations.sh: no id for {s:?}");
        }
        assert_eq!(known.len(), ids().len(), "two ids have the same text");
        for (id, s) in ids() {
            assert!(sources.contains(s.as_str()), "run tools/update-translations.sh: {id} is not used any more");
        }
    }

    #[test]
    fn the_languages_folder_is_filled_and_new_lines_are_added_at_the_bottom() {
        let dir = std::env::temp_dir().join(format!("easyboard-lang-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        sync_folder(&dir, "1.0");
        let read = |name: &str| -> BTreeMap<String, String> { serde_json::from_str(&std::fs::read_to_string(dir.join(name)).unwrap()).unwrap() };
        assert_eq!(read("de_DE.json")["colors.red"], "Rot");
        assert_eq!(read("de_DE.json").len(), ids().len());
        assert_eq!(read("en_US.json")["colors.red"], "Red");
        // (the version marker is no language)
        assert_eq!(std::fs::read_dir(&dir).unwrap().flatten().filter(|e| e.path().extension().is_some_and(|x| x == "json")).count(), LANGUAGES.len());
        std::fs::write(dir.join("de_DE.json"), r#"{"colors.red": "Knallrot"}"#).unwrap();
        std::fs::remove_file(dir.join("fr_FR.json")).unwrap();
        sync_folder(&dir, "1.0");
        assert_eq!(read("fr_FR.json")["colors.red"], "Rouge");
        // same version: a file with only the user's lines gets the other lines at the bottom, after them, and keeps its own texts
        let de = std::fs::read_to_string(dir.join("de_DE.json")).unwrap();
        assert!(de.starts_with("{\"colors.red\": \"Knallrot\"") && de.trim_end().ends_with('}'));
        assert_eq!(read("de_DE.json")["colors.red"], "Knallrot");
        assert_eq!(read("de_DE.json")["colors.blue"], "Blau");
        assert_eq!(read("de_DE.json").len(), ids().len());
        assert!(!dir.join("backup").exists());
        // an empty file, and one that is not JSON
        std::fs::write(dir.join("it_IT.json"), "{}").unwrap();
        std::fs::write(dir.join("es_ES.json"), "{ not json").unwrap();
        sync_folder(&dir, "1.0");
        assert_eq!(read("it_IT.json").len(), ids().len());
        assert_eq!(std::fs::read_to_string(dir.join("es_ES.json")).unwrap(), "{ not json");
        let once = std::fs::read_to_string(dir.join("de_DE.json")).unwrap();
        sync_folder(&dir, "1.0");
        assert_eq!(std::fs::read_to_string(dir.join("de_DE.json")).unwrap(), once);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_new_version_keeps_a_copy_of_files_that_differ_and_brings_the_built_in_texts() {
        let dir = std::env::temp_dir().join(format!("easyboard-lang-update-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        sync_folder(&dir, "1.0");
        let read = |name: &str| -> BTreeMap<String, String> { serde_json::from_str(&std::fs::read_to_string(dir.join(name)).unwrap()).unwrap() };
        std::fs::write(dir.join("de_DE.json"), r#"{"colors.red": "Knallrot"}"#).unwrap();
        // fr_FR is as it was written, de_AT is not a built-in language
        std::fs::write(dir.join("de_AT.json"), r#"{"_name": "Österreichisch"}"#).unwrap();
        sync_folder(&dir, "1.1");
        assert_eq!(read("de_DE.json")["colors.red"], "Rot", "the built-in text is back");
        assert_eq!(std::fs::read_to_string(dir.join("backup/1.0/de_DE.json")).unwrap(), r#"{"colors.red": "Knallrot"}"#);
        assert!(!dir.join("backup/1.0/fr_FR.json").exists(), "a file that is the same needs no copy");
        assert_eq!(std::fs::read_to_string(dir.join("de_AT.json")).unwrap(), r#"{"_name": "Österreichisch"}"#);
        assert_eq!(std::fs::read_to_string(dir.join(".version")).unwrap(), "1.1");
        // changed again within this version: nothing happens until the next one
        std::fs::write(dir.join("de_DE.json"), r#"{"colors.red": "Feuerrot"}"#).unwrap();
        sync_folder(&dir, "1.1");
        assert_eq!(read("de_DE.json")["colors.red"], "Feuerrot");
        // files from before the version was kept
        std::fs::remove_file(dir.join(".version")).unwrap();
        sync_folder(&dir, "1.2");
        assert_eq!(read("de_DE.json")["colors.red"], "Rot");
        assert!(dir.join("backup/older/de_DE.json").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn languages_added_to_the_folder_are_found() {
        let dir = std::env::temp_dir().join(format!("easyboard-custom-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let put = |name: &str, text: &str| std::fs::write(dir.join(name), text).unwrap();
        put("pirate.json", r#"{"_name": "Pirate", "colors.red": "Crimson"}"#);
        put("de_AT.json", r#"{"_name": "Österreichisch"}"#);
        put("plain.json", "{}");
        put("de_DE.json", r#"{"_name": "Hacked"}"#);
        put("broken.json", "{ nope");
        put("two words.json", "{}");
        put("notes.txt", "{}");
        let found = scan_custom(&dir);
        let names: Vec<_> = found.iter().map(|(c, n)| format!("{c}={n}")).collect();
        assert_eq!(names, ["pirate=Pirate", "plain=plain", "de_AT=Österreichisch"]);
        let _ = std::fs::remove_dir_all(&dir);
        // "_name" is not a text; a regional file starts from the built-in language
        assert_eq!(by_source(r#"{"_name": "X", "colors.red": "Crimson"}"#, "x", true).unwrap(), r#"{"Red":"Crimson"}"#);
        assert_eq!(base_catalog("de_AT"), catalog("de_DE"));
        assert!(base_catalog("pirate").is_none());
    }
}
