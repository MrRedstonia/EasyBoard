//! Release notes shown in Settings > About: only the notes of the version that is running.
//! They ship with the app (.github/RELEASE_NOTES.md, which always describes this version). At
//! startup the GitHub release of exactly this version is fetched too, so notes corrected on GitHub
//! after the release still arrive; that copy is kept in the config folder. Other versions' notes are
//! never shown, and without that release (not published yet, or offline) the shipped notes stay.

use parking_lot::Mutex;
use std::time::Duration;

const REPO: &str = "MrRedstonia/EasyBoard";
const VERSION: &str = env!("CARGO_PKG_VERSION");
static BUNDLED: &str = include_str!("../.github/RELEASE_NOTES.md");
static FETCHING: Mutex<bool> = Mutex::new(false);

/// The fetched notes, one file per version, so a copy of another version's notes is never used.
fn cache_path() -> std::path::PathBuf {
    crate::config::config_dir().join(format!("release_notes-{VERSION}.md"))
}

/// Markdown of this version's release notes.
pub fn text() -> String {
    std::fs::read_to_string(cache_path())
        .ok()
        .filter(|t| !t.trim().is_empty())
        .unwrap_or_else(|| BUNDLED.to_string())
}

/// Fetches this version's notes in the background (at startup) and keeps them when that worked.
pub fn refresh() {
    {
        let mut f = FETCHING.lock();
        if *f {
            return;
        }
        *f = true;
    }
    std::thread::spawn(|| {
        let dir = crate::config::config_dir();
        // copies from older EasyBoard versions (all releases in one file, or another version's notes)
        if let Ok(entries) = std::fs::read_dir(&dir) {
            for e in entries.flatten() {
                let name = e.file_name().to_string_lossy().to_string();
                if name.starts_with("release_notes") && name.ends_with(".md") && e.path() != cache_path() {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
        match fetch() {
            Ok(md) => {
                let _ = std::fs::create_dir_all(&dir);
                let tmp = dir.join("release_notes.md.tmp");
                if std::fs::write(&tmp, md).is_ok() {
                    let _ = std::fs::rename(&tmp, cache_path());
                }
            }
            Err(e) => log::info!("release notes: {e}"),
        }
        *FETCHING.lock() = false;
    });
}

/// The GitHub release of this version (tag `v<version>`), with its title and date on top.
fn fetch() -> Result<String, String> {
    let url = format!("https://api.github.com/repos/{REPO}/releases/tags/v{VERSION}");
    let r: serde_json::Value = ureq::get(&url)
        .set("User-Agent", &format!("EasyBoard/{VERSION}"))
        .set("Accept", "application/vnd.github+json")
        .timeout(Duration::from_secs(10))
        .call()
        .map_err(|e| e.to_string())?
        .into_json()
        .map_err(|e| e.to_string())?;
    if r["draft"].as_bool() == Some(true) {
        return Err("the release is still a draft".into());
    }
    let notes = r["body"].as_str().unwrap_or("").replace("\r\n", "\n");
    if notes.trim().is_empty() {
        return Err("the release has no notes".into());
    }
    let name = r["name"].as_str().filter(|n| !n.trim().is_empty()).map(str::to_string).unwrap_or(format!("EasyBoard {VERSION}"));
    let date = r["published_at"].as_str().unwrap_or("").get(..10).unwrap_or("");
    let mut md = format!("## {name}\n");
    if !date.is_empty() {
        md.push_str(&format!("*{date}*\n"));
    }
    md.push('\n');
    md.push_str(notes.trim());
    md.push('\n');
    Ok(md)
}
