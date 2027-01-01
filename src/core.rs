//! Application core: config + mixer + audio outputs. Shared (via `Arc`) by the
//! GUI, the global hotkeys and the CLI/IPC server.

use crate::{
    audio::{self, Outputs},
    config::{self, AppRoute, Config, Sound},
    decode::{self, decode_file, Decoded},
    fx,
    mixer::{Mixer, OUT_LOCAL, OUT_VIRTUAL},
};
use parking_lot::Mutex;
use serde_json::json;
use std::{
    collections::HashMap,
    path::Path,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Arc, OnceLock,
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

mod editor;
mod settings;

// Decoded sounds kept ready to play (f32 stereo: about 23 MB per minute of audio); the least recently
// played ones are dropped beyond this and decoded again when needed.
const CACHE_LIMIT_BYTES: usize = 64 * 1024 * 1024;

static CORE: OnceLock<Arc<Core>> = OnceLock::new();

/// The single process-wide core instance.
pub fn core() -> Arc<Core> {
    CORE.get_or_init(|| Arc::new(Core::new())).clone()
}

#[derive(Default)]
struct Cache {
    map: HashMap<String, CacheEntry>,
    tick: u64,
    bytes: usize,
}

struct CacheEntry {
    data: Arc<Decoded>,
    modified: Option<SystemTime>,
    used: u64,
}

const TILE_COLORS: [&str; 12] = [
    "", "#e5484d", "#f76b15", "#f5d90a", "#30a46c", "#12a594", "#0b74d1", "#8e4ec6", "#d63cc4",
    "#e93d82", "#5fd08a", "#4cb8ff",
];
const TILE_COLOR_NAMES: [&str; 12] = [
    "Default", "Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Magenta", "Pink", "Light green",
    "Light blue",
];
const SORT_MODES: [&str; 11] = [
    "manual", "az", "za", "id_asc", "id_desc", "len_asc", "len_desc", "color", "color_desc",
    "added_asc", "added_desc",
];

fn enabled_routes(cfg: &Config) -> Vec<String> {
    cfg.app_routes.iter().filter(|r| r.enabled).map(|r| r.key.clone()).collect()
}

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

pub struct Core {
    pub cfg: Mutex<Config>,
    durations: Mutex<HashMap<String, (Option<SystemTime>, f64)>>,
    pub mixer: Arc<Mixer>,
    outputs: Mutex<Option<Outputs>>,
    cache: Mutex<Cache>,
    /// A config save waiting for the sliders to stop (`save_soon`): when it's due, and whether the
    /// thread that does it is running.
    save_due: Mutex<(Option<Instant>, bool)>,
    /// Bumped whenever sounds / hotkeys / loop flags change.
    pub revision: AtomicU64,
    /// Bumped when another process asks us to show the window.
    pub show_counter: AtomicU64,
    /// Theme files (.ebtheme / .zip) opened with EasyBoard (double click, command line) waiting for the window to offer them.
    pending_themes: Mutex<Vec<String>>,
    pub quit_requested: AtomicBool,
    /// Bumped when the background picture is replaced.
    wallpaper_rev: AtomicU64,
    pub last_message: Mutex<String>,
    /// Runtime mute state: [personal, sink, mic].
    soft_muted: Mutex<[bool; 3]>,
    sys_muted: Mutex<[bool; 3]>,
    /// The sound editor's working audio and the running microphone recording.
    editor: Mutex<crate::editor::Session>,
    recorder: Mutex<Option<audio::Recorder>>,
    preview_secs: Mutex<f64>,
    /// Opening a long file and rendering a long preview run on a worker thread, so the window stays responsive.
    load_job: Job,
    preview_job: Job,
}

/// One background job at a time; a newer start or a stop makes the running one's result get dropped.
#[derive(Default)]
pub struct Job {
    gen: AtomicU64,
    running: AtomicBool,
    result: Mutex<Option<String>>,
}

impl Job {
    /// Starts a new generation (dropping any running job's result) and returns its number.
    pub fn begin(&self) -> u64 {
        *self.result.lock() = None;
        self.running.store(true, Ordering::SeqCst);
        self.gen.fetch_add(1, Ordering::SeqCst) + 1
    }
    pub fn cancel(&self) {
        self.gen.fetch_add(1, Ordering::SeqCst);
        self.running.store(false, Ordering::SeqCst);
        *self.result.lock() = None;
    }
    pub fn current(&self, gen: u64) -> bool {
        self.gen.load(Ordering::SeqCst) == gen
    }
    pub fn finish(&self, gen: u64, result: String) {
        if self.current(gen) {
            *self.result.lock() = Some(result);
            self.running.store(false, Ordering::SeqCst);
        }
    }
    /// "busy" while running, the result once (then "idle").
    pub fn poll(&self) -> String {
        if let Some(r) = self.result.lock().take() {
            return r;
        }
        if self.running.load(Ordering::SeqCst) { "busy".into() } else { "idle".into() }
    }
}

impl Core {
    /// A theme file was opened with EasyBoard: the window offers to install it.
    pub fn queue_theme_file(&self, path: &str) -> Result<String, String> {
        let p = std::path::Path::new(path);
        let ok = p.extension().and_then(|e| e.to_str()).is_some_and(|e| e.eq_ignore_ascii_case("ebtheme") || e.eq_ignore_ascii_case("zip"));
        if !ok {
            return Err(tr!("'%1' is not a theme file (.ebtheme or .zip)", path));
        }
        if !p.is_file() {
            return Err(tr!("cannot find '%1'", path));
        }
        self.pending_themes.lock().push(path.to_string());
        self.show_counter.fetch_add(1, Ordering::SeqCst);
        Ok("theme file received".into())
    }

    /// The next theme file waiting to be offered (empty when none).
    pub fn take_theme_file(&self) -> String {
        let mut q = self.pending_themes.lock();
        if q.is_empty() { String::new() } else { q.remove(0) }
    }

    fn new() -> Self {
        Self {
            cfg: Mutex::new(Config::load()),
            durations: Mutex::new(HashMap::new()),
            mixer: Mixer::new(),
            outputs: Mutex::new(None),
            cache: Mutex::new(Cache::default()),
            save_due: Mutex::new((None, false)),
            revision: AtomicU64::new(1),
            show_counter: AtomicU64::new(0),
            pending_themes: Mutex::new(Vec::new()),
            quit_requested: AtomicBool::new(false),
            wallpaper_rev: AtomicU64::new(0),
            last_message: Mutex::new(String::new()),
            soft_muted: Mutex::new([false; 3]),
            sys_muted: Mutex::new([false; 3]),
            editor: Mutex::new(crate::editor::Session::default()),
            recorder: Mutex::new(None),
            preview_secs: Mutex::new(0.0),
            load_job: Job::default(),
            preview_job: Job::default(),
        }
    }

    // ------------------------------------------------------------ audio ----

    pub fn start_audio(&self) {
        let cfg = self.cfg.lock().clone();
        if !cfg.setup_done {
            return;
        }
        let mut outputs = self.outputs.lock();
        if let Some(mut old) = outputs.take() {
            old.stop();
        }
        if let Err(e) = audio::prepare_virtual(&cfg) {
            self.report(tr!("Virtual input: %1", e));
        }
        audio::set_mic_volume(cfg.volume_mic);
        *outputs = Some(Outputs::start(self.mixer.clone(), &cfg));
        audio::apps::set_routes(enabled_routes(&cfg));
    }

    // ------------------------------------------------------ app routing ----

    /// Changes the routed apps, saves them and follows the change in the audio.
    fn update_routes(&self, f: impl FnOnce(&mut Vec<AppRoute>)) {
        let (restart, keys) = {
            let mut cfg = self.cfg.lock();
            let before = audio::mic_feed_needed(&cfg);
            f(&mut cfg.app_routes);
            let _ = cfg.save();
            (cfg.setup_done && before != audio::mic_feed_needed(&cfg), enabled_routes(&cfg))
        };
        if restart {
            // Linux: "EasyBoard Mic" appears / goes away with the first / last routed app
            self.start_audio();
            self.apply_gains(true);
        } else {
            audio::apps::set_routes(keys);
        }
    }

    pub fn add_app_route(&self, key: &str, name: &str, icon: &str) {
        if key.is_empty() {
            return;
        }
        self.update_routes(|r| {
            if let Some(e) = r.iter_mut().find(|e| e.key == key) {
                e.enabled = true;
            } else {
                r.push(AppRoute { key: key.into(), name: name.into(), icon: icon.into(), enabled: true });
            }
        });
    }

    pub fn remove_app_route(&self, key: &str) {
        self.update_routes(|r| r.retain(|e| e.key != key));
    }

    pub fn set_app_route_enabled(&self, key: &str, on: bool) {
        self.update_routes(|r| {
            if let Some(e) = r.iter_mut().find(|e| e.key == key) {
                e.enabled = on;
            }
        });
    }

    pub fn shutdown(&self) {
        self.flush_save();
        self.editor.lock().clear();
        self.mixer.stop_all();
        if let Some(mut o) = self.outputs.lock().take() {
            o.stop();
        }
        audio::shutdown_virtual();
    }

    /// A sound that is already decoded and unchanged since.
    fn cached(&self, path: &str) -> Option<Arc<Decoded>> {
        let modified = std::fs::metadata(path).and_then(|m| m.modified()).ok();
        let mut c = self.cache.lock();
        c.tick += 1;
        let tick = c.tick;
        let e = c.map.get_mut(path)?;
        if e.modified != modified {
            return None;
        }
        e.used = tick;
        Some(e.data.clone())
    }

    fn load(&self, path: &str) -> Result<Arc<Decoded>, String> {
        if let Some(d) = self.cached(path) {
            return Ok(d);
        }
        let modified = std::fs::metadata(path).and_then(|m| m.modified()).ok();
        let data = Arc::new(decode_file(Path::new(path))?);
        let mut c = self.cache.lock();
        if let Some(old) = c.map.remove(path) {
            c.bytes -= old.data.bytes();
        }
        c.bytes += data.bytes();
        let used = c.tick;
        c.map.insert(path.to_string(), CacheEntry { data: data.clone(), modified, used });
        while c.bytes > CACHE_LIMIT_BYTES && c.map.len() > 1 {
            let oldest = c.map.iter().min_by_key(|(_, e)| e.used).map(|(k, _)| k.clone());
            match oldest {
                Some(k) if k != path => {
                    if let Some(e) = c.map.remove(&k) {
                        c.bytes -= e.data.bytes();
                    }
                }
                _ => break,
            }
        }
        Ok(data)
    }

    // --------------------------------------------------------- playback ----

    /// Plays a sound. If it is already playing, this stops it instead, so the same
    /// sound never runs twice at once (different sounds can overlap freely).
    pub fn trigger(&self, id: &str) -> Result<String, String> {
        let sound = self
            .cfg
            .lock()
            .find(id)
            .cloned()
            .ok_or_else(|| format!("no sound with id '{id}'"))?;

        if self.mixer.is_playing(&sound.id) {
            self.mixer.stop(&sound.id);
            return Ok(format!("stopped {} ({})", sound.id, sound.name));
        }
        let fail = |e: String| {
            let msg = format!("{}: {e}", sound.name);
            self.report(msg.clone());
            msg
        };
        // a long sound that is not decoded yet is decoded while it plays (see stream.rs)
        let long = if self.cached(&sound.path).is_some() {
            None
        } else {
            decode::probe_duration(Path::new(&sound.path)).filter(|d| *d > crate::stream::STREAM_MIN_SECS)
        };
        match long {
            Some(secs) => {
                let st = crate::stream::StreamBuf::open(Path::new(&sound.path), secs).map_err(fail)?;
                self.mixer.play_stream(&sound.id, st, sound.volume, sound.looping);
            }
            None => {
                let data = self.load(&sound.path).map_err(fail)?;
                self.mixer.play(&sound.id, data, sound.volume, sound.looping);
            }
        }
        Ok(format!("playing {} ({})", sound.id, sound.name))
    }

    pub fn stop_all(&self) -> String {
        self.mixer.stop_all();
        "stopped all audio".into()
    }

    /// `loop on|off|toggle` controls loop-everything mode;
    /// `loop ID on|off|toggle` sets that one sound's own loop flag.
    pub fn set_loop(&self, arg: &str) -> Result<String, String> {
        let arg = arg.trim();
        let (first, rest) = match arg.split_once(char::is_whitespace) {
            Some((a, r)) => (a, r.trim()),
            None => (arg, ""),
        };
        let first_l = first.to_ascii_lowercase();
        if rest.is_empty() {
            return match first_l.as_str() {
                "on" => {
                    self.mixer.set_loop_all(true);
                    Ok("loop mode: on".into())
                }
                "off" => {
                    self.mixer.set_loop_all(false);
                    Ok("loop mode: off".into())
                }
                "toggle" => {
                    let v = !self.mixer.loop_all();
                    self.mixer.set_loop_all(v);
                    Ok(format!("loop mode: {}", if v { "on" } else { "off" }))
                }
                _ => Err(format!("a sound ID needs on, off or toggle (e.g. loop {first} toggle)")),
            };
        }
        let mode = rest.to_ascii_lowercase();
        if !["on", "off", "toggle"].contains(&mode.as_str()) {
            return Err(format!("expected on, off or toggle, got '{rest}'"));
        }
        let mut cfg = self.cfg.lock();
        let s = cfg
            .find_mut(first)
            .ok_or_else(|| format!("no sound with id '{first}'"))?;
        s.looping = match mode.as_str() {
            "on" => true,
            "off" => false,
            _ => !s.looping,
        };
        let (sid, v) = (s.id.clone(), s.looping);
        let _ = cfg.save();
        drop(cfg);
        self.mixer.set_loop(&sid, v);
        self.bump();
        Ok(format!("loop for {sid}: {}", if v { "on" } else { "off" }))
    }

    // ---------------------------------------------------- sound editing ----

    pub fn add_sound(
        &self,
        name: &str,
        path: &str,
        new_image: Option<&str>,
        volume: f32,
        looping: bool,
        hotkey: Option<String>,
        color: Option<String>,
    ) -> Result<String, String> {
        if !Path::new(path).is_file() {
            return Err(tr!("audio file not found: %1", path));
        }
        if crate::fx::is_video(Path::new(path)) {
            return Err(tr!("Videos are opened in the Sound editor: take the sound out there, then add it to the board."));
        }
        let image = match new_image {
            Some(p) => Some(config::import_image(Path::new(p)).map_err(|e| e.to_string())?),
            None => None,
        };
        let mut cfg = self.cfg.lock();
        let id = cfg.next_id();
        cfg.sounds.push(Sound {
            id: id.clone(),
            name: name.trim().to_string(),
            path: path.to_string(),
            image,
            volume: volume.clamp(0.0, 2.0),
            looping,
            hotkey,
            color,
            added: now_ms(),
        });
        cfg.save().map_err(|e| e.to_string())?;
        drop(cfg);
        self.bump();
        Ok(id)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn update_sound(
        &self,
        id: &str,
        name: &str,
        path: &str,
        new_image: Option<&str>,
        remove_image: bool,
        volume: f32,
        looping: bool,
        hotkey: Option<String>,
        color: Option<String>,
    ) -> Result<(), String> {
        if !Path::new(path).is_file() {
            return Err(tr!("audio file not found: %1", path));
        }
        if crate::fx::is_video(Path::new(path)) {
            return Err(tr!("Videos are opened in the Sound editor: take the sound out there, then add it to the board."));
        }
        let imported = match new_image {
            Some(p) => Some(config::import_image(Path::new(p)).map_err(|e| e.to_string())?),
            None => None,
        };
        let mut cfg = self.cfg.lock();
        let s = cfg.find_mut(id).ok_or_else(|| format!("no sound with id '{id}'"))?;
        if imported.is_some() || remove_image {
            if let Some(old) = s.image.take() {
                config::delete_image(&old);
            }
        }
        if imported.is_some() {
            s.image = imported;
        }
        s.name = name.trim().to_string();
        s.path = path.to_string();
        s.volume = volume.clamp(0.0, 2.0);
        s.looping = looping;
        s.hotkey = hotkey;
        s.color = color;
        let sid = s.id.clone();
        cfg.save().map_err(|e| e.to_string())?;
        drop(cfg);
        self.mixer.set_loop(&sid, looping);
        self.bump();
        Ok(())
    }

    /// Gives several sounds the same tile color (`None` = default), saving once.
    pub fn set_color(&self, ids: &[&str], color: Option<String>) -> Result<(), String> {
        let mut cfg = self.cfg.lock();
        for id in ids {
            if let Some(s) = cfg.find_mut(id) {
                s.color = color.clone();
            }
        }
        cfg.save().map_err(|e| e.to_string())?;
        drop(cfg);
        self.bump();
        Ok(())
    }

    /// Moves a sound to `to` (index in the manual order). Ids never change.
    pub fn move_sound(&self, id: &str, to: usize) -> Result<(), String> {
        let mut cfg = self.cfg.lock();
        let nid = config::normalize_id(id);
        let from = cfg
            .sounds
            .iter()
            .position(|s| s.id == nid)
            .ok_or_else(|| format!("no sound with id '{id}'"))?;
        let item = cfg.sounds.remove(from);
        let to = to.min(cfg.sounds.len());
        cfg.sounds.insert(to, item);
        cfg.save().map_err(|e| e.to_string())?;
        drop(cfg);
        self.bump();
        Ok(())
    }

    pub fn set_sort_mode(&self, mode: &str) {
        if !SORT_MODES.contains(&mode) {
            return;
        }
        {
            let mut cfg = self.cfg.lock();
            cfg.sort_mode = mode.to_string();
            let _ = cfg.save();
        }
        self.bump();
    }

    /// Makes `path` the background picture (copied into the images folder as "wallpaper.<ext>").
    pub fn set_wallpaper_file(&self, path: &str) -> Result<(), String> {
        let name = config::import_wallpaper(Path::new(path)).map_err(|e| tr!("Could not use that picture: %1", e))?;
        {
            let mut cfg = self.cfg.lock();
            cfg.wallpaper = Some(name);
            cfg.wallpaper_on = true;
            let _ = cfg.save();
        }
        self.wallpaper_rev.fetch_add(1, Ordering::SeqCst);
        Ok(())
    }

    /// Forgets the background picture and deletes its file.
    pub fn clear_wallpaper(&self) {
        let mut cfg = self.cfg.lock();
        if let Some(name) = cfg.wallpaper.take() {
            config::delete_image(&name);
        }
        let _ = cfg.save();
    }

    pub fn set_wallpaper_options(&self, on: bool, mode: &str, blur: f32, opacity: f32, brightness: f32, text_shadow: bool) {
        let mut cfg = self.cfg.lock();
        cfg.wallpaper_text_shadow = text_shadow;
        cfg.wallpaper_on = on;
        if matches!(mode, "board" | "behind" | "all") {
            cfg.wallpaper_mode = mode.to_string();
        }
        cfg.wallpaper_blur = blur.clamp(0.0, 1.0);
        cfg.wallpaper_opacity = opacity.clamp(0.0, 1.0);
        cfg.wallpaper_brightness = brightness.clamp(0.0, 2.0);
        drop(cfg);
        self.save_soon();   // (the picture's sliders call this while they're dragged)
    }

    /// The background picture for the UI: {url ("" = none / off), mode, blur, opacity, brightness}.
    /// The URL changes when the picture is replaced, so QML loads the new one.
    pub fn wallpaper_json(&self) -> serde_json::Value {
        let cfg = self.cfg.lock();
        let url = match (&cfg.wallpaper, cfg.wallpaper_on) {
            (Some(name), true) => {
                let p = config::images_dir().join(name).to_string_lossy().replace('\\', "/");
                let p = if p.starts_with('/') { p } else { format!("/{p}") };
                format!("file://{p}?v={}", self.wallpaper_rev.load(Ordering::SeqCst))
            }
            _ => String::new(),
        };
        json!({
            "url": url,
            "mode": cfg.wallpaper_mode,
            "textShadow": cfg.wallpaper_text_shadow,
            "blur": cfg.wallpaper_blur,
            "opacity": cfg.wallpaper_opacity,
            "brightness": cfg.wallpaper_brightness,
        })
    }

    pub fn set_sidebar_expanded(&self, on: bool) {
        let mut cfg = self.cfg.lock();
        cfg.sidebar_expanded = on;
        let _ = cfg.save();
    }

    /// Whether the release notes should pop up: the first start with the window after an update. A new install
    /// (setup not done yet) never gets them: this start is remembered as seen, so finishing the setup later doesn't show them.
    pub fn notes_due(&self) -> bool {
        let version = env!("CARGO_PKG_VERSION");
        let mut cfg = self.cfg.lock();
        if cfg.notes_seen == version {
            return false;
        }
        if !cfg.setup_done {
            cfg.notes_seen = version.to_string();
            let _ = cfg.save();
            return false;
        }
        true
    }

    pub fn skip_update(&self, version: &str) {
        let mut cfg = self.cfg.lock();
        cfg.skipped_update = version.to_string();
        let _ = cfg.save();
    }

    pub fn notes_shown(&self) {
        let mut cfg = self.cfg.lock();
        cfg.notes_seen = env!("CARGO_PKG_VERSION").to_string();
        let _ = cfg.save();
    }

    pub fn set_language(&self, code: &str) {
        let mut cfg = self.cfg.lock();
        cfg.language = code.to_string();
        let _ = cfg.save();
        drop(cfg);
        crate::i18n::apply(code);
    }

    pub fn set_check_updates(&self, on: bool) {
        let mut cfg = self.cfg.lock();
        cfg.check_updates = on;
        let _ = cfg.save();
    }

    pub fn set_appearance(&self, follow: bool, dark: bool, tray_follow: bool, tray_dark: bool, tint: bool, show_ids: bool) {
        let mut cfg = self.cfg.lock();
        cfg.theme_follow = follow;
        cfg.theme_dark = dark;
        cfg.tray_follow = tray_follow;
        cfg.tray_dark = tray_dark;
        cfg.tint = tint;
        cfg.show_ids = show_ids;
        let _ = cfg.save();
    }

    /// `personal|sink|mic [+|-]PERCENT` : set, raise or lower a volume; without a number, report it.
    pub fn volume_cmd(&self, arg: &str) -> Result<String, String> {
        let mut it = arg.split_whitespace();
        let target = it.next().ok_or("usage: --volume personal|sink|mic [+|-]PERCENT")?.to_ascii_lowercase();
        let spec = it.next();
        let name = match target.as_str() {
            "personal" | "local" | "own" => "personal",
            "sink" | "virtual" | "cable" => "sink",
            "mic" | "microphone" => "mic",
            other => return Err(format!("unknown volume '{other}' (use personal, sink or mic)")),
        };
        let current = {
            let c = self.cfg.lock();
            match name {
                "personal" => c.volume_local,
                "sink" => c.volume_virtual,
                _ => c.volume_mic,
            }
        };
        let Some(spec) = spec else {
            return Ok(format!("{name} volume is {}%", (current * 100.0).round()));
        };
        let new = new_volume(spec, current * 100.0)?;
        {
            let mut c = self.cfg.lock();
            match name {
                "personal" => c.volume_local = new,
                "sink" => c.volume_virtual = new,
                _ => c.volume_mic = new,
            }
            let _ = c.save();
        }
        self.apply_gains(true);
        self.bump();
        Ok(format!("{name} volume set to {}%", (new * 100.0).round()))
    }

    pub fn set_behavior(&self, launch: bool, minimized: bool, close_to_tray: bool) {
        let launch_changed = {
            let mut cfg = self.cfg.lock();
            // the entry also carries "start minimized" (-n), so it changes with either toggle
            let changed = cfg.launch_on_startup != launch || (launch && cfg.start_minimized != minimized);
            cfg.launch_on_startup = launch;
            cfg.start_minimized = minimized;
            cfg.close_to_tray = close_to_tray;
            let _ = cfg.save();
            changed
        };
        if launch_changed {
            // in the background: the system can take a moment, and the toggle must not wait for it
            std::thread::spawn(move || {
                if let Err(e) = crate::autostart::set(launch, minimized) {
                    core().report(tr!("Launch on startup: %1", e));
                }
            });
        }
    }

    /// Length of a sound in seconds (cached). Reads the header first, decodes as a fallback.
    fn duration_secs(&self, path: &str) -> Option<f64> {
        let modified = std::fs::metadata(path).and_then(|m| m.modified()).ok();
        if let Some((m, d)) = self.durations.lock().get(path) {
            if *m == modified {
                return Some(*d);
            }
        }
        let d = crate::decode::probe_duration(Path::new(path)).or_else(|| {
            self.load(path).ok().map(|d| d.frames() as f64 / d.rate.max(1) as f64)
        })?;
        self.durations.lock().insert(path.to_string(), (modified, d));
        Some(d)
    }

    fn sort_sounds(&self, v: &mut Vec<Sound>, mode: &str) {
        let id_key = |s: &Sound| (s.id.parse::<u32>().unwrap_or(u32::MAX), s.id.clone());
        match mode {
            "az" => v.sort_by_cached_key(|s| s.name.to_lowercase()),
            "za" => {
                v.sort_by_cached_key(|s| s.name.to_lowercase());
                v.reverse();
            }
            "id_asc" => v.sort_by_key(id_key),
            "id_desc" => {
                v.sort_by_key(id_key);
                v.reverse();
            }
            "len_asc" | "len_desc" => {
                let mut keyed: Vec<(f64, Sound)> = v
                    .drain(..)
                    .map(|s| (self.duration_secs(&s.path).unwrap_or(0.0), s))
                    .collect();
                keyed.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap_or(std::cmp::Ordering::Equal));
                if mode == "len_desc" {
                    keyed.reverse();
                }
                *v = keyed.into_iter().map(|(_, s)| s).collect();
            }
            "color" | "color_desc" => {
                v.sort_by_key(|s| {
                    let c = s.color.as_deref().unwrap_or("");
                    TILE_COLORS.iter().position(|x| x.eq_ignore_ascii_case(c)).unwrap_or(usize::MAX)
                });
                if mode == "color_desc" {
                    v.reverse();
                }
            }
            "added_asc" | "added_desc" => {
                v.sort_by_key(|s| (s.added, id_key(s)));
                if mode == "added_desc" {
                    v.reverse();
                }
            }
            _ => {}
        }
    }

    pub fn remove_sound(&self, id: &str) -> Result<(), String> {
        let mut cfg = self.cfg.lock();
        let nid = config::normalize_id(id);
        let pos = cfg
            .sounds
            .iter()
            .position(|s| s.id == nid)
            .ok_or_else(|| format!("no sound with id '{id}'"))?;
        let s = cfg.sounds.remove(pos);
        if let Some(img) = &s.image {
            config::delete_image(img);
        }
        cfg.save().map_err(|e| e.to_string())?;
        drop(cfg);
        self.mixer.stop(&s.id);
        self.bump();
        Ok(())
    }

    // ---------------------------------------------------------- helpers ----

    /// Saves the config a moment after the last change. Sliders change it many times a second while
    /// they're dragged; writing the file each time would be wasted work.
    fn save_soon(&self) {
        let mut d = self.save_due.lock();
        d.0 = Some(Instant::now() + Duration::from_millis(400));
        if d.1 {
            return;
        }
        d.1 = true;
        std::thread::spawn(|| {
            let c = core();
            loop {
                std::thread::sleep(Duration::from_millis(100));
                let mut d = c.save_due.lock();
                match d.0 {
                    Some(t) if Instant::now() < t => continue,
                    Some(_) => {
                        d.0 = None;
                        drop(d);
                        let _ = c.cfg.lock().save();
                    }
                    None => {
                        d.1 = false;
                        return;
                    }
                }
            }
        });
    }

    /// Saves a waiting change now (on quit).
    fn flush_save(&self) {
        if self.save_due.lock().0.take().is_some() {
            let _ = self.cfg.lock().save();
        }
    }

    pub fn sounds_json(&self) -> String {
        let (mut sounds, mode) = {
            let cfg = self.cfg.lock();
            (cfg.sounds.clone(), cfg.sort_mode.clone())
        };
        self.sort_sounds(&mut sounds, &mode);
        let list: Vec<_> = sounds
            .iter()
            .map(|s| {
                json!({
                    "id": s.id,
                    "name": s.name,
                    "path": s.path,
                    "image": s.image.as_ref()
                        .map(|i| config::images_dir().join(i).to_string_lossy().replace('\\', "/"))
                        .unwrap_or_default(),
                    "volume": s.volume,
                    "loop": s.looping,
                    "hotkey": s.hotkey.clone().unwrap_or_default(),
                    "color": s.color.clone().unwrap_or_default(),
                })
            })
            .collect();
        serde_json::to_string(&list).unwrap()
    }

    /// A file on disk changed (replaced / reverted): forget what was decoded from it.
    pub fn audio_changed(&self, path: &str) {
        {
            let mut c = self.cache.lock();
            if let Some(old) = c.map.remove(path) {
                c.bytes -= old.data.bytes();
            }
        }
        self.durations.lock().remove(path);
        self.bump();
    }

    pub fn bump(&self) {
        self.revision.fetch_add(1, Ordering::SeqCst);
    }

    pub fn report(&self, msg: String) {
        log::warn!("{msg}");
        *self.last_message.lock() = msg;
    }
}

/// "40", "+10" or "-5%" as the new volume (1.0 = 100%), from the current one in percent.
fn new_volume(spec: &str, current_percent: f32) -> Result<f32, String> {
    let num = spec.trim_end_matches('%');
    // (not "nan" or "inf": a volume that isn't a number can't be saved)
    let value: f32 = num.parse().ok().filter(|v: &f32| v.is_finite()).ok_or_else(|| format!("'{spec}' is not a number"))?;
    let new = if num.starts_with('+') || num.starts_with('-') { current_percent + value } else { value };
    Ok(new.clamp(0.0, 150.0) / 100.0)
}

#[cfg(test)]
mod volume_tests {
    use super::new_volume;

    #[test]
    fn a_volume_is_set_raised_or_lowered_within_bounds() {
        assert_eq!(new_volume("40", 80.0), Ok(0.4));
        assert_eq!(new_volume("40%", 80.0), Ok(0.4));
        assert_eq!(new_volume("+10", 80.0), Ok(0.9));
        assert_eq!(new_volume("-30", 20.0), Ok(0.0));
        assert_eq!(new_volume("500", 80.0), Ok(1.5));
    }

    #[test]
    fn something_that_is_not_a_number_is_refused() {
        for spec in ["nan", "NaN", "inf", "-inf", "+inf", "abc", "", "%"] {
            assert!(new_volume(spec, 50.0).is_err(), "{spec}");
        }
    }
}

#[cfg(test)]
mod job_tests {
    use super::Job;

    #[test]
    fn a_cancelled_job_drops_its_result() {
        let j = Job::default();
        let g = j.begin();
        assert_eq!(j.poll(), "busy");
        j.cancel();
        j.finish(g, "late".into());
        assert_eq!(j.poll(), "idle");
    }

    #[test]
    fn only_the_newest_job_counts() {
        let j = Job::default();
        let old = j.begin();
        let new = j.begin();
        j.finish(old, "old".into());
        assert_eq!(j.poll(), "busy");
        j.finish(new, "new".into());
        assert_eq!(j.poll(), "new");
        assert_eq!(j.poll(), "idle");
    }
}
