//! Linux: moving what older versions kept in the config folder (everything except config.json) into the data
//! folder. It copies first, checks that every copy matches its original, points config.json at the new place,
//! and only then deletes the old files, so an interruption at any point loses nothing: the next start picks up
//! where it stopped. Progress is shown by the migration window (qml/Migration.qml).

use std::{
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
    time::{Duration, Instant},
};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Phase {
    Idle,
    Copying,
    Verifying,
    Updating,
    Cleaning,
    Done,
    Failed,
}

struct State {
    phase: Phase,
    /// Bytes (copying, verifying) or files (cleaning) done and in all for the running phase.
    done: u64,
    total: u64,
    files_done: usize,
    files_total: usize,
    error: String,
}

static STATE: Mutex<State> = Mutex::new(State { phase: Phase::Idle, done: 0, total: 0, files_done: 0, files_total: 0, error: String::new() });
static RUNNING: AtomicBool = AtomicBool::new(false);
static FINISHED: AtomicBool = AtomicBool::new(false);

fn set(f: impl FnOnce(&mut State)) {
    f(&mut STATE.lock().unwrap());
}

/// Top-level names in the config folder that are not moved.
fn stays(name: &str) -> bool {
    name == "config.json" || name == "config.json.tmp" || name == ".migrate.lock"
}

/// Icons older versions wrote into the config folder: they are made in the temporary folder now.
fn legacy_icon(name: &str) -> bool {
    name == "app_icon.png" || name.starts_with("tray_icon")
}

struct Item {
    rel: PathBuf,
    size: u64,
    /// A different file is already at the new place: the old one is left alone.
    conflict: bool,
}

fn scan(old: &Path) -> Vec<Item> {
    fn walk(base: &Path, dir: &Path, out: &mut Vec<Item>) {
        let Ok(rd) = fs::read_dir(dir) else { return };
        for e in rd.flatten() {
            let path = e.path();
            let rel = path.strip_prefix(base).unwrap().to_path_buf();
            if dir == base {
                let name = e.file_name().to_string_lossy().to_string();
                if stays(&name) || legacy_icon(&name) {
                    continue;
                }
            }
            let Ok(meta) = fs::symlink_metadata(&path) else { continue };
            if meta.is_dir() {
                walk(base, &path, out);
            } else if meta.is_file() {
                out.push(Item { rel, size: meta.len(), conflict: false });
            }
        }
    }
    let mut out = Vec::new();
    walk(old, old, &mut out);
    out.sort_by(|a, b| a.rel.cmp(&b.rel));
    out
}

/// Held while the files are moved, so two EasyBoards started together don't both do it (the second waits here).
pub fn lock() -> Option<File> {
    #[cfg(target_os = "linux")]
    {
        use std::os::fd::AsRawFd;
        let dir = crate::config::config_dir();
        if !dir.is_dir() {
            return None;
        }
        let f = File::create(dir.join(".migrate.lock")).ok()?;
        // SAFETY: a plain advisory lock on a file descriptor we own
        unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_EX) };
        return Some(f);
    }
    #[allow(unreachable_code)]
    None
}

/// Is there anything to move? (Only icons that are no longer needed are removed on the spot.)
pub fn pending() -> bool {
    if !cfg!(target_os = "linux") {
        return false;
    }
    let (old, new) = (crate::config::config_dir(), crate::config::data_dir());
    if old == new || !old.is_dir() {
        return false;
    }
    remove_legacy_icons(&old);
    !scan(&old).is_empty()
}

fn remove_legacy_icons(old: &Path) {
    if let Ok(rd) = fs::read_dir(old) {
        for e in rd.flatten() {
            if legacy_icon(&e.file_name().to_string_lossy()) {
                let _ = fs::remove_file(e.path());
            }
        }
    }
}

fn same_content(a: &Path, b: &Path) -> std::io::Result<bool> {
    let (ma, mb) = (fs::metadata(a)?, fs::metadata(b)?);
    if ma.len() != mb.len() {
        return Ok(false);
    }
    let (mut fa, mut fb) = (File::open(a)?, File::open(b)?);
    let (mut ba, mut bb) = (vec![0u8; 1 << 20], vec![0u8; 1 << 20]);
    loop {
        let n = read_full(&mut fa, &mut ba)?;
        let m = read_full(&mut fb, &mut bb)?;
        if n != m || ba[..n] != bb[..m] {
            return Ok(false);
        }
        if n == 0 {
            return Ok(true);
        }
    }
}

fn read_full(f: &mut File, buf: &mut [u8]) -> std::io::Result<usize> {
    let mut got = 0;
    while got < buf.len() {
        let n = f.read(&mut buf[got..])?;
        if n == 0 {
            break;
        }
        got += n;
    }
    Ok(got)
}

/// Copies `from` to `to` (through a ".part" file, so a half-written copy is never taken for a finished one),
/// keeping the modification time. `step` is told how many bytes went over.
fn copy_file(from: &Path, to: &Path, mut step: impl FnMut(u64)) -> std::io::Result<()> {
    if let Some(dir) = to.parent() {
        fs::create_dir_all(dir)?;
    }
    let part = PathBuf::from(format!("{}.part", to.display()));
    {
        let mut src = File::open(from)?;
        let mut dst = File::create(&part)?;
        let mut buf = vec![0u8; 1 << 20];
        loop {
            let n = src.read(&mut buf)?;
            if n == 0 {
                break;
            }
            dst.write_all(&buf[..n])?;
            step(n as u64);
            if std::env::var_os("EASYBOARD_MIGRATE_SLOW").is_some() {
                std::thread::sleep(Duration::from_millis(250));
            }
        }
        dst.sync_all()?;
        if let Ok(m) = fs::metadata(from).and_then(|m| m.modified()) {
            let _ = dst.set_modified(m);
        }
    }
    fs::rename(&part, to)
}

/// Points the sounds' paths in config.json at the new place.
fn update_config(file: &Path, old: &Path, new: &Path) -> std::io::Result<()> {
    let Ok(text) = fs::read_to_string(file) else { return Ok(()) };
    let esc = |p: &Path| {
        let q = serde_json::to_string(&p.join("sounds").to_string_lossy()).unwrap_or_default();
        q.trim_matches('"').to_string()
    };
    let fixed = text.replace(&format!("{}/", esc(old)), &format!("{}/", esc(new)));
    if fixed != text {
        let tmp = file.with_extension("json.tmp");
        fs::write(&tmp, fixed)?;
        fs::rename(&tmp, file)?;
    }
    Ok(())
}

/// All of it, for the given folders. On an error nothing has been deleted.
fn migrate(old: &Path, new: &Path, config_file: &Path) -> Result<(), String> {
    let mut items = scan(old);
    let bytes: u64 = items.iter().map(|i| i.size).sum();
    let count = items.len();
    fs::create_dir_all(new).map_err(|e| format!("could not create {}: {e}", new.display()))?;

    // 1. copy
    set(|s| *s = State { phase: Phase::Copying, done: 0, total: bytes, files_done: 0, files_total: count, error: String::new() });
    for it in items.iter_mut() {
        let (from, to) = (old.join(&it.rel), new.join(&it.rel));
        if to.exists() {
            match same_content(&from, &to) {
                Ok(true) => {}
                _ => {
                    log::warn!("{} is already there with other content: the old file stays", to.display());
                    it.conflict = true;
                }
            }
            set(|s| {
                s.done += it.size;
                s.files_done += 1;
            });
            continue;
        }
        copy_file(&from, &to, |n| set(|s| s.done += n)).map_err(|e| format!("could not copy {}: {e}", it.rel.display()))?;
        set(|s| s.files_done += 1);
    }

    // 2. verify: every copy must match its original
    set(|s| {
        s.phase = Phase::Verifying;
        s.done = 0;
        s.files_done = 0;
    });
    for it in items.iter().filter(|i| !i.conflict) {
        let (from, to) = (old.join(&it.rel), new.join(&it.rel));
        match same_content(&from, &to) {
            Ok(true) => {}
            Ok(false) => {
                let _ = fs::remove_file(&to);
                return Err(format!("the copy of {} does not match the original", it.rel.display()));
            }
            Err(e) => return Err(format!("could not check {}: {e}", it.rel.display())),
        }
        set(|s| {
            s.done += it.size;
            s.files_done += 1;
        });
    }

    // 3. the settings point at the new place
    set(|s| s.phase = Phase::Updating);
    update_config(config_file, old, new).map_err(|e| format!("could not update the settings: {e}"))?;

    // 4. only now the old files go
    set(|s| {
        s.phase = Phase::Cleaning;
        s.done = 0;
        s.total = count as u64;
        s.files_done = 0;
    });
    for it in items.iter().filter(|i| !i.conflict) {
        let _ = fs::remove_file(old.join(&it.rel));
        set(|s| {
            s.done += 1;
            s.files_done += 1;
        });
    }
    remove_legacy_icons(old);
    remove_empty_dirs(old, true);
    Ok(())
}

fn remove_empty_dirs(dir: &Path, top: bool) {
    if let Ok(rd) = fs::read_dir(dir) {
        for e in rd.flatten() {
            if e.path().is_dir() {
                remove_empty_dirs(&e.path(), false);
            }
        }
    }
    if !top {
        let _ = fs::remove_dir(dir);
    }
}

/// Runs the migration on a worker thread (it can be asked for again after a failure).
pub fn start() {
    if RUNNING.swap(true, Ordering::SeqCst) {
        return;
    }
    FINISHED.store(false, Ordering::SeqCst);
    std::thread::spawn(|| {
        let began = Instant::now();
        let (old, new) = (crate::config::config_dir(), crate::config::data_dir());
        match migrate(&old, &new, &old.join("config.json")) {
            Ok(()) => {
                set(|s| s.phase = Phase::Done);
                // a very quick move would flash the window by: let it be read
                if let Some(rest) = Duration::from_millis(1500).checked_sub(began.elapsed()) {
                    std::thread::sleep(rest);
                }
                FINISHED.store(true, Ordering::SeqCst);
            }
            Err(e) => {
                log::warn!("migration: {e}");
                set(|s| {
                    s.phase = Phase::Failed;
                    s.error = e;
                });
            }
        }
        RUNNING.store(false, Ordering::SeqCst);
    });
}

/// Moves everything now, without a window (for the command line); false when it failed.
pub fn run_blocking() -> bool {
    if !pending() {
        return true;
    }
    eprintln!("Moving your files to the new folder structure...");
    start();
    while !FINISHED.load(Ordering::SeqCst) && STATE.lock().unwrap().phase != Phase::Failed {
        std::thread::sleep(Duration::from_millis(50));
    }
    let s = STATE.lock().unwrap();
    if s.phase == Phase::Failed {
        eprintln!("error: {}", s.error);
    }
    s.phase != Phase::Failed
}

/// For the event loop that keeps the window going: true when the migration is over.
pub extern "C" fn finished() -> bool {
    FINISHED.load(Ordering::SeqCst)
}

/// The state as JSON for the migration window: {phase, progress (0..1), done, total, error}.
pub fn state_json() -> String {
    let s = STATE.lock().unwrap();
    let part = if s.total > 0 { (s.done as f64 / s.total as f64).clamp(0.0, 1.0) } else { 0.0 };
    // the phases share the bar by how long they usually take
    let progress = match s.phase {
        Phase::Idle => 0.0,
        Phase::Copying => part * 0.50,
        Phase::Verifying => 0.50 + part * 0.35,
        Phase::Updating => 0.88,
        Phase::Cleaning => 0.90 + part * 0.10,
        Phase::Done => 1.0,
        Phase::Failed => part * 0.5,
    };
    let name = match s.phase {
        Phase::Idle => "idle",
        Phase::Copying => "copying",
        Phase::Verifying => "verifying",
        Phase::Updating => "updating",
        Phase::Cleaning => "cleaning",
        Phase::Done => "done",
        Phase::Failed => "failed",
    };
    serde_json::json!({ "phase": name, "progress": progress, "files": s.files_done, "filesTotal": s.files_total, "error": s.error }).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tree(base: &Path) -> (PathBuf, PathBuf, PathBuf) {
        let (old, new) = (base.join("config"), base.join("data"));
        fs::create_dir_all(old.join("sounds")).unwrap();
        fs::create_dir_all(old.join("themes/x")).unwrap();
        fs::write(old.join("sounds/a.mp3"), vec![7u8; 3_000_000]).unwrap();
        fs::write(old.join("themes/x/theme.xml"), "<theme/>").unwrap();
        fs::write(old.join("release_notes-0.3.2.md"), "notes").unwrap();
        let cfg = old.join("config.json");
        fs::write(&cfg, format!("{{\"sounds\":[{{\"path\":\"{}/sounds/a.mp3\"}}]}}", old.display())).unwrap();
        (old, new, cfg)
    }

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("easyboard-migrate-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        d
    }

    #[test]
    fn copies_verifies_repoints_and_only_then_deletes() {
        let base = dir("ok");
        let (old, new, cfg) = tree(&base);
        migrate(&old, &new, &cfg).unwrap();
        assert_eq!(fs::read(new.join("sounds/a.mp3")).unwrap().len(), 3_000_000);
        assert!(new.join("themes/x/theme.xml").is_file());
        assert!(!old.join("sounds").exists() && !old.join("themes").exists());
        assert!(old.join("config.json").is_file(), "config.json stays");
        let text = fs::read_to_string(&cfg).unwrap();
        assert!(text.contains(&format!("{}/sounds/a.mp3", new.display())), "{text}");
        assert!(scan(&old).is_empty());
        let _ = fs::remove_dir_all(base);
    }

    #[test]
    fn a_second_run_after_an_interruption_finishes_the_job() {
        let base = dir("resume");
        let (old, new, cfg) = tree(&base);
        // as if the first run had stopped after copying one file
        fs::create_dir_all(new.join("sounds")).unwrap();
        fs::copy(old.join("sounds/a.mp3"), new.join("sounds/a.mp3")).unwrap();
        migrate(&old, &new, &cfg).unwrap();
        assert!(new.join("sounds/a.mp3").is_file() && new.join("release_notes-0.3.2.md").is_file());
        assert!(scan(&old).is_empty());
        let _ = fs::remove_dir_all(base);
    }

    #[test]
    fn a_different_file_at_the_new_place_is_never_overwritten_or_deleted() {
        let base = dir("conflict");
        let (old, new, cfg) = tree(&base);
        fs::create_dir_all(new.join("sounds")).unwrap();
        fs::write(new.join("sounds/a.mp3"), b"newer").unwrap();
        migrate(&old, &new, &cfg).unwrap();
        assert_eq!(fs::read(new.join("sounds/a.mp3")).unwrap(), b"newer");
        assert!(old.join("sounds/a.mp3").is_file(), "the old file stays when it differs");
        let _ = fs::remove_dir_all(base);
    }

    #[test]
    fn content_comparison_sees_a_single_changed_byte() {
        let base = dir("cmp");
        fs::create_dir_all(&base).unwrap();
        let (a, b) = (base.join("a"), base.join("b"));
        let mut data = vec![1u8; 2_500_000];
        fs::write(&a, &data).unwrap();
        data[2_000_000] = 2;
        fs::write(&b, &data).unwrap();
        assert!(!same_content(&a, &b).unwrap());
        fs::copy(&a, &b).unwrap();
        assert!(same_content(&a, &b).unwrap());
        let _ = fs::remove_dir_all(base);
    }
}
