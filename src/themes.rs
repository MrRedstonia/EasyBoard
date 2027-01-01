//! Themes: folders in `<config>/themes/`, each with a `theme.xml` (see THEMES.md) and any pictures,
//! fonts, icons and QML/JavaScript files it uses. The built-in themes are written there on startup.

use parking_lot::Mutex;
use serde_json::{json, Map, Value};
use std::{
    collections::HashMap,
    fs,
    io::Read,
    path::{Component, Path, PathBuf},
};

pub fn themes_dir() -> PathBuf {
    crate::config::data_dir().join("themes")
}

/// Marks a built-in theme folder that EasyBoard manages. Delete it to keep your own edits: the
/// folder is then never touched again.
const MARKER: &str = ".builtin";
/// Most a theme file may come to once unpacked.
const MAX_UNPACKED: u64 = 200_000_000;

macro_rules! files {
    ($dir:literal: $($f:literal),* $(,)?) => {
        &[$(($f, include_bytes!(concat!("../themes/", $dir, "/", $f)) as &[u8])),*]
    };
}

/// (folder, [(file, contents)])
const BUILTIN: &[(&str, &[(&str, &[u8])])] = &[
    ("kitty", files!("kitty": "theme.xml", "Background.qml", "BoardPattern.qml", "paw.svg", "bow.svg", "cat.svg", "bow-pink.svg", "paw-pink.svg", "HeartSpinner.qml", "HeartId.qml")),
    ("legacy", files!("legacy": "theme.xml", "light.xml")),
    ("liquid-glass", files!("liquid-glass": "theme.xml", "dark.xml", "translucent.xml", "Blobs.qml", "GlassId.qml", "Glass.qml", "PictureGlass.qml", "glass.frag.qsb", "TileLabel.qml", "Tooltip.qml", "SwitchKnob.qml", "Rim.qml", "Shadow.qml")),
    ("oled", files!("oled": "theme.xml")),
    ("starry-night", files!("starry-night": "theme.xml", "Sky.qml", "moon.svg")),
];

/// Writes the built-in themes into the themes folder: new ones, and changed versions of ones that
/// still carry the marker (so an app update brings theme fixes along).
pub fn install_builtins() {
    // built-in themes this version no longer ships (still carrying the marker, so never edited by the
    // user) are taken away
    if let Ok(rd) = fs::read_dir(themes_dir()) {
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            if e.path().join(MARKER).exists() && !BUILTIN.iter().any(|(f, _)| *f == name) {
                let _ = fs::remove_dir_all(e.path());
            }
        }
    }
    for (folder, files) in BUILTIN {
        // the marker holds a fingerprint of the theme's files, so any change in them is installed
        let version = format!(
            "{:016x}",
            files.iter().fold(0xcbf2_9ce4_8422_2325u64, |h, (name, bytes)| {
                name.bytes().chain(bytes.iter().copied()).fold(h, |h, b| (h ^ b as u64).wrapping_mul(0x0100_0000_01b3))
            })
        );
        let dir = themes_dir().join(folder);
        let marker = dir.join(MARKER);
        let write = if !dir.exists() {
            true
        } else {
            match fs::read_to_string(&marker) {
                Ok(v) => v.trim() != version,
                Err(_) => false, // marker removed: the user owns this folder now
            }
        };
        if !write {
            continue;
        }
        // an update starts from an empty folder, so files a newer version dropped don't linger
        // (the folder still carries the marker, so it was never edited by hand)
        if dir.exists() {
            let _ = fs::remove_dir_all(&dir);
        }
        for (name, bytes) in files.iter() {
            let path = dir.join(name);
            if let Some(p) = path.parent() {
                let _ = fs::create_dir_all(p);
            }
            let _ = fs::write(&path, bytes);
        }
        let _ = fs::write(&marker, &version);
    }
}

/// Is this usable as a theme id? Lowercase letters, digits, dots, dashes and underscores (3 to 64 characters, starting
/// with a letter or digit): `liquidglass`, `mrredstonia.liquidglass`, `com.mrredstonia.liquidglass`.
pub fn valid_id(id: &str) -> bool {
    (3..=64).contains(&id.len())
        && id.chars().next().is_some_and(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
        && id.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '.' | '-' | '_'))
}

/// The id a theme.xml gives itself: None when it has none (allowed: such a theme is named by its folder), or why the one
/// it has can't be used.
fn id_of(root: roxmltree::Node) -> Result<Option<String>, String> {
    match root.attribute("id").map(str::trim) {
        None | Some("") => Ok(None),
        Some(id) if !valid_id(id) => Err(format!("The theme's id \"{id}\" is not usable: use 3 to 64 lowercase letters, digits, dots, dashes or underscores, like \"yourname.themename\".")),
        Some(id) => Ok(Some(id.to_string())),
    }
}

/// The folder name to use when there is no id: the folder it was packed in (or the file's name), made safe.
fn fallback_folder(prefix: &Path, file: &Path) -> String {
    let name = prefix
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .or_else(|| file.file_stem().map(|n| n.to_string_lossy().into_owned()))
        .unwrap_or_else(|| "theme".into());
    let name: String = name.chars().map(|c| if c.is_alphanumeric() || c == '-' || c == '_' || c == ' ' { c } else { '-' }).collect();
    let name = name.trim().trim_start_matches('.').to_string();
    if name.is_empty() { "theme".into() } else { name }
}

/// The folder of the installed theme with this id, if there is one.
fn installed_with_id(base: &Path, id: &str) -> Option<PathBuf> {
    // (folders starting with a dot are being installed, not installed)
    fs::read_dir(base).ok()?.flatten().map(|e| e.path()).filter(|p| p.is_dir() && !p.file_name().is_some_and(|n| n.to_string_lossy().starts_with('.'))).find(|p| {
        fs::read_to_string(p.join("theme.xml"))
            .ok()
            .and_then(|t| roxmltree::Document::parse(t.trim_start_matches('\u{feff}')).ok().map(|d| d.root_element().attribute("id").map(str::trim) == Some(id)))
            .unwrap_or(false)
    })
}

/// Where an installed theme goes. With an id: the folder of the installed theme with the same id (it is replaced), or a
/// new folder named after the id. Without one: a new folder named after where it came from.
/// (the folder, whether it replaces one)
fn plan_install(base: &Path, id: Option<&str>, fallback: &str) -> Result<(PathBuf, bool), String> {
    let name = match id {
        Some(id) => {
            if let Some(dir) = installed_with_id(base, id) {
                if is_builtin(&dir) {
                    return Err(tr!("That id belongs to one of EasyBoard's built-in themes, which can't be replaced. The theme's maker needs to choose its own id."));
                }
                return Ok((dir, true));
            }
            id
        }
        None => fallback,
    };
    let mut dir = base.join(name);
    let mut n = 2;
    while dir.exists() {
        dir = base.join(format!("{name}-{n}"));
        n += 1;
    }
    Ok((dir, false))
}

fn is_builtin(dir: &Path) -> bool {
    dir.join(MARKER).exists()
}

fn file_url(p: &Path) -> String {
    let s = p.to_string_lossy().replace('\\', "/");
    if s.starts_with('/') { format!("file://{s}") } else { format!("file:///{s}") }
}

/// A file inside the theme folder (never outside it), as a path.
fn inside(dir: &Path, rel: &str) -> Option<PathBuf> {
    let rel = Path::new(rel.trim());
    if rel.as_os_str().is_empty() || rel.components().any(|c| !matches!(c, Component::Normal(_))) {
        return None;
    }
    let p = dir.join(rel);
    p.exists().then_some(p)
}

/// The style chosen for each theme (theme id -> style id), set from the settings.
static STYLES: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

pub fn set_styles(map: HashMap<String, String>) {
    *STYLES.lock() = Some(map);
}

pub fn set_style(theme: &str, style: &str) {
    STYLES.lock().get_or_insert_with(HashMap::new).insert(theme.to_string(), style.to_string());
}

fn chosen_style(theme: &str) -> String {
    STYLES.lock().as_ref().and_then(|m| m.get(theme).cloned()).unwrap_or_default()
}

/// A bit of XML kept as a tree, so a style can be laid over the theme (themes use attributes only).
struct Node {
    tag: String,
    attrs: Vec<(String, String)>,
    children: Vec<Node>,
}

impl Node {
    fn from(n: roxmltree::Node) -> Node {
        Node {
            tag: n.tag_name().name().to_string(),
            attrs: n.attributes().map(|a| (a.name().to_string(), a.value().to_string())).collect(),
            children: n.children().filter(|c| c.is_element()).map(Node::from).collect(),
        }
    }
    fn set(&mut self, k: &str, v: &str) {
        match self.attrs.iter_mut().find(|(n, _)| n == k) {
            Some(a) => a.1 = v.to_string(),
            None => self.attrs.push((k.to_string(), v.to_string())),
        }
    }
    fn get(&self, k: &str) -> Option<&str> {
        self.attrs.iter().find(|(n, _)| n == k).map(|(_, v)| v.as_str())
    }
    /// Lays `over` on this one: its attributes win, elements with the same tag (and the same name / area /
    /// part, for the ones that come in several) are merged, others are added. `<element>` entries replace
    /// the theme's own.
    fn merge(&mut self, over: &Node) {
        for (k, v) in &over.attrs {
            self.set(k, v);
        }
        let mut cleared_elements = false;
        for oc in over.children.iter().filter(|c| c.tag != "styles") {
            let key = match oc.tag.as_str() {
                "tilecolor" | "icon" => Some("name"),
                "translation" => Some("lang"),
                "order" => Some("area"),
                "replace" => Some("part"),
                "hide" => Some("element"),
                _ => None,
            };
            if oc.tag == "element" {
                if !cleared_elements {
                    self.children.retain(|c| c.tag != "element");
                    cleared_elements = true;
                }
                self.children.push(Node { tag: oc.tag.clone(), attrs: oc.attrs.clone(), children: Vec::new() });
                continue;
            }
            let same = |c: &Node| c.tag == oc.tag && key.is_none_or(|k| c.get(k) == oc.get(k));
            match self.children.iter_mut().find(|c| same(c)) {
                Some(base) => base.merge(oc),
                None => self.children.push(Node { tag: oc.tag.clone(), attrs: oc.attrs.clone(), children: oc.children.iter().map(|c| Node { tag: c.tag.clone(), attrs: c.attrs.clone(), children: Vec::new() }).collect() }),
            }
        }
    }
    fn write(&self, out: &mut String) {
        let esc = |v: &str| v.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;");
        out.push('<');
        out.push_str(&self.tag);
        for (k, v) in &self.attrs {
            out.push_str(&format!(" {k}=\"{}\"", esc(v)));
        }
        if self.children.is_empty() {
            out.push_str("/>");
        } else {
            out.push('>');
            for c in &self.children {
                c.write(out);
            }
            out.push_str(&format!("</{}>", self.tag));
        }
    }
}

/// The `<translation lang="...">` block of a theme for a language (`code` like "pt_BR"): the exact code first, then the
/// language alone ("pt"). Matching ignores case and treats "-" as "_".
fn translation<'a>(root: roxmltree::Node<'a, 'a>, code: &str) -> Option<roxmltree::Node<'a, 'a>> {
    let norm = |s: &str| s.trim().to_lowercase().replace('-', "_");
    let code = norm(code);
    let blocks: Vec<_> = root.children().filter(|n| n.has_tag_name("translation")).collect();
    let find = |want: &str| blocks.iter().copied().find(|n| n.attribute("lang").is_some_and(|l| norm(l) == want));
    find(&code).or_else(|| find(code.split('_').next().unwrap_or("")))
}

/// An attribute of `<theme>` ("name", "description") in the language in use: the theme's translation of it when it has one.
fn local<'a>(root: roxmltree::Node<'a, 'a>, attr: &str) -> Option<&'a str> {
    translation(root, crate::i18n::current()).and_then(|t| t.attribute(attr)).or_else(|| root.attribute(attr))
}

/// The styles a theme offers: (id, name, file). The first one is the default; one without a `file` is
/// theme.xml itself. See THEMES.md ("Styles").
fn styles_in(root: roxmltree::Node) -> Vec<(String, String, Option<String>)> {
    root.children()
        .filter(|n| n.has_tag_name("styles"))
        .flat_map(|v| v.children().filter(|n| n.has_tag_name("style")).collect::<Vec<_>>())
        .filter_map(|n| {
            let id = n.attribute("id")?.trim().to_string();
            let local_name = translation(root, crate::i18n::current())
                .and_then(|t| t.children().filter(|s| s.has_tag_name("style")).find(|s| s.attribute("id").map(str::trim) == Some(id.as_str())))
                .and_then(|s| s.attribute("name"));
            let name = local_name.or(n.attribute("name")).unwrap_or(&id).to_string();
            (!id.is_empty()).then(|| (id, name, n.attribute("file").map(|f| f.to_string())))
        })
        .collect()
}

/// theme.xml, with the chosen style laid over it (`style` "" or unknown: the first one).
fn read_xml(dir: &Path, style: &str) -> Result<String, String> {
    let text = fs::read_to_string(dir.join("theme.xml")).map_err(|e| format!("theme.xml: {e}"))?;
    let Ok(doc) = roxmltree::Document::parse(&text) else { return Ok(text) };
    let root = doc.root_element();
    let styles = styles_in(root);
    let Some(entry) = styles.iter().find(|(id, _, _)| id == style).or(styles.first()) else { return Ok(text) };
    let Some(file) = entry.2.as_deref().and_then(|f| inside(dir, f)) else { return Ok(text) };
    let over_text = fs::read_to_string(&file).map_err(|e| format!("{}: {e}", file.display()))?;
    let over_doc = roxmltree::Document::parse(&over_text).map_err(|e| format!("{}: {e}", file.display()))?;
    let mut base = Node::from(root);
    base.merge(&Node::from(over_doc.root_element()));
    let mut out = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>");
    base.write(&mut out);
    Ok(out)
}

/// A theme turning the sandbox off: `<sandbox enabled="false" reason="..."/>` (the old
/// `<javascript reason="...">` still gives the reason). (opted out, the author's reason)
fn sandbox_opt_out(root: roxmltree::Node) -> (bool, String) {
    let sb = root.children().find(|n| n.has_tag_name("sandbox"));
    let off = sb.and_then(|n| n.attribute("enabled")).map(|v| v.trim().eq_ignore_ascii_case("false")).unwrap_or(false);
    let reason = sb
        .and_then(|n| n.attribute("reason"))
        .or_else(|| root.children().find(|n| n.has_tag_name("javascript")).and_then(|n| n.attribute("reason")))
        .map(str::trim)
        .unwrap_or("")
        .to_string();
    (off, reason)
}

/// Things in a theme's code that the sandbox cannot make harmless, because they belong to the language
/// itself (the second engine has no way to take them away): opening links or programs, quitting the app,
/// running code built from text, reaching the global object, opening windows. A sandboxed theme that uses
/// one is not run; the author can turn the sandbox off instead (and the user is told).
const SANDBOX_FORBIDDEN: &[(&str, &str)] = &[
    ("openUrlExternally", "opens links or programs"),
    ("Qt.quit", "quits the app"),
    ("Qt.exit", "quits the app"),
    ("Qt.include", "loads code by name"),
    ("Qt.application", "reads the app's state"),
    ("Qt.platform", "reads the system's state"),
    ("createQmlObject", "builds code from text"),
    ("createComponent", "loads code by name"),
    ("eval(", "runs code built from text"),
    ("Function(", "runs code built from text"),
    ("globalThis", "reaches the global object"),
    ("WorkerScript", "starts scripts of its own"),
    ("ApplicationWindow", "opens windows"),
];

fn is_ident(c: char) -> bool {
    c.is_alphanumeric() || c == '_' || c == '$'
}

/// The code of a QML/JS file without its comments and with the insides of its strings blanked out (what is said in a
/// comment or a text can't do anything), and the places where the check can't be sure what it is reading: a
/// backslash outside a text, a regular expression, and a slash with a quote after it on the same line (a division
/// or a regular expression? Reading it wrongly could hide code from the check). Those are refused, because a check
/// that guesses can be led astray by someone who wants it to.
fn read_code(text: &str) -> (String, Vec<(usize, &'static str)>) {
    let c: Vec<char> = text.chars().collect();
    let line_at = |i: usize| 1 + c[..i.min(c.len())].iter().filter(|x| **x == '\n').count();
    let mut out = String::with_capacity(text.len());
    let mut doubt = Vec::new();
    // the last thing that was code (not a space, comment or text), to tell a division from a regular expression
    let (mut prev, mut word) = (None::<char>, String::new());
    let mut i = 0;
    while i < c.len() {
        match c[i] {
            '/' if c.get(i + 1) == Some(&'/') => {
                while i < c.len() && c[i] != '\n' { i += 1; }
            }
            '/' if c.get(i + 1) == Some(&'*') => {
                i += 2;
                while i + 1 < c.len() && !(c[i] == '*' && c[i + 1] == '/') {
                    if c[i] == '\n' { out.push('\n'); }
                    i += 1;
                }
                i += 2;
                out.push(' ');
            }
            q @ ('"' | '\'' | '`') => {
                out.push(q);
                i += 1;
                while i < c.len() && c[i] != q {
                    if c[i] == '\\' { i += 1; }
                    if c.get(i) == Some(&'\n') { out.push('\n'); }
                    i += 1;
                }
                out.push(q);
                i += 1;
                prev = Some(q);
                word.clear();
            }
            '/' => {
                let regex_here = match prev {
                    None => true,
                    Some(p) if is_ident(p) => matches!(word.as_str(), "return" | "typeof" | "instanceof" | "in" | "of" | "new" | "delete" | "void" | "throw" | "case" | "do" | "else"),
                    Some(p) => "(,=:[!&|?{;+-*%<>~^".contains(p),
                };
                let line_end = c[i + 1..].iter().position(|x| *x == '\n').map_or(c.len(), |n| i + 1 + n);
                let quoted = c[i + 1..line_end].iter().position(|x| *x == '/').is_some_and(|n| c[i + 1..i + 1 + n].iter().any(|x| matches!(x, '"' | '\'' | '`')));
                if regex_here {
                    doubt.push((line_at(i), "a regular expression"));
                } else if quoted {
                    doubt.push((line_at(i), "a slash with a quote after it (a division, or a regular expression?)"));
                }
                out.push('/');
                i += 1;
                prev = Some('/');
                word.clear();
            }
            ch => {
                if ch == '\\' {
                    doubt.push((line_at(i), "a backslash outside a text"));
                }
                out.push(ch);
                if !ch.is_whitespace() {
                    prev = Some(ch);
                    if is_ident(ch) { word.push(ch) } else { word.clear() }
                }
                i += 1;
            }
        }
    }
    (out, doubt)
}

/// Everything in one file's code that the sandbox can't allow, as "file:line uses X (it ...)". (A scan of the text:
/// it catches honest mistakes and lazy attacks; the sandbox itself is what keeps files, the network and the app out of
/// reach.) Whole words only: `retrieval(` or `myFunction(` are fine.
fn code_problems(name: &str, raw: &str) -> Vec<String> {
    let (text, doubt) = read_code(raw);
    let chars: Vec<char> = text.chars().collect();
    let line_of = |idx: usize| 1 + chars[..idx.min(chars.len())].iter().filter(|c| **c == '\n').count();
    let mut out: Vec<String> = doubt.into_iter().map(|(line, what)| format!("{name}:{line} has {what} (the check can't tell what it does, so the code is refused)")).collect();
    let starts_at = |i: usize, w: &str| w.chars().enumerate().all(|(k, ch)| chars.get(i + k) == Some(&ch));
    let mut i = 0;
    while i < chars.len() {
        let before_ok = i == 0 || !is_ident(chars[i - 1]);
        if before_ok {
            for (word, why) in SANDBOX_FORBIDDEN {
                if starts_at(i, word) && (word.ends_with('(') || chars.get(i + word.chars().count()).is_none_or(|c| !is_ident(*c))) {
                    out.push(format!("{name}:{} uses {} (it {why})", line_of(i), word.trim_end_matches('(')));
                }
            }
            // `Qt` is only fine when a member is read straight from it (Qt.rgba, Qt.alpha, ...): anything else
            // (`var q = Qt`, `Qt[...]`) could be used to reach the members above under another name.
            if chars[i] == 'Q' && starts_at(i, "Qt") && chars.get(i + 2).is_none_or(|c| !is_ident(*c)) && !(i > 0 && chars[i - 1] == '.') {
                let mut j = i + 2;
                while j < chars.len() && chars[j].is_whitespace() { j += 1; }
                if j < chars.len() && chars[j] != '.' {
                    out.push(format!("{name}:{} uses Qt as a value (it could be used to reach what the sandbox blocks)", line_of(i)));
                }
            }
            // a `Window { ... }` item opens a window of its own
            if chars[i] == 'W' && starts_at(i, "Window") && !(i > 0 && chars[i - 1] == '.') && chars.get(i + 6).is_none_or(|c| !is_ident(*c)) {
                let mut j = i + 6;
                while j < chars.len() && chars[j].is_whitespace() { j += 1; }
                if j < chars.len() && chars[j] == '{' {
                    out.push(format!("{name}:{} opens a window (a Window {{ }} item)", line_of(i)));
                }
            }
        }
        i += 1;
    }
    out
}

/// True when the text has an `import` of a module or folder in it (`import QtQuick`, `import "parts"`): QML that
/// does anything needs one.
fn imports_something(text: &str) -> bool {
    text.match_indices("import").any(|(i, _)| {
        let before = text[..i].chars().next_back();
        let after: Vec<char> = text[i + 6..].chars().take(16).collect();
        before.is_none_or(|c| !is_ident(c) && c != '.')
            && after.first().is_some_and(|c| c.is_whitespace())
            && after.iter().find(|c| !c.is_whitespace()).is_some_and(|c| *c == '"' || c.is_ascii_uppercase())
    })
}

/// All the problems in a theme folder's code (see `code_problems`); empty when it is fine for the sandbox.
fn sandbox_problems(dir: &Path) -> Vec<String> {
    fn scan(dir: &Path, root: &Path, depth: u32, out: &mut Vec<String>) {
        let Ok(rd) = fs::read_dir(dir) else { return };
        let mut entries: Vec<_> = rd.flatten().map(|e| e.path()).collect();
        entries.sort();
        for p in entries {
            let name = p.strip_prefix(root).unwrap_or(&p).to_string_lossy().replace('\\', "/");
            if p.is_dir() {
                if depth < 8 {
                    scan(&p, root, depth + 1, out);
                } else {
                    out.push(format!("{name}: folders nested too deeply for the check (more than 8 levels)"));
                }
                continue;
            }
            let Ok(bytes) = fs::read(&p) else {
                out.push(format!("{name}: could not be read for the check"));
                continue;
            };
            // read the way QML reads it: a file with an odd byte in it is still code, and must not go unchecked
            let text = String::from_utf8_lossy(&bytes);
            let ext = p.extension().and_then(|x| x.to_str()).unwrap_or("").to_ascii_lowercase();
            // QML loads code from a file of any name (a Loader's source can be "x.txt"), so a file that starts like QML is
            // checked like QML, whatever it is called
            if ["qml", "js", "mjs"].contains(&ext.as_str()) || imports_something(&text) {
                out.extend(code_problems(&name, &text));
            }
        }
    }
    let mut out = Vec::new();
    scan(dir, dir, 0, &mut out);
    out
}

/// Why a sandboxed theme's code is refused, or None (the first problem).
fn sandbox_violation(dir: &Path) -> Option<String> {
    sandbox_problems(dir).into_iter().next()
}

/// True when a theme folder has code of its own: QML or JavaScript files (QML files run JavaScript too).
fn has_code(dir: &Path) -> bool {
    fn walk(dir: &Path, depth: u32) -> bool {
        let Ok(rd) = fs::read_dir(dir) else { return false };
        rd.flatten().any(|e| {
            let p = e.path();
            if p.is_dir() {
                depth < 8 && walk(&p, depth + 1)
            } else {
                p.extension()
                    .map(|x| ["qml", "js", "mjs"].iter().any(|c| x.eq_ignore_ascii_case(c)))
                    .unwrap_or(false)
            }
        })
    }
    walk(dir, 0)
}

/// Themes in the themes folder: [{id, name, author, description, version, builtin, window, accent,
/// text, preview, js, jsReason}]: the built-in themes first, each group sorted by name. `js`: a theme
/// you added that runs JavaScript; `jsReason`: why, in the author's words (<javascript reason="...">).
pub fn list() -> Vec<Value> {
    let mut out = Vec::new();
    let Ok(rd) = fs::read_dir(themes_dir()) else { return out };
    for e in rd.flatten() {
        let dir = e.path();
        if !dir.is_dir() {
            continue;
        }
        let id = e.file_name().to_string_lossy().into_owned();
        let chosen = chosen_style(&id);
        let Ok(text) = read_xml(&dir, &chosen) else { continue };
        let Ok(doc) = roxmltree::Document::parse(&text) else { continue };
        let root = doc.root_element();
        if root.tag_name().name() != "theme" {
            continue;
        }
        let styles = styles_in(root);
        let current = styles.iter().find(|(v, _, _)| *v == chosen).or(styles.first()).map(|(v, _, _)| v.clone()).unwrap_or_default();
        let colors = root.children().find(|n| n.has_tag_name("colors"));
        let c = |k: &str| colors.and_then(|n| n.attribute(k)).unwrap_or("").to_string();
        let preview = root
            .attribute("thumbnail")
            .or(root.attribute("preview"))
            .and_then(|p| inside(&dir, p))
            .map(|p| file_url(&p))
            .unwrap_or_default();
        let builtin = is_builtin(&dir);
        let (opt_out, opt_out_reason) = sandbox_opt_out(root);
        let code = !builtin && has_code(&dir);
        out.push(json!({
            "id": id,
            "name": local(root, "name").unwrap_or(&id),
            "author": root.attribute("author").unwrap_or(""),
            "description": local(root, "description").unwrap_or(""),
            "version": root.attribute("version").unwrap_or(""),
            "builtin": builtin,
            // code that runs outside the sandbox (a theme you added that turned it off)
            "unsandboxed": code && opt_out,
            "unsandboxedReason": opt_out_reason,
            "blocked": if code && !opt_out { sandbox_violation(&dir).unwrap_or_default() } else { String::new() },
            "window": c("window"),
            "accent": c("accent"),
            "text": c("text"),
            "preview": preview,
            "styles": styles.iter().map(|(v, n, _)| json!({ "id": v, "name": n })).collect::<Vec<_>>(),
            "style": current,
        }));
    }
    out.sort_by_cached_key(|v| (!v["builtin"].as_bool().unwrap_or(false), v["id"] == "legacy", v["name"].as_str().unwrap_or("").to_lowercase()));
    out
}

/// Icons the active theme replaces: icon name -> file.
static ICONS: Mutex<Option<(String, HashMap<String, PathBuf>)>> = Mutex::new(None);

/// The active theme's replacement for one of EasyBoard's icons: (theme id, file).
pub fn icon_override(name: &str) -> Option<(String, PathBuf)> {
    let g = ICONS.lock();
    let (id, map) = g.as_ref()?;
    map.get(name).map(|p| (id.clone(), p.clone()))
}

/// Reads a theme for the UI (see THEMES.md for every key). Also activates its icons.
/// `id` "" = the default look: returns Null.
pub fn load(id: &str) -> Result<Value, String> {
    *ICONS.lock() = None;
    if id.is_empty() {
        return Ok(Value::Null);
    }
    let dir = themes_dir().join(id);
    let text = read_xml(&dir, &chosen_style(id))?;
    let doc = roxmltree::Document::parse(&text).map_err(|e| format!("theme.xml: {e}"))?;
    let root = doc.root_element();
    if root.tag_name().name() != "theme" {
        return Err("theme.xml: the outer element must be <theme>".into());
    }
    let child = |tag: &str| root.children().find(|n| n.has_tag_name(tag));
    // all attributes of an element as strings
    let attrs = |tag: &str| -> Map<String, Value> {
        child(tag)
            .map(|n| n.attributes().map(|a| (a.name().to_string(), Value::String(a.value().to_string()))).collect())
            .unwrap_or_default()
    };
    let num = |m: &Map<String, Value>, k: &str, d: f64| -> f64 {
        m.get(k).and_then(|v| v.as_str()).and_then(|s| s.trim().parse().ok()).unwrap_or(d)
    };
    let url_of = |rel: Option<&str>| rel.and_then(|r| inside(&dir, r)).map(|p| file_url(&p)).unwrap_or_default();

    let mut colors = attrs("colors");
    let dark = colors.remove("dark").and_then(|v| v.as_str().map(|s| s != "false")).unwrap_or(true);

    let font = attrs("font");
    let bg = attrs("background");
    let win = attrs("window");
    let side = attrs("sidebar");
    let layout = attrs("layout");
    let controls = attrs("controls");
    let anim = attrs("animations");

    let mut icons = HashMap::new();
    let mut icon_json = Map::new();
    for n in root.children().filter(|n| n.has_tag_name("icon")) {
        if let (Some(name), Some(p)) = (n.attribute("name"), n.attribute("file").and_then(|f| inside(&dir, f))) {
            icon_json.insert(name.to_string(), Value::String(file_url(&p)));
            icons.insert(name.to_string(), p);
        }
    }
    *ICONS.lock() = Some((id.to_string(), icons));

    let hide: Vec<Value> = root
        .children()
        .filter(|n| n.has_tag_name("hide"))
        .filter_map(|n| n.attribute("element").map(|e| Value::String(e.to_string())))
        .collect();
    // <replace part="spinner" file="Heart.qml"/>: a QML file drawn instead of one of EasyBoard's parts
    let mut parts = Map::new();
    for n in root.children().filter(|n| n.has_tag_name("replace")) {
        if let Some(part) = n.attribute("part") {
            let url = url_of(n.attribute("file"));
            if !url.is_empty() {
                parts.insert(part.trim().to_string(), Value::String(url));
            }
        }
    }
    let elements: Vec<Value> = root
        .children()
        .filter(|n| n.has_tag_name("element"))
        .filter_map(|n| {
            let url = url_of(n.attribute("file"));
            (!url.is_empty()).then(|| json!({ "slot": n.attribute("slot").unwrap_or("overlay"), "url": url }))
        })
        .collect();

    // Sandboxed (not built in, has code, did not opt out): its parts (<element>, <replace>) run in the second QML
    // engine. Code the sandbox can't make harmless is not run at all: the parts are left out and the reason goes
    // to the Themes page.
    let builtin = is_builtin(&dir);
    let sandboxed = !builtin && has_code(&dir) && !sandbox_opt_out(root).0;
    let mut blocked = String::new();
    let (mut elements, mut parts) = (elements, parts);
    if sandboxed {
        if let Some(why) = sandbox_violation(&dir) {
            log::warn!("theme '{}': its code is not run in the sandbox: {why} (turn the sandbox off in theme.xml, or fix it; `easyboard --check-theme` lists everything)", dir.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default());
            blocked = format!("Not run: {why}.");
        }
        if !blocked.is_empty() {
            elements.clear();
            parts.clear();
        }
    }

    // sound tiles: <tiles .../> and one <tilecolor name="red" primary=".." secondary=".." .../> per color
    let tiles = attrs("tiles");
    let tile_glyph_url = url_of(tiles.get("glyphFile").and_then(|v| v.as_str()));
    let mut tile_colors = Map::new();
    for n in root.children().filter(|n| n.has_tag_name("tilecolor")) {
        if let Some(name) = n.attribute("name") {
            let m: Map<String, Value> = n
                .attributes()
                .filter(|a| a.name() != "name")
                .map(|a| (a.name().to_string(), Value::String(a.value().to_string())))
                .collect();
            tile_colors.insert(name.trim().to_lowercase().replace([' ', '_'], ""), Value::Object(m));
        }
    }
    // <order area="sidebar" items="board, studio, |, settings"/>
    let mut order = Map::new();
    for n in root.children().filter(|n| n.has_tag_name("order")) {
        if let (Some(area), Some(items)) = (n.attribute("area"), n.attribute("items")) {
            let list: Vec<Value> = items
                .split(',')
                .map(|i| i.trim())
                .filter(|i| !i.is_empty())
                .map(|i| Value::String(i.to_string()))
                .collect();
            order.insert(area.trim().to_string(), Value::Array(list));
        }
    }

    let bg_s = |k: &str| bg.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let side_s = |k: &str, d: &str| side.get(k).and_then(|v| v.as_str()).unwrap_or(d).to_string();
    Ok(json!({
        "id": id,
        "name": local(root, "name").unwrap_or(id),
        "dir": file_url(&dir),
        "dark": dark,
        "colors": colors,
        "font": {
            "family": font.get("family").and_then(|v| v.as_str()).unwrap_or(""),
            "url": url_of(font.get("file").and_then(|v| v.as_str())),
            "size": num(&font, "size", 0.0),
            // weight of the page titles (100..900; 0 = a light 300, as in EasyBoard 0.3)
            "titleWeight": num(&font, "titleWeight", 0.0).clamp(0.0, 900.0),
            "titleFamily": font.get("titleFamily").and_then(|v| v.as_str()).unwrap_or(""),
        },
        "background": {
            "color": bg_s("color"),
            "url": url_of(bg.get("image").and_then(|v| v.as_str())),
            "mode": match bg_s("mode").as_str() { m @ ("board" | "behind" | "all") => m.to_string(), _ => "behind".into() },
            "blur": num(&bg, "blur", 0.0).clamp(0.0, 1.0),
            "opacity": num(&bg, "opacity", 1.0).clamp(0.0, 1.0),
            "brightness": num(&bg, "brightness", 1.0).clamp(0.0, 2.0),
            "textShadow": bg_s("textShadow") == "true",
        },
        "window": {
            // true: the system blurs what is behind the window (where it can), and the window's own background
            // gets see-through (`opacity`); where it can't, the window stays solid
            "blur": win.get("blur").and_then(|v| v.as_str()) == Some("true"),
            // how solid the window's background color is while the system blurs behind it (0 = clear .. 1 = solid)
            "opacity": num(&win, "opacity", 0.6).clamp(0.0, 1.0),
        },
        "sidebar": {
            // "left", "right", or "bottom": a floating dock of round buttons along the bottom
            "position": match side_s("position", "left").as_str() { "right" => "right", "bottom" => "bottom", _ => "left" },
            "activeColor": side_s("activeColor", ""),
            "hoverColor": side_s("hoverColor", ""),
            "iconColor": side_s("iconColor", ""),
            // icon and label color on the open page's button (default: iconColor)
            "activeIconColor": side_s("activeIconColor", ""),
            // the page names' font: a family (installed, or loaded with fontFile), size and weight
            "font": side_s("font", ""),
            "fontFile": url_of(side.get("fontFile").and_then(|v| v.as_str())),
            "fontSize": num(&side, "fontSize", 0.0).clamp(0.0, 40.0),
            "fontWeight": num(&side, "fontWeight", 0.0).clamp(0.0, 1000.0),
            "hoverScale": num(&side, "hoverScale", 1.0).clamp(1.0, 1.5),
            "tooltips": side_s("tooltips", "true") != "false",
            // false: never page names next to the icons (the sidebar / dock stays collapsed)
            "labels": side_s("labels", "true") != "false",
            // below: (with position="bottom") each dock button has its page's name under the icon, like iOS's tab bar
            "labelsBelow": side_s("labels", "true") == "below",
            // dock: the open page's circle slides over to the clicked one, like a drop of liquid
            "slide": side_s("slide", "false") == "true",
            "width": num(&side, "width", 50.0).clamp(40.0, 120.0),
            "expandedWidth": num(&side, "expandedWidth", 190.0).clamp(120.0, 400.0),
            "radius": num(&side, "radius", 12.0).clamp(0.0, 20.0),
            "iconSize": num(&side, "iconSize", 26.0).clamp(12.0, 36.0),
        },
        "layout": {
            "radius": num(&layout, "radius", -1.0),
            // corners of the window itself (-1 = EasyBoard's own 12; 0 = square)
            "windowRadius": num(&layout, "windowRadius", -1.0).clamp(-1.0, 40.0),
            // "modern": the new look's layout (floating sidebar and one spacing everywhere); default "classic" (EasyBoard 0.3's)
            "design": if layout.get("design").and_then(|v| v.as_str()) == Some("modern") { "modern" } else { "classic" },
            // "center": the Soundboard's search field sits in the middle of the header
            "search": layout.get("search").and_then(|v| v.as_str()).unwrap_or(""),
            // "dock": Loop / Stop sit in the bottom-left corner, next to the dock
            "boardButtons": layout.get("boardButtons").and_then(|v| v.as_str()).unwrap_or(""),
            // "dock": the Sound editor's Preview / Reset / Loop / format / Save buttons sit on both sides of the dock
            "editorButtons": layout.get("editorButtons").and_then(|v| v.as_str()).unwrap_or(""),
            // gap between the round buttons of boardButtons="dock" (default 24)
            "dockButtonGap": num(&layout, "dockButtonGap", 24.0).clamp(0.0, 60.0),
            // Loop / Stop under the board: "text" (default: the words) or "glyph" (the two icons)
            "boardButtonStyle": if layout.get("boardButtonStyle").and_then(|v| v.as_str()) == Some("glyph") { "glyph" } else { "text" },
            // Sound editor / App routing: "full" width (or a maximum in pixels; default 920), and
            // "left" (default) or "center" when narrower than the page
            "pageWidth": layout.get("pageWidth").and_then(|v| v.as_str()).unwrap_or(""),
            "pageAlign": layout.get("pageAlign").and_then(|v| v.as_str()).unwrap_or(""),
        },
        // <controls radius="..."/>: corner radius of buttons, drop-downs and fields (999 = fully round)
        "controls": {
            "radius": num(&controls, "radius", -1.0),
            // the theme's surface part (<replace part="surface">) under buttons, drop-downs and fields too
            "surface": controls.get("surface").and_then(|v| v.as_str()) == Some("true"),
            // false: no borders on controls, boxes and menus, and none on focus / selection / open
            "borders": controls.get("borders").and_then(|v| v.as_str()) != Some("false"),
            // the on / off switch: its track (0 = EasyBoard's 44 x 24) and the knob's width at rest (0 = round)
            "switchWidth": num(&controls, "switchWidth", 0.0).clamp(0.0, 90.0),
            "switchHeight": num(&controls, "switchHeight", 0.0).clamp(0.0, 44.0),
            "switchKnobWidth": num(&controls, "switchKnobWidth", 0.0).clamp(0.0, 70.0),
            // grow under the mouse / sink when pressed (1 = off)
            "hoverScale": num(&controls, "hoverScale", 1.0).clamp(1.0, 1.2),
            "pressScale": num(&controls, "pressScale", 1.0).clamp(0.8, 1.0),
            // menus fade and scale in when they open
            "menuAnimation": controls.get("menuAnimation").and_then(|v| v.as_str()) == Some("true"),
            // how the Colors button shows hidden colors: "dots" (default) or "border" (colored outline)
            "hiddenColors": if controls.get("hiddenColors").and_then(|v| v.as_str()) == Some("border") { "border" } else { "dots" },
        },
        // <audio levels="lazy|accurate"/>: how often a theme's `soundLevel` updates (10 times a second, or every ~16 ms)
        "audio": {
            "levels": if attrs("audio").get("levels").and_then(|v| v.as_str()).is_some_and(|v| v.trim().eq_ignore_ascii_case("accurate")) { "accurate" } else { "lazy" },
        },
        // <frost blur="0.5" tint="#26ffffff" saturation="0.15" brightness="0" rim="#33ffffff"/>: EasyBoard's own frosted
        // surface (what is behind is blurred, then tinted), under the same surfaces a theme's `surface` part would go
        // under. Needs no code, so it works with the sandbox on. A theme's own `surface` part wins over it.
        "frost": {
            "on": child("frost").is_some() && attrs("frost").get("enabled").and_then(|v| v.as_str()) != Some("false"),
            "blur": num(&attrs("frost"), "blur", 0.5).clamp(0.0, 1.0),
            "tint": attrs("frost").get("tint").and_then(|v| v.as_str()).unwrap_or(""),
            "saturation": num(&attrs("frost"), "saturation", 0.15).clamp(-1.0, 1.0),
            "brightness": num(&attrs("frost"), "brightness", 0.0).clamp(-1.0, 1.0),
            "rim": attrs("frost").get("rim").and_then(|v| v.as_str()).unwrap_or(""),
        },
        // <depth shadow="0.3" sheen="0.3"/>: soft shadows under tiles, boxes, buttons and the dock, and a
        // light sheen on top of them, for a raised, 3D look
        "depth": {
            "shadow": num(&attrs("depth"), "shadow", 0.0).clamp(0.0, 1.0),
            "sheen": num(&attrs("depth"), "sheen", 0.0).clamp(0.0, 1.0),
            // a shadow under the sound editor's waveform lines (for light backgrounds)
            "waveShadow": num(&attrs("depth"), "waveShadow", 0.0).clamp(0.0, 1.0),
        },
        "tiles": {
            "radius": num(&tiles, "radius", -1.0),
            // "inset" (default): a square picture with a margin; "cover": the picture fills the top and
            // the sides and fades out towards the name
            "pictureStyle": if tiles.get("pictureStyle").and_then(|v| v.as_str()) == Some("cover") { "cover" } else { "inset" },
            // the first tile: "solid" (default) or "dashed" outline
            "addStyle": if tiles.get("addStyle").and_then(|v| v.as_str()) == Some("dashed") { "dashed" } else { "solid" },
            "glyph": tiles.get("glyph").and_then(|v| v.as_str()).unwrap_or(""),
            "glyphUrl": tile_glyph_url,
            "glyphSize": num(&tiles, "glyphSize", 0.0),
            "glyphOpacity": num(&tiles, "glyphOpacity", -1.0),
            // every tile in the theme's "default" tile color, whatever color the sound has
            "uniform": tiles.get("uniform").and_then(|v| v.as_str()) == Some("true"),
            // the theme's surface part under each tile too
            "surface": tiles.get("surface").and_then(|v| v.as_str()) == Some("true"),
            // tile width in pixels (0 = the usual 190); pictures="false": no picture square, just the name;
            // ids="false": never show the sound IDs on tiles
            "width": num(&tiles, "width", 0.0).clamp(0.0, 360.0),
            "pictures": tiles.get("pictures").and_then(|v| v.as_str()) != Some("false"),
            "ids": tiles.get("ids").and_then(|v| v.as_str()) != Some("false"),
            // "left" (default) or "center": where the columns of tiles sit in the Soundboard's box
            "align": if tiles.get("align").and_then(|v| v.as_str()) == Some("center") { "center" } else { "left" },
            "hoverScale": num(&tiles, "hoverScale", 1.0).clamp(1.0, 1.3),
            // when a GIF on a tile plays: "playing" (default: while its sound plays), "always", "hover" or "never"
            "gifs": tiles.get("gifs").and_then(|v| v.as_str()).filter(|m| matches!(*m, "always" | "hover" | "never")).unwrap_or("playing"),
            "editButton": tiles.get("editButton").and_then(|v| v.as_str()) != Some("false"),
            // the round select button in the corner shows on hover (it still shows while selecting)
            "selectButton": tiles.get("selectButton").and_then(|v| v.as_str()) != Some("false"),
            "colors": tile_colors,
        },
        "order": order,
        "animSpeed": num(&anim, "speed", 1.0).clamp(0.0, 10.0),
        "icons": icon_json,
        "hide": hide,
        "elements": elements,
        "parts": parts,
        "sandboxed": sandboxed,
        "blocked": blocked,
    }))
}

/// Installs a theme from a zip file (theme.xml at the top, or inside one folder). A theme with the
/// same folder name is replaced. Returns the theme's id.
fn open_zip(path: &Path) -> Result<zip::ZipArchive<fs::File>, String> {
    let file = fs::File::open(path).map_err(|e| tr!("Could not open the theme file: %1", e))?;
    zip::ZipArchive::new(file).map_err(|_| tr!("That is not a theme file (.ebtheme or .zip)."))
}

/// Where theme.xml is in a theme zip: "" (top level) or "folder/".
fn zip_prefix(zip: &mut zip::ZipArchive<fs::File>) -> Result<PathBuf, String> {
    let mut prefix = None;
    for i in 0..zip.len() {
        let f = zip.by_index(i).map_err(|e| e.to_string())?;
        let Some(name) = f.enclosed_name() else { continue };
        if name.file_name().map(|n| n == "theme.xml").unwrap_or(false) && name.components().count() <= 2 {
            let p = name.parent().map(|p| p.to_path_buf()).unwrap_or_default();
            if prefix.as_ref().map(|q: &PathBuf| p.components().count() < q.components().count()).unwrap_or(true) {
                prefix = Some(p);
            }
        }
    }
    prefix.ok_or_else(|| tr!("The theme file has no theme.xml."))
}

/// What a theme zip is, read without installing it: {name, author, js, jsReason}. `js`: it has QML or
/// JavaScript files (code that runs inside EasyBoard), so EasyBoard asks before installing it.
pub fn inspect_zip(path: &Path) -> Result<Value, String> {
    let mut zip = open_zip(path)?;
    let prefix = zip_prefix(&mut zip)?;
    let mut js = false;
    for i in 0..zip.len() {
        let f = zip.by_index(i).map_err(|e| e.to_string())?;
        let Some(name) = f.enclosed_name() else { continue };
        if name.starts_with(&prefix)
            && name.extension().map(|x| ["qml", "js", "mjs"].iter().any(|c| x.eq_ignore_ascii_case(c))).unwrap_or(false)
        {
            js = true;
        }
    }
    let mut text = String::new();
    zip.by_name(&prefix.join("theme.xml").to_string_lossy().replace('\\', "/"))
        .map_err(|_| tr!("The theme file has no theme.xml."))?
        .read_to_string(&mut text)
        .map_err(|e| format!("theme.xml: {e}"))?;
    let doc = roxmltree::Document::parse(text.trim_start_matches('\u{feff}')).map_err(|e| format!("theme.xml: {e}"))?;
    let root = doc.root_element();
    let fallback = prefix.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let id = id_of(root)?;
    // an installed theme with the same id is replaced by this one
    let (_, replaces) = plan_install(&themes_dir(), id.as_deref(), &fallback_folder(&prefix, path))?;
    Ok(json!({
        "id": id.unwrap_or_default(),
        "replaces": replaces,
        "name": local(root, "name").map(str::to_string).unwrap_or(fallback),
        "author": root.attribute("author").unwrap_or(""),
        // code that would run outside the sandbox, so EasyBoard asks before installing it
        "unsandboxed": js && sandbox_opt_out(root).0,
        "unsandboxedReason": sandbox_opt_out(root).1,
    }))
}

/// Unpacks what is under `prefix` in a theme file into `dest`.
fn unpack(zip: &mut zip::ZipArchive<fs::File>, prefix: &Path, dest: &Path) -> Result<(), String> {
    unpack_up_to(zip, prefix, dest, MAX_UNPACKED)
}

fn unpack_up_to(zip: &mut zip::ZipArchive<fs::File>, prefix: &Path, dest: &Path, max: u64) -> Result<(), String> {
    let mut left = max;
    for i in 0..zip.len() {
        let mut f = zip.by_index(i).map_err(|e| e.to_string())?;
        // enclosed_name refuses "../" and absolute paths, so nothing lands outside the folder
        let Some(name) = f.enclosed_name() else { continue };
        let Ok(rel) = name.strip_prefix(prefix) else { continue };
        // the marker is EasyBoard's own: a theme that brings it along would count as built in (and be removed at the next start)
        if rel.as_os_str().is_empty() || rel == Path::new(MARKER) {
            continue;
        }
        let out = dest.join(rel);
        if f.is_dir() {
            fs::create_dir_all(&out).map_err(|e| e.to_string())?;
        } else {
            if let Some(p) = out.parent() {
                fs::create_dir_all(p).map_err(|e| e.to_string())?;
            }
            // what the file says about its size proves nothing, so the count is of what really comes out
            let mut file = fs::File::create(&out).map_err(|e| e.to_string())?;
            let n = std::io::copy(&mut (&mut f).take(left + 1), &mut file).map_err(|e| e.to_string())?;
            if n > left {
                return Err(tr!("This theme is too big (more than %1 MB unpacked).", max / 1_000_000));
            }
            left -= n;
        }
    }
    Ok(())
}

/// `easyboard --check-theme PATH`: reads a theme (a folder, an .ebtheme or a .zip) without installing it and
/// says what EasyBoard makes of it: every problem at once, so an author doesn't have to find them one at a time.
/// Returns the report and whether the theme is fine.
pub fn check(path: &Path) -> (String, bool) {
    let mut out = String::new();
    let mut ok = true;
    let mut say = |mark: &str, text: String| out.push_str(&format!("{mark} {text}\n"));
    // a file is unpacked to a folder of its own first
    let tmp = crate::config::scratch_dir().join(format!("check-{}", std::process::id()));
    let dir = if path.is_dir() {
        path.to_path_buf()
    } else {
        let _ = fs::remove_dir_all(&tmp);
        let r = open_zip(path).and_then(|mut z| {
            let prefix = zip_prefix(&mut z)?;
            unpack(&mut z, &prefix, &tmp)
        });
        if let Err(e) = r {
            let _ = fs::remove_dir_all(&tmp);
            return (format!("✗ {e}\n"), false);
        }
        tmp.clone()
    };
    let text = match fs::read_to_string(dir.join("theme.xml")) {
        Ok(t) => t,
        Err(_) => {
            let _ = fs::remove_dir_all(&tmp);
            return ("✗ no theme.xml\n".into(), false);
        }
    };
    let doc = match roxmltree::Document::parse(text.trim_start_matches('\u{feff}')) {
        Ok(d) => d,
        Err(e) => {
            let _ = fs::remove_dir_all(&tmp);
            return (format!("✗ theme.xml: {e}\n"), false);
        }
    };
    let root = doc.root_element();
    if root.tag_name().name() != "theme" {
        say("✗", format!("theme.xml: the top element is <{}>, not <theme>", root.tag_name().name()));
        ok = false;
    }
    say("•", format!("{} by {}", root.attribute("name").unwrap_or("(no name)"), root.attribute("author").filter(|a| !a.is_empty()).unwrap_or("(no author)")));
    let langs: Vec<_> = root.children().filter(|n| n.has_tag_name("translation")).filter_map(|n| n.attribute("lang")).collect();
    if langs.is_empty() {
        say("•", "no translations (optional: <translation lang=\"de\" name=\"...\" description=\"...\"/>, see THEMES.md)".into());
    } else {
        say("✓", format!("translated into: {}", langs.join(", ")));
        for l in langs.iter().filter(|l| !crate::i18n::LANGUAGES.iter().any(|(c, _)| c.eq_ignore_ascii_case(&l.replace('-', "_")) || c.split('_').next().is_some_and(|b| b.eq_ignore_ascii_case(l)))) {
            say("!", format!("\"{l}\" is not a language EasyBoard has (it has {}): that translation is never shown", crate::i18n::LANGUAGES.iter().map(|(c, _)| *c).collect::<Vec<_>>().join(", ")));
        }
    }
    match id_of(root) {
        Ok(Some(id)) => say("✓", format!("id: {id}")),
        Ok(None) => say("!", "no id (id=\"yourname.themename\" on <theme>): recommended".into()),
        Err(e) => {
            ok = false;
            say("✗", e);
        }
    }
    // files that theme.xml points to
    for n in doc.descendants().filter(|n| n.is_element()) {
        if let Some(f) = n.attribute("file") {
            if inside(&dir, f).is_none_or(|p| !p.exists()) {
                say("✗", format!("<{}> points to \"{f}\", which isn't in the theme's folder", n.tag_name().name()));
                ok = false;
            }
        }
    }
    let code = has_code(&dir);
    let (off, reason) = sandbox_opt_out(root);
    if !code {
        say("✓", "no code (QML or JavaScript): nothing to warn about".into());
    } else if off {
        say("!", "the sandbox is turned off: people get a warning before installing it, and the theme's code can do anything they can".into());
        if reason.is_empty() {
            say("!", "no reason given (<sandbox enabled=\"false\" reason=\"...\"/>): the warning says the author didn't explain it, which makes most people cancel".into());
        } else {
            say("•", format!("reason shown to people: {reason}"));
        }
    } else {
        let problems = sandbox_problems(&dir);
        if root.children().any(|n| n.has_tag_name("replace") && n.attribute("part") == Some("surface")) {
            ok = false;
            say("✗", "<replace part=\"surface\"> doesn't work in the sandbox (it can't see what is behind it): use <frost .../> (no code, works in the sandbox), or turn the sandbox off".into());
        }
        if problems.is_empty() {
            say("✓", "runs in the sandbox, and none of its code is refused".into());
        } else {
            ok = false;
            say("✗", "runs in the sandbox, but this code is refused (the theme's parts would not be run):".into());
            for p in problems {
                say(" ", format!("  {p}"));
            }
            say("•", "fix those, or turn the sandbox off with <sandbox enabled=\"false\" reason=\"...\"/> (see THEMES.md)".into());
        }
    }
    let _ = fs::remove_dir_all(&tmp);
    (out, ok)
}

/// Installs a theme file. A theme goes by its `id` (in theme.xml, if it has one): an installed theme with the same id is
/// replaced by the new version, whatever its folder is called. Returns the theme's folder name and whether it replaced one.
pub fn install_zip(path: &Path) -> Result<(String, bool), String> {
    let mut zip = open_zip(path)?;
    let prefix = zip_prefix(&mut zip)?;

    // unpack next to the themes, read its id, then swap it in
    let base = themes_dir();
    fs::create_dir_all(&base).map_err(|e| e.to_string())?;
    let tmp = base.join(format!(".installing-{}", std::process::id()));
    let _ = fs::remove_dir_all(&tmp);
    let result = (|| -> Result<(PathBuf, bool), String> {
        unpack(&mut zip, &prefix, &tmp)?;
        let text = read_xml(&tmp, "")?;
        let doc = roxmltree::Document::parse(text.trim_start_matches('\u{feff}')).map_err(|e| format!("theme.xml: {e}"))?;
        let id = id_of(doc.root_element())?;
        plan_install(&base, id.as_deref(), &fallback_folder(&prefix, path))
    })();
    let (dest, replaced) = match result {
        Ok(r) => r,
        Err(e) => {
            let _ = fs::remove_dir_all(&tmp);
            return Err(e);
        }
    };
    // the old copy is put aside first, so that a failure leaves the theme as it was
    let aside = base.join(format!(".replaced-{}", std::process::id()));
    let _ = fs::remove_dir_all(&aside);
    let had_old = dest.exists() && fs::rename(&dest, &aside).is_ok();
    if let Err(e) = fs::rename(&tmp, &dest) {
        if had_old {
            let _ = fs::rename(&aside, &dest);
        }
        let _ = fs::remove_dir_all(&tmp);
        return Err(tr!("Could not install the theme: %1", e));
    }
    let _ = fs::remove_dir_all(&aside);
    let folder = dest.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    Ok((folder, replaced))
}

/// Deletes an installed theme folder.
pub fn remove(id: &str) -> Result<(), String> {
    if id.is_empty() || id.contains(['/', '\\']) || id.starts_with('.') {
        return Err(tr!("Unknown theme."));
    }
    let dir = themes_dir().join(id);
    if is_builtin(&dir) {
        return Err(tr!("Built-in themes can't be removed."));
    }
    fs::remove_dir_all(dir).map_err(|e| e.to_string())
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_built_in_themes_are_translated_into_every_language() {
        for (folder, files) in BUILTIN {
            let xml = std::str::from_utf8(files.iter().find(|(n, _)| *n == "theme.xml").unwrap().1).unwrap();
            let doc = roxmltree::Document::parse(xml).unwrap();
            for (code, _) in crate::i18n::LANGUAGES.iter().filter(|(c, _)| !c.starts_with("en_")) {
                let t = translation(doc.root_element(), code).unwrap_or_else(|| panic!("{folder} has no translation for {code}"));
                assert!(t.attribute("description").is_some_and(|d| !d.is_empty()), "{folder} {code}");
                for s in styles_in(doc.root_element()).iter().map(|s| &s.0) {
                    assert!(t.children().any(|c| c.has_tag_name("style") && c.attribute("id") == Some(s.as_str())), "{folder} {code} style {s}");
                }
            }
        }
    }

    #[test]
    fn a_translation_is_found_by_the_exact_code_then_the_language() {
        let doc = roxmltree::Document::parse(r#"<theme name="A"><translation lang="pt" name="P"/><translation lang="pt-BR" name="B"/><translation lang="de" name="D"/></theme>"#).unwrap();
        let r = doc.root_element();
        assert_eq!(translation(r, "pt_BR").unwrap().attribute("name"), Some("B"));
        assert_eq!(translation(r, "pt_PT").unwrap().attribute("name"), Some("P"));
        assert_eq!(translation(r, "de").unwrap().attribute("name"), Some("D"));
        assert!(translation(r, "fr").is_none());
    }

    #[test]
    fn a_theme_goes_by_its_id() {
        for good in ["liquidglass", "mrredstonia.liquidglass", "com.mrredstonia.liquid-glass", "a_b", "9lives"] {
            assert!(valid_id(good), "{good}");
        }
        for bad in ["", "ab", "Liquid", "has space", ".hidden", "-x-", "a/b", "ü-theme", &"x".repeat(65)] {
            assert!(!valid_id(bad), "{bad}");
        }
        let base = std::env::temp_dir().join(format!("eb-id-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        // an installed theme "old-folder" has the id; a new version with that id goes into the same folder
        fs::create_dir_all(base.join("old-folder")).unwrap();
        fs::write(base.join("old-folder/theme.xml"), r#"<theme id="me.cool" name="Cool"/>"#).unwrap();
        // (the folder a theme is being unpacked into doesn't count as installed)
        fs::create_dir_all(base.join(".installing-1")).unwrap();
        fs::write(base.join(".installing-1/theme.xml"), r#"<theme id="me.cool" name="Cool v2"/>"#).unwrap();
        let (dir, replaced) = plan_install(&base, Some("me.cool"), "Whatever").unwrap();
        assert!(replaced && dir.ends_with("old-folder"));
        // a new id gets a folder of its own, named after it (and never one that is in use)
        let (dir, replaced) = plan_install(&base, Some("me.other"), "Whatever").unwrap();
        assert!(!replaced && dir.ends_with("me.other"));
        fs::create_dir_all(base.join("me.other")).unwrap();
        fs::write(base.join("me.other/theme.xml"), r#"<theme name="no id"/>"#).unwrap();
        let (dir, replaced) = plan_install(&base, Some("me.other"), "Whatever").unwrap();
        assert!(!replaced && dir.ends_with("me.other-2"));
        // built-in themes can't be replaced
        fs::create_dir_all(base.join("kitty")).unwrap();
        fs::write(base.join("kitty/theme.xml"), r#"<theme id="easyboard.kitty" name="Kitty"/>"#).unwrap();
        fs::write(base.join("kitty").join(MARKER), "x").unwrap();
        assert!(plan_install(&base, Some("easyboard.kitty"), "x").is_err());
        // a name that is taken gets a number ...
        fs::create_dir_all(base.join("Plain")).unwrap();
        fs::write(base.join("Plain/theme.xml"), r#"<theme name="Plain"/>"#).unwrap();
        let (dir, replaced) = plan_install(&base, None, "Plain").unwrap();
        assert!(!replaced && dir.ends_with("Plain-2"));
        // ... a new name just gets its folder ...
        let (dir, replaced) = plan_install(&base, None, "Brand new").unwrap();
        assert!(!replaced && dir.ends_with("Brand new"));
        // ... and the folder of a built-in theme, or of one that has an id, is never reused
        let (dir, replaced) = plan_install(&base, None, "kitty").unwrap();
        assert!(!replaced && dir.ends_with("kitty-2"));
        let (dir, replaced) = plan_install(&base, None, "old-folder").unwrap();
        assert!(!replaced && dir.ends_with("old-folder-2"));
        // no id is fine; a bad one is not
        let doc = roxmltree::Document::parse(r#"<theme name="x"/>"#).unwrap();
        assert_eq!(id_of(doc.root_element()), Ok(None));
        let doc = roxmltree::Document::parse(r#"<theme id="Bad Id" name="x"/>"#).unwrap();
        assert!(id_of(doc.root_element()).is_err());
        assert_eq!(fallback_folder(Path::new("My Theme"), Path::new("a.ebtheme")), "My Theme");
        assert_eq!(fallback_folder(Path::new(""), Path::new("/x/cool.theme.ebtheme")), "cool-theme");
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn the_sandbox_scan_reads_whole_words_and_says_where() {
        // names that merely contain a forbidden word are fine
        let fine = "Item {\n  function retrieval() { return applyFunction(1) + medieval(2) }\n  property var c: Qt.rgba(1, 0, 0, 1)\n  // Qt.quit() in a comment\n  property string t: \"eval( in a text\"\n}\n";
        assert!(code_problems("A.qml", fine).is_empty(), "{:?}", code_problems("A.qml", fine));
        // the real thing is found, on the right line, and all of them are listed
        let bad = "Item {\n  /* a\n  comment */\n  Component.onCompleted: eval(\"1\")\n  onClicked: Qt.quit()\n  property var q: Qt\n}\n";
        let p = code_problems("B.qml", bad);
        assert_eq!(p.len(), 3, "{p:?}");
        assert!(p[0].starts_with("B.qml:4 uses eval"), "{p:?}");
        assert!(p[1].starts_with("B.qml:5 uses Qt.quit"), "{p:?}");
        assert!(p[2].starts_with("B.qml:6 uses Qt as a value"), "{p:?}");
        assert_eq!(code_problems("C.qml", "Window {\n}\n").len(), 1);
    }

    #[test]
    fn check_theme_lists_every_problem() {
        let dir = std::env::temp_dir().join(format!("eb-check-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("theme.xml"), r#"<theme id="me.test" name="T" author="Me"><element slot="background" file="Bg.qml"/><element slot="overlay" file="Gone.qml"/></theme>"#).unwrap();
        fs::write(dir.join("Bg.qml"), "import QtQuick\nItem { onXChanged: Qt.quit(); property var f: globalThis }\n").unwrap();
        let (report, ok) = check(&dir);
        assert!(!ok);
        assert!(report.contains("Gone.qml") && report.contains("Bg.qml:2 uses Qt.quit") && report.contains("Bg.qml:2 uses globalThis"), "{report}");
        // with the sandbox off the code is allowed, with a warning
        fs::write(dir.join("theme.xml"), r#"<theme id="me.test" name="T" author="Me"><sandbox enabled="false" reason="Needs it."/><element slot="background" file="Bg.qml"/></theme>"#).unwrap();
        let (report, ok) = check(&dir);
        assert!(ok && report.contains("sandbox is turned off") && report.contains("Needs it."), "{report}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_install_check_reports_why_the_sandbox_is_off() {
        use std::io::Write;
        let path = std::env::temp_dir().join(format!("eb-inspect-test-{}.zip", std::process::id()));
        let mut zip = zip::ZipWriter::new(fs::File::create(&path).unwrap());
        let opts = zip::write::SimpleFileOptions::default();
        zip.start_file("theme.xml", opts).unwrap();
        zip.write_all(br#"<theme id="me.inspect" name="T" author="Me"><sandbox enabled="false" reason="Needs the keyboard."/></theme>"#).unwrap();
        zip.start_file("Bg.qml", opts).unwrap();
        zip.write_all(b"import QtQuick\nItem {}\n").unwrap();
        zip.finish().unwrap();
        let r = inspect_zip(&path).unwrap();
        let _ = fs::remove_file(&path);
        assert_eq!(r["unsandboxed"], true);
        assert_eq!(r["unsandboxedReason"], "Needs the keyboard.");
    }

    #[test]
    fn unpacking_stops_at_the_size_limit_and_never_brings_the_built_in_marker() {
        use std::io::Write;
        let base = std::env::temp_dir().join(format!("eb-unpack-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).unwrap();
        let path = base.join("t.zip");
        let mut zip = zip::ZipWriter::new(fs::File::create(&path).unwrap());
        let opts = zip::write::SimpleFileOptions::default();
        for (name, body) in [("theme.xml", vec![b'x'; 100]), (MARKER, b"x".to_vec()), ("pics/a.png", vec![0u8; 6000])] {
            zip.start_file(name, opts).unwrap();
            zip.write_all(&body).unwrap();
        }
        zip.finish().unwrap();
        let open = || zip::ZipArchive::new(fs::File::open(&path).unwrap()).unwrap();
        let out = base.join("ok");
        unpack_up_to(&mut open(), Path::new(""), &out, 10_000).unwrap();
        assert!(out.join("theme.xml").is_file() && out.join("pics/a.png").is_file());
        assert!(!out.join(MARKER).exists(), "a theme can't call itself built in");
        let err = unpack_up_to(&mut open(), Path::new(""), &base.join("big"), 5_000).unwrap_err();
        assert!(err.contains("too big"), "{err}");
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn style_is_laid_over_the_theme() {
        let dir = std::env::temp_dir().join(format!("eb-style-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        fs::write(
            dir.join("theme.xml"),
            r##"<theme name="T"><styles><style id="light" name="Light"/><style id="dark" name="Dark" file="dark.xml"/></styles>
               <colors dark="false" window="#ffffff" text="#000000"/><tilecolor name="red" primary="#ff0000"/><tilecolor name="blue" primary="#0000ff"/></theme>"##,
        )
        .unwrap();
        fs::write(
            dir.join("dark.xml"),
            r##"<theme><colors dark="true" window="#101010"/><tilecolor name="red" primary="#aa0000"/></theme>"##,
        )
        .unwrap();
        // the default (first) style is theme.xml itself
        let light = read_xml(&dir, "").unwrap();
        assert!(light.contains("#ffffff"));
        let dark = read_xml(&dir, "dark").unwrap();
        let doc = roxmltree::Document::parse(&dark).unwrap();
        let root = doc.root_element();
        let colors = root.children().find(|n| n.has_tag_name("colors")).unwrap();
        assert_eq!(colors.attribute("dark"), Some("true"));
        assert_eq!(colors.attribute("window"), Some("#101010"));
        assert_eq!(colors.attribute("text"), Some("#000000")); // kept from theme.xml
        let tc: Vec<_> = root.children().filter(|n| n.has_tag_name("tilecolor")).collect();
        assert_eq!(tc.len(), 2);
        assert_eq!(tc.iter().find(|n| n.attribute("name") == Some("red")).unwrap().attribute("primary"), Some("#aa0000"));
        assert_eq!(tc.iter().find(|n| n.attribute("name") == Some("blue")).unwrap().attribute("primary"), Some("#0000ff"));
        // an unknown style falls back to the first
        assert!(read_xml(&dir, "nope").unwrap().contains("#ffffff"));
        let _ = fs::remove_dir_all(&dir);
    }
}

#[cfg(test)]
mod sandbox_tests {
    use super::*;

    fn violation(file: &str, code: &str) -> Option<String> {
        let dir = std::env::temp_dir().join(format!("eb-sbx-{}-{}", std::process::id(), file));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join(file), code).unwrap();
        let r = sandbox_violation(&dir);
        let _ = fs::remove_dir_all(&dir);
        r
    }

    /// Like `violation`, for a folder of several files (raw bytes).
    fn violation_in(files: &[(&str, &[u8])]) -> Option<String> {
        let dir = std::env::temp_dir().join(format!("eb-sbx-multi-{}-{}", std::process::id(), files.len()));
        let _ = fs::remove_dir_all(&dir);
        for (name, body) in files {
            let p = dir.join(name);
            fs::create_dir_all(p.parent().unwrap()).unwrap();
            fs::write(p, body).unwrap();
        }
        let r = sandbox_violation(&dir);
        let _ = fs::remove_dir_all(&dir);
        r
    }

    #[test]
    fn what_the_check_cannot_read_is_refused() {
        for code in [
            // a regular expression with a quote in it: read as a text, it would hide what follows
            "Item { property var r: /\"/\n Component.onCompleted: Qt.quit()\n property string s: \"x\" }",
            "Item { property var r: /[//]/; Component.onCompleted: Qt.quit() }",
            // after a parenthesis it may be a division, so it is the quote that gives it away
            "Item { Component.onCompleted: { if (true) /\"/.test(x); Qt.quit(); var s = \"y\" } }",
            // a name written with an escape
            "Item { Component.onCompleted: Qt.qu\\u0069t() }",
            "Item { property var f: ev\\u0061l }",
        ] {
            assert!(violation("c.qml", code).is_some(), "{code}");
        }
        // (a division and a text with a slash on the same line look like a regular expression with a quote in it)
        assert!(violation("c.qml", "Item { property real a: x / 2; property string t: \"a/b\" }").is_some());
        // divisions are fine
        for code in [
            "Item { width: parent.width / 2; height: (parent.height + 4) / 2 - 1 / 3 }",
            "Item { property real a: x / y / 2; property var b: arr[1] / 2\n property string t: \"a/b\" }",
            "Item {\n width: 4 / 2\n // see http://x/y\n /* and \"this\" / that */\n }",
        ] {
            assert!(violation("c.qml", code).is_none(), "{code}");
        }
    }

    #[test]
    fn no_file_is_left_unchecked() {
        // one odd byte, and the file was skipped: QML reads it anyway
        assert!(violation_in(&[("a.qml", b"import QtQuick\nItem { // \xff\n Component.onCompleted: Qt.quit() }")]).is_some());
        // code in a file of another name, loaded with a Loader
        let payload: &[u8] = b"import QtQuick\nItem { Component.onCompleted: Qt.quit() }";
        assert!(violation_in(&[("a.qml", b"import QtQuick\nItem { Loader { source: \"p.txt\" } }"), ("p.txt", payload)]).is_some());
        assert!(violation_in(&[("a.qml", b"import QtQuick\nItem {}"), ("pic.png", payload)]).is_some());
        // pictures, notes and the like are not code
        let png: &[u8] = &[0x89, b'P', b'N', b'G', 13, 10, 26, 10, 0, 0, 0, 13, b'I', b'H', b'D', b'R', b'"', b'/', b'\\', 0, 255];
        assert!(violation_in(&[("a.qml", b"import QtQuick\nItem {}"), ("pic.png", png), ("notes.txt", b"You can import this theme, or \"not\" (and/or \"so\").")]).is_none());
        // too deep to look at
        let deep = "a/b/c/d/e/f/g/h/i/j/x.qml";
        assert!(violation_in(&[("a.qml", b"import QtQuick\nItem {}"), (deep, b"import QtQuick\nItem {}")]).is_some());
    }

    #[test]
    fn plain_drawing_code_passes() {
        assert!(violation("a.qml", "import QtQuick\n// Qt rendering is fine here\nItem { color: Qt.rgba(1,0,0,1); property string s: \"Qt.quit http://x\" }").is_none());
        assert!(violation("a.qml", "import QtQuick\nItem { property real a: Window.window.animSpeed; width: Qt.alpha(\"red\", 0.5) }").is_none());
    }

    #[test]
    fn things_the_sandbox_cannot_close_are_refused() {
        for code in [
            "Item { Component.onCompleted: Qt.openUrlExternally(\"x\") }",
            "Item { Component.onCompleted: Qt.quit() }",
            "Item { property var q: Qt }",
            "Item { Component.onCompleted: Qt['open' + 'UrlExternally']('x') }",
            "Item { Component.onCompleted: Qt.createQmlObject('Item {}', this) }",
            "Item { Component.onCompleted: eval('1') }",
            "import QtQuick.Window\nWindow { visible: true }",
        ] {
            assert!(violation("b.qml", code).is_some(), "{code}");
        }
    }
}
