//! Update check and install against the GitHub Releases of the project.
//!
//! The check says whether a newer version exists. Where EasyBoard can replace itself (the Windows installer, the
//! macOS app, a Linux AppImage or an unpacked tar.gz in a folder the user can write to) the download is checked
//! against the release's SHA256SUMS.txt, installed and started again. Everything else (deb, rpm, AUR, cargo)
//! only gets a link to the release page.

use parking_lot::Mutex;
use sha2::{Digest, Sha256};
use std::{
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};

const REPO: &str = "MrRedstonia/EasyBoard";
const OFFICIAL_DOWNLOADS: &str = "https://github.com/MrRedstonia/EasyBoard/releases/download/";

static RESULT: Mutex<Option<String>> = Mutex::new(None);
static RELEASE: Mutex<Option<Release>> = Mutex::new(None);
static PROGRESS: Mutex<Progress> = Mutex::new(Progress { phase: "idle", done: 0, total: 0, error: String::new() });
static BUSY: AtomicBool = AtomicBool::new(false);
static CANCEL: AtomicBool = AtomicBool::new(false);

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Method {
    AppImage,
    Tarball,
    Windows,
    /// An all-users install (Program Files) that the installer made writable for everyone: the files are replaced
    /// from a zip by a small script, so there is no installer and no administrator prompt.
    WindowsFiles,
    Mac,
    Page,
}

impl Method {
    fn name(self) -> &'static str {
        match self {
            Method::AppImage => "appimage",
            Method::Tarball => "tarball",
            Method::Windows | Method::WindowsFiles => "windows",
            Method::Mac => "mac",
            Method::Page => "page",
        }
    }
}

#[derive(Clone)]
struct Release {
    method: Method,
    /// The AppImage file, the unpacked folder, or the .app that gets replaced.
    target: PathBuf,
    asset_name: String,
    asset_url: String,
    sums_url: String,
}

struct Progress {
    phase: &'static str,
    done: u64,
    total: u64,
    error: String,
}

fn set_progress(phase: &'static str, done: u64, total: u64) {
    let mut p = PROGRESS.lock();
    p.phase = phase;
    p.done = done;
    p.total = total;
    p.error.clear();
}

/// Starts a background check; `result()` returns `None` until it finishes.
pub fn start() {
    *RESULT.lock() = None;
    std::thread::spawn(|| {
        let r = check();
        *RESULT.lock() = Some(r.to_string());
    });
}

/// The last finished check as JSON: {state: "available"|"uptodate"|"error", current, latest, url, message,
/// method, installable}.
pub fn result() -> Option<String> {
    RESULT.lock().clone()
}

fn parse(v: &str) -> Vec<u64> {
    v.trim()
        .trim_start_matches(['v', 'V'])
        .split(['.', '-', '+'])
        .map_while(|p| p.parse::<u64>().ok())
        .collect()
}

fn newer(latest: &str, current: &str) -> bool {
    let (a, b) = (parse(latest), parse(current));
    for i in 0..a.len().max(b.len()) {
        let (x, y) = (a.get(i).copied().unwrap_or(0), b.get(i).copied().unwrap_or(0));
        if x != y {
            return x > y;
        }
    }
    // the same numbers: a release candidate ("0.4.0-rc") is older than the release
    current.contains('-') && !latest.contains('-')
}

/// A folder EasyBoard can create files in.
fn writable_dir(d: &Path) -> bool {
    let probe = d.join(format!(".easyboard-write-test-{}", std::process::id()));
    let ok = std::fs::File::create(&probe).is_ok();
    let _ = std::fs::remove_file(probe);
    ok
}

/// How this copy of EasyBoard can replace itself, and what it would replace.
fn detect() -> (Method, PathBuf) {
    let none = PathBuf::new();
    let Ok(exe) = std::env::current_exe() else { return (Method::Page, none) };
    if cfg!(windows) {
        return (Method::Windows, exe);
    }
    if cfg!(target_os = "macos") {
        // .../EasyBoard.app/Contents/MacOS/easyboard
        if let Some(app) = exe.ancestors().nth(3).filter(|a| a.extension().is_some_and(|e| e == "app")) {
            if app.parent().is_some_and(writable_dir) {
                return (Method::Mac, app.to_path_buf());
            }
        }
        return (Method::Page, none);
    }
    if !cfg!(target_os = "linux") || std::env::consts::ARCH != "x86_64" {
        return (Method::Page, none);
    }
    if let Some(img) = std::env::var_os("APPIMAGE").map(PathBuf::from) {
        if img.is_file() && img.parent().is_some_and(writable_dir) {
            return (Method::AppImage, img);
        }
        return (Method::Page, none);
    }
    // the tar.gz: <folder>/bin/easyboard, in a place the user owns (not /usr or /opt from a package)
    if exe.parent().and_then(|p| p.file_name()).is_some_and(|n| n == "bin") {
        if let Some(root) = exe.parent().and_then(|p| p.parent()) {
            if !root.starts_with("/usr") && !root.starts_with("/opt") && writable_dir(root) && root.parent().is_some_and(writable_dir) {
                return (Method::Tarball, root.to_path_buf());
            }
        }
    }
    (Method::Page, none)
}

/// The release file made for this kind of install.
fn pick_asset(assets: &[serde_json::Value], method: Method) -> Option<(String, String)> {
    let wanted = |n: &str| match method {
        Method::AppImage => n.ends_with(".AppImage"),
        Method::Tarball => n.ends_with(".tar.gz"),
        Method::Windows => n.ends_with("-setup.exe"),
        Method::WindowsFiles => n.ends_with("-windows.zip"),
        Method::Mac => n.ends_with(".dmg"),
        Method::Page => false,
    };
    assets.iter().find_map(|a| {
        let name = a["name"].as_str()?;
        wanted(name).then(|| (name.to_string(), a["browser_download_url"].as_str().unwrap_or("").to_string()))
    })
}

/// The hash listed for `name` in a SHA256SUMS.txt ("<hash>  <file>", as `sha256sum` writes it).
fn expected_hash(sums: &str, name: &str) -> Option<String> {
    sums.lines().find_map(|l| {
        let (hash, file) = l.split_once(char::is_whitespace)?;
        let file = file.trim().trim_start_matches('*');
        (file == name && hash.len() == 64 && hash.chars().all(|c| c.is_ascii_hexdigit())).then(|| hash.to_ascii_lowercase())
    })
}

fn api_url() -> String {
    std::env::var("EASYBOARD_UPDATE_URL").unwrap_or_else(|_| format!("https://api.github.com/repos/{REPO}/releases/latest"))
}

/// `github.com/<repo>/releases/latest` redirects to `.../releases/tag/<tag>`: the tag without the API.
fn latest_from_release_page() -> Option<serde_json::Value> {
    let url = format!("https://github.com/{REPO}/releases/latest");
    let agent = ureq::AgentBuilder::new().redirects(0).timeout(Duration::from_secs(10)).build();
    let resp = match agent.get(&url).set("User-Agent", concat!("EasyBoard/", env!("CARGO_PKG_VERSION"))).call() {
        Ok(r) => r,
        Err(ureq::Error::Status(_, r)) => r,
        Err(_) => return None,
    };
    let loc = resp.header("location")?.to_string();
    let tag = loc.rsplit_once("/tag/")?.1.to_string();
    Some(serde_json::json!({ "tag_name": tag, "html_url": loc }))
}

fn check() -> serde_json::Value {
    let current = env!("CARGO_PKG_VERSION");
    let err = |m: String| serde_json::json!({ "state": "error", "current": current, "message": m });
    let resp = ureq::get(&api_url())
        .set("User-Agent", &format!("EasyBoard/{current}"))
        .set("Accept", "application/vnd.github+json")
        .timeout(Duration::from_secs(10))
        .call();
    let body: serde_json::Value = match resp {
        Ok(r) => match r.into_json() {
            Ok(v) => v,
            Err(e) => return err(tr!("Unexpected answer from GitHub: %1", e)),
        },
        Err(ureq::Error::Status(404, _)) => {
            return serde_json::json!({ "state": "uptodate", "current": current, "message": tr!("No releases have been published yet.") })
        }
        // 403 / 429: GitHub's API allows 60 requests an hour per address, and a shared address (a school, a
        // VPN, an office) can use them up. The release page itself isn't limited: read the tag from there.
        Err(ureq::Error::Status(403 | 429, _)) => match latest_from_release_page() {
            Some(v) => v,
            None => return err(tr!("GitHub is limiting requests from your network right now. Try again later.")),
        },
        Err(ureq::Error::Status(c, _)) => return err(tr!("GitHub answered with status %1.", c)),
        Err(e) => return err(tr!("Could not reach GitHub: %1", e)),
    };
    let latest = body["tag_name"].as_str().unwrap_or("").trim_start_matches(['v', 'V']).to_string();
    // the link is opened from the window: only a page of this project's
    let own = format!("https://github.com/{REPO}/");
    let page = body["html_url"]
        .as_str()
        .filter(|u| u.starts_with(&own) || std::env::var_os("EASYBOARD_UPDATE_URL").is_some())
        .map(str::to_string)
        .unwrap_or(format!("https://github.com/{REPO}/releases"));
    if latest.is_empty() {
        return err(tr!("The latest release has no version tag."));
    }
    if !newer(&latest, current) {
        return serde_json::json!({ "state": "uptodate", "current": current, "latest": latest, "url": page });
    }
    let assets = body["assets"].as_array().cloned().unwrap_or_default();
    let (mut method, mut target) = detect();
    if method == Method::Windows && pick_asset(&assets, Method::WindowsFiles).is_some() {
        if let Some(dir) = target.parent().filter(|d| in_program_files(d) && writable_dir(d)) {
            (method, target) = (Method::WindowsFiles, dir.to_path_buf());
        }
    }
    let asset = pick_asset(&assets, method);
    let sums = pick_by_name(&assets, "SHA256SUMS.txt");
    let installable = method != Method::Page && asset.is_some() && sums.is_some();
    *RELEASE.lock() = match (&asset, &sums) {
        (Some((name, url)), Some(s)) if installable => {
            Some(Release { method, target, asset_name: name.clone(), asset_url: url.clone(), sums_url: s.clone() })
        }
        _ => None,
    };
    serde_json::json!({
        "state": "available", "current": current, "latest": latest, "url": page,
        "method": method.name(), "installable": installable,
    })
}

fn pick_by_name(assets: &[serde_json::Value], name: &str) -> Option<String> {
    assets.iter().find(|a| a["name"] == name).and_then(|a| a["browser_download_url"].as_str()).map(str::to_string)
}

// ---------------------------------------------------------------------------------------------- install

/// The state of the install as JSON: {phase: "idle"|"downloading"|"verifying"|"installing"|"restarting"|"failed",
/// done, total, error}.
pub fn progress_json() -> String {
    let p = PROGRESS.lock();
    serde_json::json!({ "phase": p.phase, "done": p.done, "total": p.total, "error": p.error }).to_string()
}

pub fn cancel() {
    CANCEL.store(true, Ordering::SeqCst);
}

/// Downloads and installs the release found by the last check, on a worker thread.
pub fn install() {
    let Some(rel) = RELEASE.lock().clone() else {
        PROGRESS.lock().error = tr!("There is nothing to install.");
        PROGRESS.lock().phase = "failed";
        return;
    };
    if BUSY.swap(true, Ordering::SeqCst) {
        return;
    }
    CANCEL.store(false, Ordering::SeqCst);
    set_progress("downloading", 0, 0);
    std::thread::spawn(move || {
        match run_install(&rel) {
            Ok(()) => {
                set_progress("restarting", 1, 1);
                // the window shows "Restarting" for a moment, then closes the way every other quit does
                std::thread::sleep(Duration::from_millis(600));
                crate::core::core().quit_requested.store(true, Ordering::SeqCst);
            }
            Err(e) => {
                log::warn!("update: {e}");
                let mut p = PROGRESS.lock();
                p.phase = if CANCEL.load(Ordering::SeqCst) { "idle" } else { "failed" };
                p.error = e;
            }
        }
        BUSY.store(false, Ordering::SeqCst);
    });
}

fn official(url: &str) -> bool {
    url.starts_with(OFFICIAL_DOWNLOADS) || std::env::var_os("EASYBOARD_UPDATE_URL").is_some()
}

fn http_text(url: &str) -> Result<String, String> {
    ureq::get(url)
        .set("User-Agent", concat!("EasyBoard/", env!("CARGO_PKG_VERSION")))
        .timeout(Duration::from_secs(20))
        .call()
        .map_err(|e| tr!("could not download %1: %2", url, e))?
        .into_string()
        .map_err(|e| e.to_string())
}

/// Downloads `url` to `dest` and checks it against `want` (a SHA-256 in hex). A file that doesn't match is removed.
fn download(url: &str, dest: &Path, want: &str) -> Result<(), String> {
    let agent = ureq::AgentBuilder::new().timeout_connect(Duration::from_secs(10)).timeout_read(Duration::from_secs(30)).build();
    let resp = agent
        .get(url)
        .set("User-Agent", concat!("EasyBoard/", env!("CARGO_PKG_VERSION")))
        .call()
        .map_err(|e| tr!("could not download the update: %1", e))?;
    let total = resp.header("content-length").and_then(|v| v.parse::<u64>().ok()).unwrap_or(0);
    let mut reader = resp.into_reader();
    let part = PathBuf::from(format!("{}.part", dest.display()));
    let result = (|| {
        let mut out = std::fs::File::create(&part).map_err(|e| tr!("could not write %1: %2", part.display(), e))?;
        let (mut hash, mut done) = (Sha256::new(), 0u64);
        let mut buf = vec![0u8; 64 * 1024];
        loop {
            if CANCEL.load(Ordering::SeqCst) {
                return Err("cancelled".to_string());
            }
            let n = reader.read(&mut buf).map_err(|e| tr!("the download stopped: %1", e))?;
            if n == 0 {
                break;
            }
            out.write_all(&buf[..n]).map_err(|e| tr!("could not write the update: %1", e))?;
            hash.update(&buf[..n]);
            done += n as u64;
            set_progress("downloading", done, total);
        }
        out.sync_all().map_err(|e| e.to_string())?;
        set_progress("verifying", done, done);
        if total > 0 && done != total {
            return Err(tr!("the download is incomplete"));
        }
        let got: String = hash.finalize().iter().map(|b| format!("{b:02x}")).collect();
        if got != want.to_ascii_lowercase() {
            return Err(tr!("the download doesn't match its checksum, so nothing was installed"));
        }
        Ok(())
    })();
    match result {
        Ok(()) => std::fs::rename(&part, dest).map_err(|e| e.to_string()),
        Err(e) => {
            let _ = std::fs::remove_file(&part);
            Err(e)
        }
    }
}

fn staging_dir() -> PathBuf {
    crate::config::scratch_dir().join("update")
}

/// Removes what an earlier update left behind (the downloaded archive or installer). Called once at startup.
pub fn clean_up() {
    let _ = std::fs::remove_dir_all(staging_dir());
}

fn run_install(rel: &Release) -> Result<(), String> {
    if !official(&rel.asset_url) || !official(&rel.sums_url) {
        return Err(tr!("the update isn't on EasyBoard's release page"));
    }
    let sums = http_text(&rel.sums_url)?;
    let want = expected_hash(&sums, &rel.asset_name).ok_or_else(|| tr!("the release has no checksum for this file, so it isn't installed"))?;
    let staging = staging_dir();
    let _ = std::fs::remove_dir_all(&staging);
    std::fs::create_dir_all(&staging).map_err(|e| e.to_string())?;
    match rel.method {
        Method::AppImage => {
            // next to the old file, so that replacing it is one atomic rename on the same disk
            let new = PathBuf::from(format!("{}.new", rel.target.display()));
            download(&rel.asset_url, &new, &want)?;
            set_progress("installing", 0, 0);
            make_executable(&new)?;
            std::fs::rename(&new, &rel.target).map_err(|e| tr!("could not replace the AppImage: %1", e))?;
            relaunch(&rel.target, &[]);
            Ok(())
        }
        Method::Tarball => {
            let archive = staging.join(&rel.asset_name);
            download(&rel.asset_url, &archive, &want)?;
            set_progress("installing", 0, 0);
            install_tarball(&archive, &rel.target)
        }
        Method::Windows => {
            let setup = staging.join(&rel.asset_name);
            download(&rel.asset_url, &setup, &want)?;
            set_progress("installing", 0, 0);
            // the installer closes this program, replaces it and starts it again (/UPDATE=1, see easyboard.iss)
            std::process::Command::new(&setup)
                .args(["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/UPDATE=1"])
                .spawn()
                .map_err(|e| tr!("could not start the installer: %1", e))?;
            Ok(())
        }
        Method::WindowsFiles => {
            let zip = staging.join(&rel.asset_name);
            download(&rel.asset_url, &zip, &want)?;
            set_progress("installing", 0, 0);
            install_windows_files(&zip, &rel.target)
        }
        Method::Mac => {
            let dmg = staging.join(&rel.asset_name);
            download(&rel.asset_url, &dmg, &want)?;
            set_progress("installing", 0, 0);
            install_mac(&dmg, &rel.target)
        }
        Method::Page => Err(tr!("this kind of install can't update itself")),
    }
}

fn make_executable(p: &Path) -> Result<(), String> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(p, std::fs::Permissions::from_mode(0o755)).map_err(|e| e.to_string())?;
    }
    let _ = p;
    Ok(())
}

/// Starts `program` again a moment from now (after this process has quit, since a second EasyBoard would hand
/// its start over to the running one), without the AppImage variables of the old copy.
fn relaunch(program: &Path, cleanup: &[&Path]) {
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        let mut script = String::from("sleep 1; ");
        for (i, _) in cleanup.iter().enumerate() {
            script.push_str(&format!("rm -rf \"${}\" & ", i + 1));
        }
        script.push_str("exec \"$0\"");
        let mut cmd = std::process::Command::new("sh");
        cmd.arg("-c").arg(script).arg(program);
        for c in cleanup {
            cmd.arg(c);
        }
        for v in ["APPIMAGE", "APPDIR", "ARGV0", "OWD"] {
            cmd.env_remove(v);
        }
        cmd.stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
        cmd.process_group(0);
        let _ = cmd.spawn();
    }
    let _ = (program, cleanup);
}

/// Unpacks the tar.gz next to the installed folder and swaps the two.
fn install_tarball(archive: &Path, root: &Path) -> Result<(), String> {
    let parent = root.parent().ok_or_else(|| tr!("no folder to install into"))?;
    let stage = parent.join(format!(".easyboard-update-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&stage);
    std::fs::create_dir_all(&stage).map_err(|e| e.to_string())?;
    let fail = |e: String| {
        let _ = std::fs::remove_dir_all(&stage);
        Err(e)
    };
    let out = std::process::Command::new("tar").arg("-xzf").arg(archive).arg("-C").arg(&stage).output();
    match out {
        Ok(o) if o.status.success() => {}
        Ok(o) => return fail(tr!("could not unpack the update: %1", String::from_utf8_lossy(&o.stderr).trim())),
        Err(e) => return fail(tr!("could not run tar: %1", e)),
    }
    let new = std::fs::read_dir(&stage)
        .map_err(|e| e.to_string())?
        .flatten()
        .map(|e| e.path())
        .find(|p| p.join("bin/easyboard").is_file());
    let Some(new) = new else { return fail(tr!("the update has an unexpected layout")) };
    let old = parent.join(format!(
        "{}.old-{}",
        root.file_name().and_then(|n| n.to_str()).unwrap_or("easyboard"),
        std::process::id()
    ));
    std::fs::rename(root, &old).map_err(|e| tr!("could not replace %1: %2", root.display(), e))?;
    if let Err(e) = std::fs::rename(&new, root) {
        let _ = std::fs::rename(&old, root);
        return fail(tr!("could not put the update in place: %1", e));
    }
    relaunch(&root.join("bin/easyboard"), &[&old, &stage]);
    Ok(())
}

/// True for a folder in Program Files (the places an all-users install goes to).
fn in_program_files(dir: &Path) -> bool {
    let lower = |p: &Path| p.to_string_lossy().to_lowercase().replace('/', "\\");
    let dir = lower(dir);
    ["ProgramFiles", "ProgramFiles(x86)", "ProgramW6432"].iter().filter_map(|v| std::env::var(v).ok()).any(|root| {
        let root = lower(Path::new(&root)).trim_end_matches('\\').to_string();
        !root.is_empty() && dir.starts_with(&format!("{root}\\"))
    })
}

/// Unpacks a zip into `dest`, keeping only safe relative paths (no `..`, no drive letters).
fn unzip_to(zip_path: &Path, dest: &Path) -> Result<(), String> {
    let mut zip = zip::ZipArchive::new(std::fs::File::open(zip_path).map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
    for i in 0..zip.len() {
        let mut f = zip.by_index(i).map_err(|e| e.to_string())?;
        let name = f.name().replace('\\', "/");
        let parts: Vec<&str> = name.split('/').filter(|p| !p.is_empty() && *p != ".").collect();
        if parts.is_empty() || parts.iter().any(|p| *p == ".." || p.contains(':')) {
            continue;
        }
        let out = parts.iter().fold(dest.to_path_buf(), |p, c| p.join(c));
        if f.is_dir() || name.ends_with('/') {
            std::fs::create_dir_all(&out).map_err(|e| e.to_string())?;
        } else {
            if let Some(p) = out.parent() {
                std::fs::create_dir_all(p).map_err(|e| e.to_string())?;
            }
            let mut file = std::fs::File::create(&out).map_err(|e| format!("{}: {e}", out.display()))?;
            std::io::copy(&mut f, &mut file).map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

/// The script that finishes a files update: waits until this program has quit, copies the new files over the old
/// ones, starts EasyBoard again and removes the unpacked update.
fn windows_update_script(pid: u32, new: &Path, app: &Path) -> String {
    format!(
        "@echo off\r\n\
         set \"NEW={new}\"\r\n\
         set \"APP={app}\"\r\n\
         set /a n=0\r\n\
         :wait\r\n\
         set /a n+=1\r\n\
         if %n% gtr 120 goto copy\r\n\
         tasklist /FI \"PID eq {pid}\" /NH 2>nul | find \"{pid}\" >nul\r\n\
         if not errorlevel 1 (\r\n\
           ping -n 2 127.0.0.1 >nul\r\n\
           goto wait\r\n\
         )\r\n\
         :copy\r\n\
         robocopy \"%NEW%\" \"%APP%\" /E /IS /IT /R:10 /W:1 /NFL /NDL /NJH /NJS /NP >nul\r\n\
         start \"\" \"%APP%\\easyboard.exe\"\r\n\
         rd /s /q \"%NEW%\"\r\n",
        new = new.display(),
        app = app.display(),
        pid = pid
    )
}

/// Unpacks the update next to the files it replaces (the folder is writable, that is the point) and starts a script that
/// swaps the files in once this program has quit, then starts it again.
fn install_windows_files(zip: &Path, app: &Path) -> Result<(), String> {
    let stage = app.join(format!(".easyboard-update-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&stage);
    std::fs::create_dir_all(&stage).map_err(|e| tr!("could not make a folder for the update: %1", e))?;
    let fail = |e: String| {
        let _ = std::fs::remove_dir_all(&stage);
        Err(e)
    };
    if let Err(e) = unzip_to(zip, &stage) {
        return fail(tr!("could not unpack the update: %1", e));
    }
    if !stage.join("easyboard.exe").is_file() {
        return fail(tr!("the update has an unexpected layout"));
    }
    let script = crate::config::scratch_dir().join("update.cmd");
    let _ = std::fs::create_dir_all(crate::config::scratch_dir());
    if let Err(e) = std::fs::write(&script, windows_update_script(std::process::id(), &stage, app)) {
        return fail(tr!("could not write the update script: %1", e));
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // no console window, and it must outlive this program: CREATE_NO_WINDOW | DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP
        let started = std::process::Command::new("cmd")
            .raw_arg(format!("/C \"\"{}\"\"", script.display()))
            .creation_flags(0x0800_0000 | 0x0000_0008 | 0x0000_0200)
            .spawn();
        match started {
            Ok(_) => Ok(()),
            Err(e) => fail(tr!("could not start the update script: %1", e)),
        }
    }
    #[cfg(not(windows))]
    {
        let _ = &script;
        fail(tr!("this kind of update only exists on Windows"))
    }
}

/// Copies the new app out of the .dmg next to the old one; a helper swaps them once this process has quit.
fn install_mac(dmg: &Path, app: &Path) -> Result<(), String> {
    let run = |cmd: &str, args: &[&std::ffi::OsStr]| -> Result<(), String> {
        let o = std::process::Command::new(cmd).args(args).output().map_err(|e| tr!("could not run %1: %2", cmd, e))?;
        if o.status.success() { Ok(()) } else { Err(format!("{cmd}: {}", String::from_utf8_lossy(&o.stderr).trim())) }
    };
    let mount = crate::config::scratch_dir().join("update-mount");
    let _ = std::fs::create_dir_all(&mount);
    run("hdiutil", &["attach".as_ref(), "-nobrowse".as_ref(), "-readonly".as_ref(), "-mountpoint".as_ref(), mount.as_os_str(), dmg.as_os_str()])?;
    let new = PathBuf::from(format!("{}.new", app.display()));
    let _ = std::fs::remove_dir_all(&new);
    let copied = run("ditto", &[mount.join("EasyBoard.app").as_os_str(), new.as_os_str()]);
    let _ = run("hdiutil", &["detach".as_ref(), "-force".as_ref(), mount.as_os_str()]);
    copied?;
    let script = r#"
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        rm -rf "$2.old"
        if mv "$2" "$2.old" && mv "$3" "$2"; then rm -rf "$2.old"; else mv "$2.old" "$2"; fi
        xattr -dr com.apple.quarantine "$2" 2>/dev/null
        open "$2"
    "#;
    std::process::Command::new("sh")
        .arg("-c")
        .arg(script)
        .arg("easyboard-update")
        .arg(std::process::id().to_string())
        .arg(app)
        .arg(&new)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
        .map_err(|e| tr!("could not start the update helper: %1", e))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader};
    use std::net::TcpListener;

    #[test]
    fn a_files_update_is_unpacked_safely_and_scripted() {
        use std::io::Write;
        let dir = std::env::temp_dir().join(format!("eb-upd-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let zip_path = dir.join("u.zip");
        let mut zip = zip::ZipWriter::new(std::fs::File::create(&zip_path).unwrap());
        let o = zip::write::SimpleFileOptions::default();
        zip.start_file("easyboard.exe", o).unwrap();
        zip.write_all(b"exe").unwrap();
        zip.start_file("plugins\\\\a.dll", o).unwrap();
        zip.write_all(b"dll").unwrap();
        zip.start_file("../evil.txt", o).unwrap();
        zip.write_all(b"x").unwrap();
        zip.start_file("C:/evil2.txt", o).unwrap();
        zip.write_all(b"x").unwrap();
        zip.finish().unwrap();
        let out = dir.join("out");
        unzip_to(&zip_path, &out).unwrap();
        assert_eq!(std::fs::read(out.join("easyboard.exe")).unwrap(), b"exe");
        assert_eq!(std::fs::read(out.join("plugins").join("a.dll")).unwrap(), b"dll");
        assert!(!dir.join("evil.txt").exists() && !out.join("evil2.txt").exists());
        let script = windows_update_script(4242, Path::new("C:\\Program Files\\EasyBoard\\.up"), Path::new("C:\\Program Files\\EasyBoard"));
        assert!(script.contains("PID eq 4242") && script.contains("set \"APP=C:\\Program Files\\EasyBoard\"") && script.contains("robocopy") && script.contains("\r\n"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn program_files_folders_are_recognized() {
        std::env::set_var("ProgramFiles", "C:\\Program Files");
        assert!(in_program_files(Path::new("C:\\Program Files\\EasyBoard")));
        assert!(in_program_files(Path::new("c:/program files/EasyBoard")));
        assert!(!in_program_files(Path::new("C:\\Program Files Evil\\EasyBoard")));
        assert!(!in_program_files(Path::new("C:\\Users\\me\\AppData\\Local\\Programs\\EasyBoard")));
    }

    #[test]
    fn versions_compare() {
        assert!(newer("0.4.0", "0.3.2"));
        assert!(newer("0.4.0", "0.4.0-rc"));
        assert!(!newer("0.4.0-rc", "0.4.0"));
        assert!(!newer("0.3.2", "0.3.2"));
        assert!(newer("0.10.0", "0.9.9"));
    }

    #[test]
    fn checksums_are_found_by_file_name() {
        let h = "a".repeat(64);
        let sums = format!("{h}  EasyBoard-0.4.0-x86_64.AppImage\n{}  *other.dmg\n", "B".repeat(64));
        assert_eq!(expected_hash(&sums, "EasyBoard-0.4.0-x86_64.AppImage"), Some(h));
        assert_eq!(expected_hash(&sums, "other.dmg"), Some("b".repeat(64)));
        assert_eq!(expected_hash(&sums, "missing"), None);
        assert_eq!(expected_hash("short  file", "file"), None);
    }

    #[test]
    fn the_right_file_is_picked_for_each_kind_of_install() {
        let names = ["EasyBoard-0.4.0-x86_64.AppImage", "EasyBoard-0.4.0-x86_64.AppImage.zsync", "EasyBoard-0.4.0-linux-x86_64.tar.gz", "EasyBoard-0.4.0-setup.exe", "EasyBoard-0.4.0-macOS-universal.dmg", "easyboard_0.4.0_amd64.deb"];
        let assets: Vec<_> = names.iter().map(|n| serde_json::json!({ "name": n, "browser_download_url": format!("https://x/{n}") })).collect();
        let pick = |m| pick_asset(&assets, m).map(|a| a.0);
        assert_eq!(pick(Method::AppImage).as_deref(), Some("EasyBoard-0.4.0-x86_64.AppImage"));
        assert_eq!(pick(Method::Tarball).as_deref(), Some("EasyBoard-0.4.0-linux-x86_64.tar.gz"));
        assert_eq!(pick(Method::Windows).as_deref(), Some("EasyBoard-0.4.0-setup.exe"));
        assert_eq!(pick(Method::WindowsFiles), None, "no zip in the release");
        assert_eq!(pick(Method::Mac).as_deref(), Some("EasyBoard-0.4.0-macOS-universal.dmg"));
        assert_eq!(pick(Method::Page), None);
    }

    /// Serves `body` once on a local port.
    fn serve(body: Vec<u8>) -> String {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for s in l.incoming().take(3) {
                let mut s = s.unwrap();
                let mut r = BufReader::new(s.try_clone().unwrap());
                let mut line = String::new();
                while r.read_line(&mut line).map(|n| n > 2).unwrap_or(false) {
                    line.clear();
                }
                let _ = write!(s, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
                let _ = s.write_all(&body);
            }
        });
        format!("http://127.0.0.1:{port}/file")
    }

    #[test]
    fn a_download_is_kept_only_when_its_checksum_matches() {
        let body = vec![7u8; 300_000];
        let good: String = Sha256::digest(&body).iter().map(|b| format!("{b:02x}")).collect();
        let url = serve(body.clone());
        let dir = std::env::temp_dir().join(format!("eb-update-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let dest = dir.join("a.bin");
        CANCEL.store(false, Ordering::SeqCst);
        download(&url, &dest, &good).unwrap();
        assert_eq!(std::fs::read(&dest).unwrap(), body);
        let bad = dir.join("b.bin");
        let err = download(&url, &bad, &"0".repeat(64)).unwrap_err();
        assert!(err.contains("checksum"), "{err}");
        assert!(!bad.exists() && !dir.join("b.bin.part").exists());
        let _ = std::fs::remove_dir_all(dir);
    }
}
