//! Linux backend: libpulse (simple API) + `pactl` for the virtual inputs.

use super::InputDevice;
use crate::{
    config::Config,
    mixer::{Mixer, OUT_LOCAL, OUT_VIRTUAL},
};
use libpulse_binding::{def::BufferAttr, sample::{Format, Spec}, stream::Direction};
use libpulse_simple_binding::Simple;
use parking_lot::Mutex;
use std::{
    io::{BufRead, BufReader},
    os::unix::process::CommandExt,
    process::{Command, Stdio},
    sync::{atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering}, Arc, Once},
    thread::{self, JoinHandle},
};

const RATE: u32 = 48_000;
// 512 frames = 10.7 ms = 4096 bytes (a pipe takes a piece this small whole or not at all).
// A power of two on purpose: this is also what EasyBoard asks the sound server for (its microphone stream and the
// virtual inputs), and PipeWire runs the whole graph in steps of the smallest request, rounded DOWN to a power of two.
// 480 frames became steps of 256 for everything in the graph, the user's whole microphone chain included (an
// EasyEffects / RNNoise chain crackles at that size); 960 frames (0.3.2) was 512.
const CHUNK_FRAMES: usize = 512;
const CHUNK_BYTES: usize = CHUNK_FRAMES * 2 * 4;

// Topology: no helper sinks and no change to the default input.
//
//   soundboard (rendered once) --> "EasyBoard Sink"                  (soundboard only)
//   soundboard + real mic + routed apps --> "EasyBoard Mic"
//
// "EasyBoard Sink" and "EasyBoard Mic" are plain input devices; the only playback stream
// is the app's own "EasyBoard" stream (what you hear). Apps choose "EasyBoard Mic" (or
// "EasyBoard Sink") as their microphone; the system default input is never touched.
//
// How the two inputs are made:
// * PipeWire with `pw-cat` installed: each is a `pw-cat` process that turns the audio we pipe into it
//   into a source node (a few milliseconds of delay).
// * Otherwise (PulseAudio, or no `pw-cat`): a `module-pipe-source` fed through a FIFO. PipeWire's own
//   pipe-source adds about 160 ms of delay per input, which is why it is only the fallback.
// Set EASYBOARD_VIRTUAL=pipe to force the fallback.

static MODULES: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// True while the inputs are made with `pw-cat` (decided in `prepare_virtual`).
static NATIVE: AtomicBool = AtomicBool::new(false);
/// The "EasyBoard Mic" level that was asked for (f32 bits), applied again whenever its node appears.
static MIC_VOLUME: AtomicU32 = AtomicU32::new(0x3f80_0000);
/// The "EasyBoard Sink" input is muted: the soundboard is left out of "EasyBoard Mic" as well.
static SINK_MUTED: AtomicBool = AtomicBool::new(false);

/// PipeWire (through pipewire-pulse) with `pw-cat` available?
fn native_possible() -> bool {
    if std::env::var("EASYBOARD_VIRTUAL").map(|v| v == "pipe").unwrap_or(false) {
        return false;
    }
    let on_pipewire = pactl(&["info"]).map(|i| i.contains("on PipeWire")).unwrap_or(false);
    on_pipewire && Command::new("pw-cat").arg("--version").stdout(Stdio::null()).stderr(Stdio::null()).status().map(|s| s.success()).unwrap_or(false)
}

fn pactl(args: &[&str]) -> Result<String, String> {
    let out = Command::new("pactl")
        .args(args)
        .output()
        .map_err(|e| tr!("could not run pactl (%1). Install pulseaudio-utils / pipewire-pulse.", e))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).trim().to_string())
    }
}

pub fn list_inputs() -> Vec<InputDevice> {
    let Ok(json) = pactl(&["--format=json", "list", "sources"]) else {
        return Vec::new();
    };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(&json) else {
        return Vec::new();
    };
    v.as_array()
        .into_iter()
        .flatten()
        .filter(|s| s["properties"]["device.class"] != "monitor")
        .filter_map(|s| {
            let name = s["name"].as_str()?.to_string();
            if name.starts_with("EasyBoard") {
                return None;
            }
            let label = s["description"].as_str().unwrap_or(&name).to_string();
            Some(InputDevice { id: name, label })
        })
        .collect()
}

pub fn list_outputs() -> Vec<InputDevice> {
    let Ok(json) = pactl(&["--format=json", "list", "sinks"]) else {
        return Vec::new();
    };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(&json) else {
        return Vec::new();
    };
    v.as_array()
        .into_iter()
        .flatten()
        .filter_map(|s| {
            let name = s["name"].as_str()?.to_string();
            if name.starts_with("EasyBoard") {
                return None;
            }
            let label = s["description"].as_str().unwrap_or(&name).to_string();
            Some(InputDevice { id: name, label })
        })
        .collect()
}

/// The description of the server's default sink ("" when there is none).
fn default_sink_name() -> String {
    let Ok(name) = pactl(&["get-default-sink"]) else { return String::new() };
    list_outputs().into_iter().find(|d| d.id == name).map(|d| d.label).unwrap_or_default()
}

/// The input "System Default" stands for. When the server's default is one of EasyBoard's own devices (EasyBoard Mic
/// chosen as the system input), using it would feed the mix back into itself: the real input the server ranks
/// highest (its `priority.session`, what it falls back to when the default goes away) stands in.
fn default_source() -> Option<InputDevice> {
    let inputs = list_inputs();
    let name = pactl(&["get-default-source"]).unwrap_or_default();
    if let Some(i) = inputs.iter().position(|d| d.id == name) {
        return inputs.into_iter().nth(i);
    }
    let json = pactl(&["--format=json", "list", "sources"]).ok()?;
    let v: serde_json::Value = serde_json::from_str(&json).ok()?;
    let priority = |id: &str| {
        let p = v.as_array()?.iter().find(|s| s["name"] == id)?["properties"]["priority.session"].clone();
        p.as_u64().or_else(|| p.as_str()?.parse().ok())
    };
    inputs.into_iter().rev().max_by_key(|d| priority(&d.id).unwrap_or(0))
}

/// The input to open for the setting `dev` ("" = the system default).
fn source_for(dev: &str) -> Option<String> {
    if dev.is_empty() { default_source().map(|d| d.id) } else { Some(dev.to_string()) }
}

pub fn default_input_name() -> String {
    default_source().map(|d| d.label).unwrap_or_default()
}

pub fn default_output_name() -> String {
    default_sink_name()
}

pub fn list_virtual_candidates() -> Vec<String> {
    Vec::new()
}

fn fifo_path(name: &str) -> std::path::PathBuf {
    let dir = std::env::var_os("XDG_RUNTIME_DIR")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(std::env::temp_dir);
    dir.join(format!("easyboard-{name}.fifo"))
}

/// Remove modules left behind by a previous (crashed) run.
fn cleanup_stale() {
    if let Ok(list) = pactl(&["list", "short", "modules"]) {
        for line in list.lines() {
            if line.contains("EasyBoard") || line.contains("easyboard-") {
                if let Some(id) = line.split_whitespace().next() {
                    let _ = pactl(&["unload-module", id]);
                }
            }
        }
    }
}

fn load_pipe_source(name: &str, description: &str) -> Result<(), String> {
    let path = fifo_path(name);
    let _ = std::fs::remove_file(&path);
    let id = pactl(&[
        "load-module", "module-pipe-source",
        &format!("file={}", path.display()),
        &format!("source_name=EasyBoard_{name}"),
        "format=float32le", "rate=48000", "channels=2",
        &format!("source_properties=\"device.description='{description}'\""),
    ])?;
    MODULES.lock().push(id);
    Ok(())
}

pub fn prepare_virtual(cfg: &Config) -> Result<(), String> {
    shutdown_virtual();
    cleanup_stale();
    let native = native_possible();
    NATIVE.store(native, Ordering::SeqCst);
    if native {
        return Ok(()); // the feed thread starts the inputs
    }
    load_pipe_source("Sink", "EasyBoard Sink")?;
    if mic_feed_needed(cfg) {
        load_pipe_source("Mic", "EasyBoard Mic")?;
    }
    Ok(())
}

/// "EasyBoard Mic" exists when a microphone is mixed in or apps are routed into it.
pub fn mic_feed_needed(cfg: &Config) -> bool {
    (cfg.mix_mic && !cfg.input_device.is_empty()) || cfg.routes_active()
}

pub fn set_mic_volume(v: f32) {
    MIC_VOLUME.store(v.to_bits(), Ordering::SeqCst);
    apply_mic_volume();
}

fn apply_mic_volume() {
    let v = f32::from_bits(MIC_VOLUME.load(Ordering::SeqCst));
    let pct = (v.clamp(0.0, 1.5) * 100.0).round() as u32;
    let _ = pactl(&["set-source-volume", "EasyBoard_Mic", &format!("{pct}%")]);
}

/// Real PulseAudio mute: 0 = EasyBoard's own playback stream (what you hear), 1 = EasyBoard Sink,
/// 2 = EasyBoard Mic. Returns false when it could not be done (the caller then lowers the volume instead).
pub fn set_mute(which: usize, on: bool) -> bool {
    let flag = if on { "1" } else { "0" };
    match which {
        0 => {
            let ids = own_sink_inputs();
            if ids.is_empty() {
                return false;
            }
            ids.iter().all(|(i, _)| pactl(&["set-sink-input-mute", i.as_str(), flag]).is_ok())
        }
        1 => {
            let ok = pactl(&["set-source-mute", "EasyBoard_Sink", flag]).is_ok();
            if ok {
                SINK_MUTED.store(on, Ordering::SeqCst);
            }
            ok
        }
        _ => pactl(&["set-source-mute", "EasyBoard_Mic", flag]).is_ok(),
    }
}

/// Current system mute state [personal, sink, mic]; None when pactl is unavailable.
pub fn get_mutes() -> Option<[bool; 3]> {
    let src = |name: &str| -> bool {
        pactl(&["get-source-mute", name]).map(|o| o.to_ascii_lowercase().contains("yes")).unwrap_or(false)
    };
    let own = own_sink_inputs();
    let sink = src("EasyBoard_Sink");
    SINK_MUTED.store(sink, Ordering::SeqCst);
    Some([!own.is_empty() && own.iter().all(|(_, m)| *m), sink, src("EasyBoard_Mic")])
}

/// (index, muted) of the playback streams that belong to this process.
fn own_sink_inputs() -> Vec<(String, bool)> {
    let Ok(out) = pactl(&["-f", "json", "list", "sink-inputs"]) else { return Vec::new() };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(&out) else { return Vec::new() };
    let pid = std::process::id().to_string();
    v.as_array()
        .map(|a| {
            a.iter()
                .filter(|e| e["properties"]["application.process.id"].as_str() == Some(pid.as_str()))
                .filter_map(|e| Some((e["index"].as_u64()?.to_string(), e["mute"].as_bool().unwrap_or(false))))
                .collect()
        })
        .unwrap_or_default()
}

pub fn shutdown_virtual() {
    SINK_MUTED.store(false, Ordering::SeqCst);
    for id in MODULES.lock().drain(..).rev() {
        let _ = pactl(&["unload-module", &id]);
    }
    let _ = std::fs::remove_file(fifo_path("Sink"));
    let _ = std::fs::remove_file(fifo_path("Mic"));
}

pub fn start_outputs(mixer: Arc<Mixer>, cfg: &Config, stop: Arc<AtomicBool>) -> Vec<JoinHandle<()>> {
    mixer.set_output_gain(OUT_LOCAL, cfg.volume_local);
    mixer.set_output_gain(OUT_VIRTUAL, cfg.volume_virtual);
    let mic = (cfg.mix_mic && !cfg.input_device.is_empty()).then(|| cfg.mic_name().to_string());
    vec![
        spawn_local(mixer.clone(), Some(cfg.output_device.clone()).filter(|d| !d.is_empty()), stop.clone()),
        spawn_virtual_feed(mixer, mic, mic_feed_needed(cfg), stop),
    ]
}

/// Where the audio for one virtual input goes: a pw-cat process, or a FIFO read by a pipe-source.
enum Feed {
    Fifo(Fifo),
    Cat(Cat),
}

impl Feed {
    fn new(name: &'static str, description: &'static str) -> Self {
        if NATIVE.load(Ordering::SeqCst) {
            Feed::Cat(Cat { name, description, child: None, stdin: None, retry: None, fill_avg: None })
        } else {
            Feed::Fifo(Fifo::new(name_part(name)))
        }
    }
    fn write(&mut self, samples: &[f32]) {
        match self {
            Feed::Fifo(f) => f.write(samples),
            Feed::Cat(c) => c.write(samples),
        }
    }
}

/// "EasyBoard_Sink" -> "Sink" (the FIFO / pipe-source name).
fn name_part(node: &str) -> &str {
    node.strip_prefix("EasyBoard_").unwrap_or(node)
}

/// A `pw-cat` process that makes an input device ("source node") out of the audio written to it.
struct Cat {
    name: &'static str,
    description: &'static str,
    child: Option<std::process::Child>,
    stdin: Option<std::fs::File>,
    retry: Option<std::time::Instant>,
    /// What waits in the pipe, averaged over about a second (bytes); None until the pipe has been filled once.
    fill_avg: Option<f32>,
}

impl Cat {
    fn start(&mut self) {
        use std::os::fd::{FromRawFd, IntoRawFd};
        if self.retry.is_some_and(|t| t > std::time::Instant::now()) {
            return;
        }
        let props = format!(
            "{{ media.class=Audio/Source node.name={} node.description=\"{}\" node.virtual=true }}",
            self.name, self.description
        );
        let mut cmd = Command::new("pw-cat");
        cmd.args(["-p", "-a", "--rate", "48000", "--channels", "2", "--format", "f32", "--latency", &CHUNK_FRAMES.to_string(), "-P", &props, "-"])
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        // it ends together with EasyBoard, also when EasyBoard is killed
        unsafe {
            cmd.pre_exec(|| {
                libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
                Ok(())
            });
        }
        match cmd.spawn() {
            Ok(mut child) => {
                if let Some(si) = child.stdin.take() {
                    let fd = si.into_raw_fd();
                    // the pipe's size is the audio that can pile up in it (the default 64 KiB is 170 ms):
                    // small, and a full pipe drops audio instead of making us wait
                    unsafe {
                        libc::fcntl(fd, libc::F_SETPIPE_SZ, 8 * CHUNK_BYTES as i32);
                        let fl = libc::fcntl(fd, libc::F_GETFL);
                        libc::fcntl(fd, libc::F_SETFL, fl | libc::O_NONBLOCK);
                    }
                    self.stdin = Some(unsafe { std::fs::File::from_raw_fd(fd) });
                }
                self.child = Some(child);
                // the input's level and mute are set on the new device once it exists
                let name = self.name;
                let _ = thread::Builder::new().name("easyboard-node-setup".into()).spawn(move || {
                    for _ in 0..40 {
                        thread::sleep(std::time::Duration::from_millis(100));
                        let up = pactl(&["list", "short", "sources"]).map(|l| l.lines().any(|x| x.split_whitespace().nth(1) == Some(name))).unwrap_or(false);
                        if up {
                            if name == "EasyBoard_Mic" {
                                apply_mic_volume();
                            }
                            return;
                        }
                    }
                });
            }
            Err(e) => {
                log::warn!("cannot start pw-cat for {}: {e}", self.name);
                self.retry = Some(std::time::Instant::now() + std::time::Duration::from_secs(2));
            }
        }
    }

    fn write(&mut self, samples: &[f32]) {
        use std::io::Write;
        use std::os::fd::AsRawFd;
        if self.stdin.is_none() {
            self.start();
        }
        let Some(f) = self.stdin.as_mut() else { return };
        // pw-cat reads this pipe in the sound server's own rhythm, and when it comes back for more and finds the
        // pipe empty it misses its turn (a dropout, heard as crackling). So the pipe is kept about two and a
        // half steps full: filled that far once (with silence), and from then on each step of audio is stretched or
        // squeezed by a few frames when the pipe is fuller or emptier than that (the two clocks never run exactly
        // alike), which nobody can hear, where dropping or repeating a step would click.
        let mut waiting: libc::c_int = 0;
        let known = unsafe { libc::ioctl(f.as_raw_fd(), libc::FIONREAD, &mut waiting as *mut libc::c_int) } == 0;
        let mut frames = samples.len() / 2;
        if known {
            let waiting = waiting.max(0) as usize;
            match self.fill_avg {
                None => {
                    let want = PIPE_TARGET.saturating_sub(waiting);
                    if want > 0 {
                        let _ = f.write_all(&vec![0u8; want]);
                    }
                    self.fill_avg = Some(PIPE_TARGET as f32);
                }
                Some(avg) => {
                    let (avg, change) = plan_fill(avg, waiting);
                    self.fill_avg = Some(avg);
                    frames = (frames as i32 + change).max(2) as usize;
                }
            }
        }
        let samples = &stretch(samples, frames);
        let mut bytes = Vec::with_capacity(samples.len() * 4);
        for s in samples {
            bytes.extend_from_slice(&s.clamp(-1.0, 1.0).to_le_bytes());
        }
        for piece in bytes.chunks(4096) {
            if let Err(e) = f.write_all(piece) {
                if e.kind() != std::io::ErrorKind::WouldBlock {
                    // pw-cat ended (the sound server restarted?): start it again in a moment
                    self.stop();
                    self.retry = Some(std::time::Instant::now() + std::time::Duration::from_secs(2));
                }
                break;
            }
        }
    }

    fn stop(&mut self) {
        self.stdin = None;
        self.fill_avg = None;
        if let Some(mut c) = self.child.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
    }
}

/// How full the virtual input's pipe is kept (bytes): two and a half steps of audio (the sound server may take two
/// steps at once when its graph runs on 1024 frames, and the pipe must not run dry then).
const PIPE_TARGET: usize = CHUNK_BYTES * 5 / 2;

/// The pipe's average fill after one more look at it, and how many frames the next step of audio should get longer
/// (+) or shorter (-): a fraction of what the average is off by, a few frames at most (about 1.5 %).
fn plan_fill(avg: f32, waiting: usize) -> (f32, i32) {
    let avg = avg + (waiting as f32 - avg) * 0.02;
    let off_frames = (avg - PIPE_TARGET as f32) / 8.0;
    let change = (-off_frames / 200.0).clamp(-8.0, 8.0).round() as i32;
    (avg, change)
}

/// Interleaved stereo `samples` as `frames` frames (linear interpolation).
fn stretch(samples: &[f32], frames: usize) -> Vec<f32> {
    let from = samples.len() / 2;
    if frames == from || from < 2 || frames < 2 {
        return samples.to_vec();
    }
    let mut out = Vec::with_capacity(frames * 2);
    let step = (from - 1) as f32 / (frames - 1) as f32;
    for i in 0..frames {
        let pos = i as f32 * step;
        let a = (pos as usize).min(from - 1);
        let b = (a + 1).min(from - 1);
        let t = pos - a as f32;
        for c in 0..2 {
            out.push(samples[a * 2 + c] * (1.0 - t) + samples[b * 2 + c] * t);
        }
    }
    out
}

impl Drop for Cat {
    fn drop(&mut self) {
        self.stop();
    }
}

/// Non-blocking writer into a pipe-source FIFO. Drops data while nobody listens. It is written in
/// pieces of at most 4096 bytes: a pipe takes such a piece whole or not at all, so a full pipe never
/// leaves half a sample behind.
struct Fifo(Option<std::fs::File>, std::path::PathBuf);

impl Fifo {
    fn new(name: &str) -> Self {
        Fifo(None, fifo_path(name))
    }
    fn write(&mut self, samples: &[f32]) {
        use std::io::Write;
        use std::os::unix::fs::OpenOptionsExt;
        if self.0.is_none() {
            self.0 = std::fs::OpenOptions::new()
                .write(true)
                .custom_flags(0o4000) // O_NONBLOCK
                .open(&self.1)
                .ok();
        }
        let Some(f) = self.0.as_mut() else { return };
        let mut bytes = Vec::with_capacity(samples.len() * 4);
        for s in samples {
            bytes.extend_from_slice(&s.clamp(-1.0, 1.0).to_le_bytes());
        }
        for piece in bytes.chunks(4096) {
            if let Err(e) = f.write_all(piece) {
                if e.kind() != std::io::ErrorKind::WouldBlock {
                    self.0 = None; // reader went away: reopen next time
                }
                break;
            }
        }
    }
}

fn spec() -> Spec {
    Spec { format: Format::F32le, channels: 2, rate: RATE }
}

/// Feeds the virtual inputs, in real time: the soundboard is rendered once per 10 ms and written to
/// "EasyBoard Sink"; when "EasyBoard Mic" exists, the soundboard, the microphone (when one is mixed in)
/// and the routed apps are summed and written to it. With a microphone the loop runs at the
/// microphone's pace (its device clock), otherwise by a timer.
fn spawn_virtual_feed(mixer: Arc<Mixer>, mic: Option<String>, mic_feed: bool, stop: Arc<AtomicBool>) -> JoinHandle<()> {
    thread::Builder::new()
        .name("easyboard-feed".into())
        .spawn(move || {
            let bytes_per_chunk = (CHUNK_FRAMES * 2 * 4) as u32;
            let attr = BufferAttr {
                maxlength: u32::MAX, tlength: u32::MAX, prebuf: u32::MAX,
                minreq: u32::MAX, fragsize: bytes_per_chunk,
            };
            let mut sink = Feed::new("EasyBoard_Sink", "EasyBoard Sink");
            let mut mic_out = mic_feed.then(|| Feed::new("EasyBoard_Mic", "EasyBoard Mic"));
            let mut sb = vec![0f32; CHUNK_FRAMES * 2];
            let mut out = vec![0f32; CHUNK_FRAMES * 2];
            let mut mb = vec![0u8; bytes_per_chunk as usize];
            let mut mic_buf: Vec<f32> = Vec::with_capacity(CHUNK_FRAMES * 2);
            let f = |buf: &[u8], i: usize| f32::from_le_bytes(buf[i * 4..i * 4 + 4].try_into().unwrap());
            // one chunk of audio (512 frames: 10 2/3 ms) per step, when no microphone sets the pace
            let period = std::time::Duration::from_micros(CHUNK_FRAMES as u64 * 1_000_000 / 48_000);
            mixer.set_output_active(OUT_VIRTUAL, true);
            while !stop.load(Ordering::SeqCst) {
                // the microphone, when one is mixed in (opened again when it goes away)
                let rec = mic.as_deref().map(|d| {
                    Simple::new(None, "EasyBoard", Direction::Record, source_for(d).as_deref(), "EasyBoard microphone", &spec(), None, Some(&attr))
                });
                let rec = match rec.transpose() {
                    Ok(r) => r,
                    Err(e) => {
                        log::warn!("virtual input: cannot open the microphone: {e:?}");
                        feed_without_mic(&mixer, &mut sink, mic_out.as_mut(), &mut sb, &mut out, 2, &stop);
                        continue;
                    }
                };
                let mut next = std::time::Instant::now();
                while !stop.load(Ordering::SeqCst) {
                    let have_mic = match &rec {
                        Some(r) => {
                            if r.read(&mut mb).is_err() {
                                // gone: the soundboard goes on for a moment, then the microphone is opened again
                                feed_without_mic(&mixer, &mut sink, mic_out.as_mut(), &mut sb, &mut out, 1, &stop);
                                break;
                            }
                            mic_buf.clear();
                            mic_buf.extend((0..CHUNK_FRAMES * 2).map(|i| f(&mb, i)));
                            true
                        }
                        None => false,
                    };
                    if have_mic {
                        super::hear::push(&mic_buf);
                    }
                    feed_once(&mixer, &mut sink, mic_out.as_mut(), &mut sb, &mut out, have_mic.then_some(&mic_buf[..]));
                    if rec.is_none() {
                        next += period;
                        let now = std::time::Instant::now();
                        if next > now { thread::sleep(next - now) } else { next = now }
                    }
                }
            }
            mixer.set_output_active(OUT_VIRTUAL, false);
        })
        .expect("spawn audio thread")
}

/// The soundboard keeps going for `secs` seconds while there is no microphone (it is missing, or just stopped).
fn feed_without_mic(mixer: &Mixer, sink: &mut Feed, mut mic_out: Option<&mut Feed>, sb: &mut [f32], out: &mut [f32], secs: u64, stop: &AtomicBool) {
    let period = std::time::Duration::from_micros(CHUNK_FRAMES as u64 * 1_000_000 / 48_000);
    let until = std::time::Instant::now() + std::time::Duration::from_secs(secs);
    let mut next = std::time::Instant::now();
    while std::time::Instant::now() < until && !stop.load(Ordering::SeqCst) {
        feed_once(mixer, sink, mic_out.as_deref_mut(), sb, out, None);
        next += period;
        let now = std::time::Instant::now();
        if next > now { thread::sleep(next - now) } else { next = now }
    }
}

/// One 10 ms step of `spawn_virtual_feed`.
fn feed_once(mixer: &Mixer, sink: &mut Feed, mic_out: Option<&mut Feed>, sb: &mut [f32], out: &mut [f32], mic: Option<&[f32]>) {
    mixer.render(OUT_VIRTUAL, sb, RATE);
    sink.write(sb);
    if let Some(m) = mic_out {
        let sound = if SINK_MUTED.load(Ordering::Relaxed) { 0.0 } else { 1.0 };
        for (i, o) in out.iter_mut().enumerate() {
            *o = sb[i] * sound + mic.map_or(0.0, |m| m[i]);
        }
        super::apps::mix_into(out, RATE);
        m.write(out);
    }
}

/// The app's own audio ("EasyBoard" in the Applications tab) on the chosen output (None: the default one; the default
/// is also used when the chosen one is gone).
fn spawn_local(mixer: Arc<Mixer>, device: Option<String>, stop: Arc<AtomicBool>) -> JoinHandle<()> {
    let out = OUT_LOCAL;
    thread::Builder::new()
        .name("easyboard-out".into())
        .spawn(move || {
            let bytes_per_chunk = (CHUNK_FRAMES * 2 * 4) as u32;
            let attr = BufferAttr {
                maxlength: u32::MAX,
                tlength: bytes_per_chunk * 2,
                prebuf: u32::MAX,
                minreq: u32::MAX,
                fragsize: u32::MAX,
            };
            while !stop.load(Ordering::SeqCst) {
                let open = |dev: Option<&str>| {
                    Simple::new(None, "EasyBoard", Direction::Playback, dev, "EasyBoard", &spec(), None, Some(&attr))
                };
                let simple = match device.as_deref() {
                    Some(d) => open(Some(d)).or_else(|_| open(None)),
                    None => open(None),
                };
                let simple = match simple {
                    Ok(s) => s,
                    Err(e) => {
                        log::warn!("output: cannot open stream: {e}");
                        thread::sleep(std::time::Duration::from_secs(2));
                        continue;
                    }
                };
                mixer.set_output_active(out, true);
                let mut frames = vec![0f32; CHUNK_FRAMES * 2];
                let mut bytes = Vec::with_capacity(frames.len() * 4);
                while !stop.load(Ordering::SeqCst) {
                    mixer.render(out, &mut frames, RATE);
                    super::hear::mix_into(&mut frames);
                    bytes.clear();
                    for s in &frames {
                        bytes.extend_from_slice(&s.to_le_bytes());
                    }
                    if let Err(e) = simple.write(&bytes) {
                        log::warn!("output: write failed: {e}");
                        break;
                    }
                }
                mixer.set_output_active(out, false);
            }
        })
        .expect("spawn audio thread")
}

/// Records the microphone (`dev`, empty = default input) into `buf` as interleaved stereo f32
/// until `stop` is set. Used by the sound editor's "Record".
pub fn record_loop(
    dev: String,
    buf: Arc<Mutex<Vec<f32>>>,
    rate: Arc<std::sync::atomic::AtomicU32>,
    err: Arc<Mutex<String>>,
    stop: Arc<AtomicBool>,
) {
    let bytes = (CHUNK_FRAMES * 2 * 4) as u32;
    let attr = BufferAttr { maxlength: u32::MAX, tlength: u32::MAX, prebuf: u32::MAX, minreq: u32::MAX, fragsize: bytes };
    let device = source_for(&dev);
    let simple = match Simple::new(None, "EasyBoard", Direction::Record, device.as_deref(), "EasyBoard recording", &spec(), None, Some(&attr)) {
        Ok(s) => s,
        Err(e) => {
            *err.lock() = tr!("Could not open the microphone: %1", e);
            return;
        }
    };
    rate.store(RATE, Ordering::SeqCst);
    let mut raw = vec![0u8; bytes as usize];
    while !stop.load(Ordering::SeqCst) {
        if simple.read(&mut raw).is_err() {
            *err.lock() = tr!("The microphone stopped.");
            break;
        }
        let mut b = buf.lock();
        if b.len() > super::MAX_RECORD_SAMPLES {
            break;
        }
        b.extend(raw.as_chunks::<4>().0.iter().map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])));
    }
}

// ------------------------------------------------------------ change events ----

static CHANGES: AtomicU64 = AtomicU64::new(0);
static WATCHING: AtomicBool = AtomicBool::new(false);
static WATCHER: Once = Once::new();

/// A counter that goes up whenever PulseAudio / PipeWire reports a change to playback streams,
/// sources or sinks (one `pactl subscribe` running in the background), so mutes and new streams are
/// noticed without asking pactl over and over. `None` while that isn't available: then poll.
pub fn changes() -> Option<u64> {
    WATCHER.call_once(|| {
        let _ = thread::Builder::new().name("easyboard-pulse-events".into()).spawn(watch_changes);
    });
    WATCHING.load(Ordering::SeqCst).then(|| CHANGES.load(Ordering::SeqCst))
}

fn watch_changes() {
    loop {
        let mut cmd = Command::new("pactl");
        cmd.arg("subscribe").stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
        // it ends together with EasyBoard, also when EasyBoard is killed (this thread never ends)
        unsafe {
            cmd.pre_exec(|| {
                libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
                Ok(())
            });
        }
        let Ok(mut child) = cmd.spawn() else {
            return; // no pactl: callers keep polling
        };
        WATCHING.store(true, Ordering::SeqCst);
        CHANGES.fetch_add(1, Ordering::SeqCst);
        if let Some(out) = child.stdout.take() {
            for line in BufReader::new(out).lines() {
                let Ok(line) = line else { break };
                // ("client" events are programs connecting, EasyBoard's own pactl calls included)
                if line.contains(" on sink-input ") || line.contains(" on source ") || line.contains(" on sink ")
                    || line.contains(" on server")
                {
                    CHANGES.fetch_add(1, Ordering::SeqCst);
                }
            }
        }
        let _ = child.kill();
        let _ = child.wait();
        WATCHING.store(false, Ordering::SeqCst);
        CHANGES.fetch_add(1, Ordering::SeqCst);
        // the sound server restarted (or pactl failed): try again in a moment
        thread::sleep(std::time::Duration::from_secs(2));
    }
}

#[cfg(test)]
mod pulse_feed_tests {
    use super::*;

    #[test]
    fn a_pipe_at_the_target_changes_nothing() {
        let (avg, change) = plan_fill(PIPE_TARGET as f32, PIPE_TARGET);
        assert_eq!(change, 0);
        assert!((avg - PIPE_TARGET as f32).abs() < 1.0);
    }

    #[test]
    fn a_full_pipe_is_drained_and_an_empty_one_filled_by_a_few_frames() {
        // (a pipe that stays full: the average climbs, and the steps get shorter, never by more than 8 frames)
        let mut avg = PIPE_TARGET as f32;
        let mut change = 0;
        for _ in 0..400 {
            (avg, change) = plan_fill(avg, CHUNK_BYTES * 4);
        }
        assert!((-8..0).contains(&change), "{change}");
        let mut avg = PIPE_TARGET as f32;
        for _ in 0..400 {
            (avg, change) = plan_fill(avg, 0);
        }
        assert!((1..=8).contains(&change), "{change}");
    }

    #[test]
    fn stretching_keeps_the_ends_and_the_shape() {
        // a ramp in both channels, 512 frames -> 505 and -> 519
        let ramp: Vec<f32> = (0..512).flat_map(|i| [i as f32 / 511.0, -(i as f32) / 511.0]).collect();
        for frames in [505usize, 519] {
            let out = stretch(&ramp, frames);
            assert_eq!(out.len(), frames * 2);
            assert!((out[0] - 0.0).abs() < 1e-6 && (out[1] - 0.0).abs() < 1e-6);
            assert!((out[(frames - 1) * 2] - 1.0).abs() < 1e-4 && (out[(frames - 1) * 2 + 1] + 1.0).abs() < 1e-4);
            assert!(out.chunks(2).collect::<Vec<_>>().windows(2).all(|w| w[1][0] >= w[0][0]));
        }
        assert_eq!(stretch(&ramp, 512), ramp);
    }
}
