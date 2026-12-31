//! Crash reports. A Rust panic, a fatal signal (Qt/C++ crashes too) or a frozen window (the main thread silent for 5
//! seconds) writes a report into <data folder>/crash-reports and ends the process; the next start shows it in a window.
//! Nothing is sent anywhere. The report has the version, system, language, theme, number of sounds, a backtrace and the
//! last log lines. The signal handler only uses what is safe there (open/write and a header made beforehand).

use std::collections::VecDeque;
use std::ffi::c_void;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicPtr, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

const KEEP: usize = 5;
const HANG_MS: u64 = 5000;
const LOG_LINES: usize = 100;

static START: OnceLock<Instant> = OnceLock::new();
static INFO: Mutex<Vec<(String, String)>> = Mutex::new(Vec::new());
static LOG: Mutex<VecDeque<String>> = Mutex::new(VecDeque::new());
/// The header (everything known about the system), kept as bytes that the signal handler can read without locking.
static HEADER: AtomicPtr<Vec<u8>> = AtomicPtr::new(std::ptr::null_mut());
static LAST_PANIC: AtomicPtr<Vec<u8>> = AtomicPtr::new(std::ptr::null_mut());
static REPORTED: AtomicBool = AtomicBool::new(false);
static LAST_BEAT: AtomicU64 = AtomicU64::new(0);
static BEATING: AtomicBool = AtomicBool::new(false);
/// Set by main once the program has started: only then are the settings read for the report.
pub static READY: AtomicBool = AtomicBool::new(false);
static PATHS: OnceLock<(std::ffi::CString, std::ffi::CString, std::ffi::CString)> = OnceLock::new();

pub fn dir() -> PathBuf {
    crate::config::data_dir().join("crash-reports")
}

fn ms() -> u64 {
    START.get().map_or(0, |s| s.elapsed().as_millis() as u64)
}

// ---------------------------------------------------------------- what the report says about the system

/// `text` with the user's home folder written as "~".
fn scrub(text: &str) -> String {
    let home = std::env::var("HOME").or_else(|_| std::env::var("USERPROFILE")).unwrap_or_default();
    if home.len() > 3 {
        text.replace(&home, "~")
    } else {
        text.to_string()
    }
}

/// A line of the log without paths (they can name a sound): a path, and the words after it up to the file name (the name
/// can have spaces), become "<path>".
fn scrub_line(line: &str) -> String {
    let mut out = Vec::new();
    let mut in_path = false;
    for w in line.split(' ') {
        let path = (w.contains('/') || w.contains('\\')) && !w.starts_with("qrc:") && !w.starts_with("http");
        if path || in_path {
            if out.last() != Some(&"<path>") {
                out.push("<path>");
            }
            // the last part of a path without a dot goes on in the next word
            in_path = !w.rsplit(['/', '\\']).next().unwrap_or("").contains('.') && (path || in_path);
        } else {
            out.push(w);
        }
    }
    out.join(" ")
}

fn system_name() -> String {
    let os = std::fs::read_to_string("/etc/os-release")
        .ok()
        .and_then(|t| t.lines().find_map(|l| l.strip_prefix("PRETTY_NAME=").map(|v| v.trim_matches('"').to_string())))
        .unwrap_or_else(|| std::env::consts::OS.to_string());
    let kernel = std::fs::read_to_string("/proc/sys/kernel/osrelease").map(|k| format!(", Linux {}", k.trim())).unwrap_or_default();
    format!("{os}{kernel} ({})", std::env::consts::ARCH)
}

fn install_kind() -> &'static str {
    let exe = std::env::current_exe().unwrap_or_default();
    let exe = exe.to_string_lossy();
    if std::env::var_os("APPIMAGE").is_some() {
        "AppImage"
    } else if cfg!(windows) || cfg!(target_os = "macos") {
        std::env::consts::OS
    } else if exe.starts_with("/usr/") {
        "package"
    } else if exe.contains("/.cargo/") {
        "cargo"
    } else {
        "other"
    }
}

fn header_text() -> String {
    let desktop = std::env::var("XDG_CURRENT_DESKTOP").unwrap_or_default();
    let session = std::env::var("XDG_SESSION_TYPE").unwrap_or_default();
    let mut s = format!(
        "EasyBoard:  {} (build {}), {}\nSystem:     {}\nDesktop:    {} {}\n",
        env!("CARGO_PKG_VERSION"),
        option_env!("EASYBOARD_BUILD").unwrap_or("?"),
        install_kind(),
        system_name(),
        if desktop.is_empty() { "?" } else { &desktop },
        session
    );
    for (k, v) in INFO.lock().unwrap().iter() {
        s.push_str(&format!("{:<12}{v}\n", format!("{k}:")));
    }
    scrub(&s)
}

/// Something to show in the header (language, theme, the number of sounds ...).
pub fn set(key: &str, value: &str) {
    {
        let mut info = INFO.lock().unwrap();
        match info.iter_mut().find(|(k, _)| k == key) {
            Some(e) if e.1 == value => return,
            Some(e) => e.1 = value.to_string(),
            None => info.push((key.to_string(), value.to_string())),
        }
    }
    // (the old one is not freed: the signal handler may be reading it, and this happens a handful of times)
    HEADER.store(Box::into_raw(Box::new(header_text().into_bytes())), Ordering::SeqCst);
}

// ---------------------------------------------------------------- the log

pub fn log_line(line: &str) {
    if let Ok(mut log) = LOG.lock() {
        if log.len() >= LOG_LINES {
            log.pop_front();
        }
        log.push_back(scrub_line(line));
    }
}

struct Tee(env_logger::Logger);

impl log::Log for Tee {
    fn enabled(&self, m: &log::Metadata) -> bool {
        m.level() <= log::Level::Info || self.0.enabled(m)
    }
    fn log(&self, r: &log::Record) {
        if r.level() <= log::Level::Info {
            log_line(&format!("[{} {}] {}", r.level(), r.target(), r.args()));
        }
        if self.0.matches(r) {
            self.0.log(r);
        }
    }
    fn flush(&self) {
        self.0.flush();
    }
}

/// The program's logger (RUST_LOG as before): it also keeps the last lines for a crash report.
pub fn init_logging() {
    let inner = env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("warn")).build();
    let max = inner.filter().max(log::LevelFilter::Info);
    if log::set_boxed_logger(Box::new(Tee(inner))).is_ok() {
        log::set_max_level(max);
    }
}

// ---------------------------------------------------------------- writing the report

/// "YYYY-MM-DD HH:MM:SS" for a time in seconds since 1970 (UTC), without allocating.
fn utc(secs: u64) -> [u8; 19] {
    let (days, rest) = ((secs / 86400) as i64, secs % 86400);
    let z = days + 719468;
    let era = z.div_euclid(146097);
    let doe = z.rem_euclid(146097);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    let mut b = *b"0000-00-00 00:00:00";
    let mut put = |at: usize, len: usize, mut v: u64| {
        for i in (0..len).rev() {
            b[at + i] = b'0' + (v % 10) as u8;
            v /= 10;
        }
    };
    put(0, 4, year as u64);
    put(5, 2, month as u64);
    put(8, 2, day as u64);
    put(11, 2, rest / 3600);
    put(14, 2, rest % 3600 / 60);
    put(17, 2, rest % 60);
    b
}

fn now_secs() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

/// The whole report, to `out`. `frames` (the stack as addresses) are written through `fd` when there is one.
fn emit(out: &mut dyn Write, kind: &str, detail: &[u8], frames: &[*mut c_void], fd: i32) {
    let _ = write!(out, "EasyBoard crash report\n======================\n\nKind:       {kind}\nTime:       ");
    let _ = out.write_all(&utc(now_secs()));
    let _ = write!(out, " UTC\nUptime:     {} s\n", ms() / 1000);
    let header = HEADER.load(Ordering::SeqCst);
    if !header.is_null() {
        let _ = out.write_all(unsafe { &*header });
    }
    let _ = write!(out, "\n--- Details ---\n");
    let _ = out.write_all(detail);
    if !detail.ends_with(b"\n") {
        let _ = out.write_all(b"\n");
    }
    let last = LAST_PANIC.load(Ordering::SeqCst);
    if !last.is_null() && !detail.starts_with(b"thread") {
        let _ = write!(out, "\nLast panic:\n");
        let _ = out.write_all(unsafe { &*last });
    }
    if !frames.is_empty() {
        let _ = write!(out, "\n--- Stack (module+offset: use the symbols of this build) ---\n");
        let _ = out.flush();
        backtrace_fd(frames, fd);
    }
    let _ = write!(out, "\n--- Last log lines ---\n");
    if let Ok(log) = LOG.try_lock() {
        for l in log.iter() {
            let _ = writeln!(out, "{l}");
        }
    }
    let _ = out.flush();
}

#[cfg(all(unix, any(all(target_os = "linux", target_env = "gnu"), target_os = "macos")))]
fn backtrace_fd(frames: &[*mut c_void], fd: i32) {
    if fd >= 0 {
        unsafe { libc::backtrace_symbols_fd(frames.as_ptr(), frames.len() as i32, fd) };
    }
}
#[cfg(not(all(unix, any(all(target_os = "linux", target_env = "gnu"), target_os = "macos"))))]
fn backtrace_fd(_: &[*mut c_void], _: i32) {}

#[cfg(unix)]
struct Fd(i32);
#[cfg(unix)]
impl Write for Fd {
    fn write(&mut self, b: &[u8]) -> std::io::Result<usize> {
        let n = unsafe { libc::write(self.0, b.as_ptr().cast(), b.len()) };
        if n < 0 { Err(std::io::Error::last_os_error()) } else { Ok(n as usize) }
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// Writes the report and the note that it waits to be shown (`ui`: it happened on the thread of the window). Only the first report of a run is written.
/// Safe to call from a signal handler (on unix).
fn report(kind: &str, detail: &[u8], frames: &[*mut c_void], ui: bool) {
    if REPORTED.swap(true, Ordering::SeqCst) {
        return;
    }
    let Some((file, marker, folder)) = PATHS.get() else { return };
    #[cfg(unix)]
    unsafe {
        let _ = libc::mkdir(folder.as_ptr(), 0o755);
        let fd = libc::open(file.as_ptr(), libc::O_WRONLY | libc::O_CREAT | libc::O_TRUNC, 0o644);
        if fd >= 0 {
            emit(&mut Fd(fd), kind, detail, frames, fd);
            libc::close(fd);
            let m = libc::open(marker.as_ptr(), libc::O_WRONLY | libc::O_CREAT | libc::O_TRUNC, 0o644);
            if m >= 0 {
                let mut m = Fd(m);
                let name = file.to_bytes();
                let _ = m.write_all(name.rsplit(|c| *c == b'/').next().unwrap_or(name));
                let _ = write!(m, "\n{kind}\n{}\n", if ui { "ui" } else { "-" });
                libc::close(m.0);
            }
        }
    }
    #[cfg(not(unix))]
    {
        let _ = (marker, folder);
        let path = PathBuf::from(file.to_string_lossy().to_string());
        if let Ok(mut f) = std::fs::File::create(&path) {
            emit(&mut f, kind, detail, frames, -1);
            let name = path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
            let _ = std::fs::write(path.with_file_name("pending"), format!("{name}\n{kind}\n{}\n", if ui { "ui" } else { "-" }));
        }
    }
}

// ---------------------------------------------------------------- finding them again

/// The newest report that has not been shown yet: (kind, text).
pub fn pending() -> Option<(String, String)> {
    pending_in(&dir())
}

fn pending_in(dir: &Path) -> Option<(String, String)> {
    let marker = std::fs::read_to_string(dir.join("pending")).ok()?;
    let mut lines = marker.lines();
    let name = lines.next()?;
    let kind = lines.next().unwrap_or("crash").to_string();
    let path = dir.join(name);
    let raw = std::fs::read_to_string(&path).ok()?;
    // the stack of a signal has the program's path in it: the home folder is taken out of the saved file too
    let text = scrub(&raw);
    if text != raw {
        let _ = std::fs::write(&path, &text);
    }
    Some((kind, text))
}

/// The last run ended on the thread of the window (a crash in the UI, or a freeze) and it is not dealt with yet: the theme is
/// the first suspect. Call `theme_reverted` after going back to the default.
pub fn ui_crash_pending() -> bool {
    std::fs::read_to_string(dir().join("pending")).is_ok_and(|m| ui_crash_in(&m))
}

fn ui_crash_in(marker: &str) -> bool {
    let lines: Vec<_> = marker.lines().collect();
    lines.get(2) == Some(&"ui") && lines.len() < 4
}

/// Notes in the waiting report which theme was put away, for the window that shows the report.
pub fn theme_reverted(theme: &str) {
    if let Ok(mut f) = std::fs::OpenOptions::new().append(true).open(dir().join("pending")) {
        let _ = writeln!(f, "{theme}");
    }
}

/// The theme that was put away because of the waiting report ("" = none).
pub fn reverted_theme() -> String {
    std::fs::read_to_string(dir().join("pending")).ok().and_then(|m| m.lines().nth(3).map(String::from)).unwrap_or_default()
}

/// The report was shown: it is not offered again.
pub fn dismiss() {
    let _ = std::fs::remove_file(dir().join("pending"));
}

fn prune(dir: &Path) {
    let mut files: Vec<_> = std::fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|e| e == "txt")).collect();
    files.sort();
    for old in files.iter().rev().skip(KEEP) {
        let _ = std::fs::remove_file(old);
    }
}

// ---------------------------------------------------------------- catching a crash

/// The first thread of the program: it reads the heartbeat and is the one that can freeze.
#[cfg(unix)]
static MAIN_THREAD: OnceLock<libc::pthread_t> = OnceLock::new();
#[cfg(unix)]
static mut MAIN_FRAMES: [*mut c_void; 64] = [std::ptr::null_mut(); 64];
#[cfg(unix)]
static MAIN_FRAMES_N: AtomicU64 = AtomicU64::new(0);

#[cfg(all(unix, any(all(target_os = "linux", target_env = "gnu"), target_os = "macos")))]
fn stack(into: *mut *mut c_void, cap: i32) -> i32 {
    unsafe { libc::backtrace(into, cap) }
}
#[cfg(not(all(unix, any(all(target_os = "linux", target_env = "gnu"), target_os = "macos"))))]
fn stack(_: *mut *mut c_void, _: i32) -> i32 {
    0
}

#[cfg(unix)]
extern "C" fn on_signal(sig: libc::c_int) {
    let detail = match sig {
        libc::SIGSEGV => "fatal signal SIGSEGV (invalid memory access)",
        libc::SIGABRT => "fatal signal SIGABRT (abort)",
        libc::SIGBUS => "fatal signal SIGBUS (bus error)",
        libc::SIGILL => "fatal signal SIGILL (illegal instruction)",
        _ => "fatal signal SIGFPE (arithmetic error)",
    };
    let mut frames = [std::ptr::null_mut(); 64];
    let n = stack(frames.as_mut_ptr(), 64).max(0) as usize;
    report("crash", detail.as_bytes(), &frames[..n], unsafe { libc::pthread_equal(libc::pthread_self(), *MAIN_THREAD.get().unwrap_or(&0)) } != 0);
    unsafe {
        libc::signal(sig, libc::SIG_DFL);
        libc::raise(sig);
    }
}

/// SIGUSR2 on the frozen thread: it writes down where it is.
#[cfg(unix)]
extern "C" fn on_ask_stack(_: libc::c_int) {
    let n = stack(std::ptr::addr_of_mut!(MAIN_FRAMES).cast(), 64);
    MAIN_FRAMES_N.store(n.max(0) as u64 + 1, Ordering::SeqCst);
}

#[cfg(unix)]
fn install_signals() {
    unsafe {
        // a stack overflow has no stack left to run the handler on
        let alt = libc::mmap(std::ptr::null_mut(), 1 << 16, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_PRIVATE | libc::MAP_ANON, -1, 0);
        if alt != libc::MAP_FAILED {
            let ss = libc::stack_t { ss_sp: alt, ss_flags: 0, ss_size: 1 << 16 };
            libc::sigaltstack(&ss, std::ptr::null_mut());
        }
        for sig in [libc::SIGSEGV, libc::SIGABRT, libc::SIGBUS, libc::SIGILL, libc::SIGFPE] {
            let mut sa: libc::sigaction = std::mem::zeroed();
            sa.sa_sigaction = on_signal as *const () as usize;
            sa.sa_flags = libc::SA_ONSTACK | libc::SA_NODEFER;
            libc::sigemptyset(&mut sa.sa_mask);
            libc::sigaction(sig, &sa, std::ptr::null_mut());
        }
        let mut sa: libc::sigaction = std::mem::zeroed();
        sa.sa_sigaction = on_ask_stack as *const () as usize;
        libc::sigemptyset(&mut sa.sa_mask);
        libc::sigaction(libc::SIGUSR2, &sa, std::ptr::null_mut());
        let _ = MAIN_THREAD.set(libc::pthread_self());
    }
}

#[cfg(windows)]
mod win {
    extern "system" {
        pub fn SetUnhandledExceptionFilter(f: Option<unsafe extern "system" fn(*const *const u32) -> i32>) -> *const ();
        pub fn TerminateProcess(process: isize, code: u32) -> i32;
        pub fn GetCurrentProcess() -> isize;
    }
    pub unsafe extern "system" fn filter(info: *const *const u32) -> i32 {
        let code = **info;
        let bt = std::backtrace::Backtrace::force_capture().to_string();
        super::report("crash", format!("unhandled exception 0x{code:08x}\n{bt}").as_bytes(), &[], std::thread::current().name() == Some("main"));
        0
    }
}

fn install_panic_hook() {
    let previous = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        previous(info);
        let thread = std::thread::current();
        let name = thread.name().unwrap_or("?");
        let text = format!("thread '{name}' panicked at {}:\n{}\n{}", info.location().map_or("?".into(), |l| l.to_string()), info.payload().downcast_ref::<&str>().map(|s| s.to_string()).or_else(|| info.payload().downcast_ref::<String>().cloned()).unwrap_or_default(), std::backtrace::Backtrace::force_capture());
        let text = scrub(&text);
        LAST_PANIC.store(Box::into_raw(Box::new(text.clone().into_bytes())), Ordering::SeqCst);
        // a panic on the main thread ends the program; on another thread it only ends that thread's work, and a crash that
        // follows (a panic can't cross into Qt: that aborts) carries the text along as the "last panic"
        if name == "main" {
            report("panic", text.as_bytes(), &[], true);
        }
    }));
}

/// Called every half second by a timer of the main thread (cpp/shim.cpp): the window is alive.
#[no_mangle]
pub extern "C" fn easyboard_heartbeat() {
    LAST_BEAT.store(ms(), Ordering::SeqCst);
    BEATING.store(true, Ordering::SeqCst);
    // now and then: what the report says about the settings
    static COUNT: AtomicU64 = AtomicU64::new(0);
    if COUNT.fetch_add(1, Ordering::Relaxed) % 5 == 0 && READY.load(Ordering::SeqCst) {
        if let Some(cfg) = crate::core::core().cfg.try_lock() {
            set("Language", crate::i18n::current());
            set("Theme", if cfg.theme.is_empty() { "(default)" } else { &cfg.theme });
            set("Sounds", &cfg.sounds.len().to_string());
        }
    }
}

/// Qt's messages (cpp/shim.cpp).
#[no_mangle]
pub extern "C" fn easyboard_log_line(line: *const std::ffi::c_char) {
    if !line.is_null() {
        log_line(&unsafe { std::ffi::CStr::from_ptr(line) }.to_string_lossy());
    }
}

/// EASYBOARD_CRASH_TEST=panic: a panic that has nowhere to go (it can't cross into Qt), like a bug in a Qt callback.
#[no_mangle]
pub extern "C" fn easyboard_crash_test_panic() {
    panic!("crash report test");
}

/// Ends the process on the spot (a frozen one can't be asked to quit).
fn end_process() -> ! {
    #[cfg(windows)]
    unsafe {
        win::TerminateProcess(win::GetCurrentProcess(), 1);
    }
    #[cfg(unix)]
    unsafe {
        libc::_exit(134)
    }
    #[allow(unreachable_code)]
    std::process::exit(134)
}

fn watch() {
    let mut last_tick = ms();
    let mut worst = 0;
    loop {
        std::thread::sleep(std::time::Duration::from_millis(250));
        let now = ms();
        // woken much later than asked: the whole process was paused (Ctrl+Z, a debugger ...), which is not a freeze
        let paused = now.saturating_sub(last_tick) > 1500;
        last_tick = now;
        if paused {
            LAST_BEAT.store(now, Ordering::SeqCst);
            continue;
        }
        if !BEATING.load(Ordering::SeqCst) || REPORTED.load(Ordering::SeqCst) {
            continue;
        }
        let silent = now.saturating_sub(LAST_BEAT.load(Ordering::SeqCst));
        if silent > 1500 && silent > worst {
            worst = silent;
            log::info!("the window was silent for {silent} ms");
        }
        if silent < HANG_MS {
            continue;
        }
        let detail = format!("the window did not answer for {} seconds", silent / 1000);
        #[cfg(unix)]
        {
            // ask the frozen thread where it is
            MAIN_FRAMES_N.store(0, Ordering::SeqCst);
            if let Some(main) = MAIN_THREAD.get() {
                unsafe { libc::pthread_kill(*main, libc::SIGUSR2) };
            }
            for _ in 0..20 {
                if MAIN_FRAMES_N.load(Ordering::SeqCst) > 0 {
                    break;
                }
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            let n = (MAIN_FRAMES_N.load(Ordering::SeqCst).saturating_sub(1) as usize).min(64);
            let frames: Vec<*mut c_void> = (0..n).map(|i| unsafe { MAIN_FRAMES[i] }).collect();
            report("hang", detail.as_bytes(), &frames, true);
        }
        #[cfg(not(unix))]
        report("hang", detail.as_bytes(), &[], true);
        end_process();
    }
}

/// Starts catching crashes and freezes. Call once, early, on the main thread.
pub fn install() {
    START.get_or_init(Instant::now);
    let dir = dir();
    let _ = std::fs::create_dir_all(&dir);
    prune(&dir);
    let stamp = String::from_utf8_lossy(&utc(now_secs())).replace([' ', ':'], "-");
    let cpath = |p: PathBuf| std::ffi::CString::new(p.to_string_lossy().as_bytes()).unwrap_or_default();
    let _ = PATHS.set((cpath(dir.join(format!("crash-{stamp}.txt"))), cpath(dir.join("pending")), cpath(dir.clone())));
    set("Started", &String::from_utf8_lossy(&utc(now_secs())));
    install_panic_hook();
    #[cfg(unix)]
    install_signals();
    #[cfg(windows)]
    unsafe {
        win::SetUnhandledExceptionFilter(Some(win::filter));
    }
    let _ = std::thread::Builder::new().name("crash-watchdog".into()).spawn(watch);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("easyboard-crash-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn the_time_is_written_as_utc() {
        assert_eq!(&utc(0), b"1970-01-01 00:00:00");
        assert_eq!(&utc(1_767_225_599), b"2025-12-31 23:59:59");
        assert_eq!(&utc(1_709_210_096), b"2024-02-29 12:34:56");
    }

    #[test]
    fn the_home_folder_and_paths_in_the_log_are_left_out() {
        let home = std::env::var("HOME").unwrap();
        assert_eq!(scrub(&format!("{home}/x/easyboard")), "~/x/easyboard");
        assert_eq!(scrub_line("could not decode /home/a/Music/Funny Cat.mp3 now"), "could not decode <path> now");
        assert_eq!(scrub_line("qrc:/qt/qml/EasyBoard/qml/A.qml:3: warning"), "qrc:/qt/qml/EasyBoard/qml/A.qml:3: warning");
    }

    #[test]
    fn a_report_has_the_kind_the_system_the_details_and_the_log() {
        set("Sounds", "42");
        log_line("[WARN x] something happened");
        let mut out = Vec::new();
        emit(&mut out, "hang", b"the window did not answer for 5 seconds", &[], -1);
        let text = String::from_utf8(out).unwrap();
        for part in ["Kind:       hang", "EasyBoard:  ", "System:     ", "Sounds:     42", "the window did not answer", "[WARN x] something happened"] {
            assert!(text.contains(part), "{part}\n{text}");
        }
    }

    #[test]
    fn a_crash_on_the_window_thread_is_dealt_with_once() {
        assert!(ui_crash_in("crash-1.txt\nhang\nui\n"));
        assert!(!ui_crash_in("crash-1.txt\ncrash\n-\n"));
        assert!(!ui_crash_in("crash-1.txt\ncrash\n"));
        assert!(!ui_crash_in("crash-1.txt\nhang\nui\nlight-glass\n"));
    }

    #[test]
    fn the_newest_report_waits_until_it_is_dismissed_and_only_five_are_kept() {
        let d = temp("pending");
        for i in 0..8 {
            std::fs::write(d.join(format!("crash-2026-01-0{i}.txt")), "x").unwrap();
        }
        prune(&d);
        assert_eq!(std::fs::read_dir(&d).unwrap().count(), KEEP);
        assert!(d.join("crash-2026-01-07.txt").exists() && !d.join("crash-2026-01-00.txt").exists());
        assert!(pending_in(&d).is_none());
        std::fs::write(d.join("crash-2026-01-07.txt"), "report").unwrap();
        std::fs::write(d.join("pending"), "crash-2026-01-07.txt\nhang\n").unwrap();
        assert_eq!(pending_in(&d), Some(("hang".to_string(), "report".to_string())));
        let _ = std::fs::remove_dir_all(&d);
    }
}
