//! Windows / macOS backend built on cpal.
//!
//! These systems cannot create virtual devices from user space, so the user
//! installs a virtual cable (VB-Audio Cable on Windows and macOS).
//! EasyBoard plays the soundboard into the cable's *output* device and mixes the
//! selected microphone into it, then apps pick the cable's *input* side.

use super::InputDevice;
use crate::{
    config::Config,
    mixer::{Mixer, OUT_LOCAL, OUT_VIRTUAL},
};
use cpal::{
    traits::{DeviceTrait, HostTrait, StreamTrait},
    Device, FromSample, SampleFormat, SizedSample, Stream, StreamConfig,
};
use parking_lot::Mutex;
use std::{
    collections::VecDeque,
    sync::{atomic::{AtomicBool, AtomicU64, Ordering}, Arc, OnceLock},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

/// The device App routing creates on macOS (named in cpp/apptap_mac.mm) to capture an app. It is
/// private, which hides it from other apps but not from EasyBoard itself: keep it out of the lists.
fn is_routing_device(name: &str) -> bool {
    name.starts_with("EasyBoard App Routing")
}

pub fn list_inputs() -> Vec<InputDevice> {
    let host = cpal::default_host();
    host.input_devices()
        .map(|it| {
            it.filter_map(|d| d.name().ok())
                .filter(|n| !is_routing_device(n))
                // the virtual cable's own end is not a microphone
                .filter(|n| {
                    let l = n.to_ascii_lowercase();
                    !(l.contains("vb-audio") || l.contains("vb-cable") || l.contains("cable output"))
                })
                .map(|n| InputDevice { id: n.clone(), label: n })
                .collect()
        })
        .unwrap_or_default()
}

pub fn list_virtual_candidates() -> Vec<String> {
    let host = cpal::default_host();
    host.output_devices()
        .map(|it| it.filter_map(|d| d.name().ok()).filter(|n| !is_routing_device(n)).collect())
        .unwrap_or_default()
}

pub fn prepare_virtual(cfg: &Config) -> Result<(), String> {
    if cfg.virtual_device.is_empty() {
        return Err("No virtual cable selected. Install VB-Cable and choose it in Settings.".into());
    }
    Ok(())
}

pub fn shutdown_virtual() {}

/// The microphone and routed apps are mixed into the cable stream, which always runs.
pub fn mic_feed_needed(_cfg: &Config) -> bool {
    false
}

/// No system-level mute here: the caller lowers the volume instead.
pub fn set_mute(_which: usize, _on: bool) -> bool {
    false
}

pub fn get_mutes() -> Option<[bool; 3]> {
    None
}

/// No change events here (see pulse.rs): callers poll.
pub fn changes() -> Option<u64> {
    None
}

static MIC_GAIN: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0x3f80_0000); // 1.0

/// Windows/macOS: the microphone is mixed in-app, so its level is applied here.
pub fn set_mic_volume(v: f32) {
    MIC_GAIN.store(v.max(0.0).to_bits(), Ordering::Relaxed);
}

fn find_output(name: &str) -> Option<Device> {
    let host = cpal::default_host();
    host.output_devices().ok()?.find(|d| d.name().map(|n| n == name).unwrap_or(false))
}

fn find_input(name: &str) -> Option<Device> {
    let host = cpal::default_host();
    host.input_devices().ok()?.find(|d| d.name().map(|n| n == name).unwrap_or(false))
}

pub fn start_outputs(mixer: Arc<Mixer>, cfg: &Config, stop: Arc<AtomicBool>) -> Vec<JoinHandle<()>> {
    mixer.set_output_gain(OUT_LOCAL, cfg.volume_local);
    mixer.set_output_gain(OUT_VIRTUAL, cfg.volume_virtual);

    let mic = Arc::new(MicBuffer::default());

    let local = {
        let (mixer, stop) = (mixer.clone(), stop.clone());
        thread::spawn(move || run_output(mixer, OUT_LOCAL, None, None, stop))
    };

    let virt = {
        let (mixer, stop, mic) = (mixer.clone(), stop.clone(), mic.clone());
        let dev_name = cfg.virtual_device.clone();
        thread::spawn(move || {
            if dev_name.is_empty() {
                log::warn!("output {OUT_VIRTUAL}: no virtual cable chosen");
                return;
            }
            run_output(mixer, OUT_VIRTUAL, Some(dev_name), Some(mic), stop)
        })
    };

    let mut handles = vec![local, virt];

    if cfg.mix_mic && !cfg.input_device.is_empty() {
        let name = cfg.input_device.clone();
        handles.push(thread::spawn(move || run_mic(name, mic, stop)));
    }
    handles
}

// ---------------------------------------------------------------- output ----

// A stream that stops working (headphones unplugged, a Bluetooth headset gone, the PC woke from
// sleep) only reports an error, or simply stops calling back. Each stream reports here that it is
// alive; when it fails, it is closed and its device opened again, retrying every 2 seconds while the
// device is missing (that also picks up a virtual cable installed after EasyBoard started).

/// Milliseconds since EasyBoard started (for the streams' heartbeats).
fn now_ms() -> u64 {
    static START: OnceLock<Instant> = OnceLock::new();
    START.get_or_init(Instant::now).elapsed().as_millis() as u64
}

/// What a stream reports: when its callback last ran, and whether it reported an error.
struct Health {
    beat: AtomicU64,
    failed: AtomicBool,
}

impl Health {
    fn new() -> Arc<Self> {
        Arc::new(Self { beat: AtomicU64::new(now_ms()), failed: AtomicBool::new(false) })
    }
    fn alive(&self) {
        self.beat.store(now_ms(), Ordering::Relaxed);
    }
    fn fail(&self) {
        self.failed.store(true, Ordering::SeqCst);
    }
}

/// Sleeps up to `d`, returning early when `stop` is set.
fn wait(stop: &AtomicBool, d: Duration) {
    let end = Instant::now() + d;
    while !stop.load(Ordering::SeqCst) && Instant::now() < end {
        thread::sleep(Duration::from_millis(100));
    }
}

/// Runs until `stop` is set or the stream needs reopening: it reported an error, stopped calling
/// back for 2 seconds, or `moved()` says it should play somewhere else now.
fn watch(health: &Health, stop: &AtomicBool, mut moved: impl FnMut() -> bool) {
    let mut checked = Instant::now();
    while !stop.load(Ordering::SeqCst) {
        thread::sleep(Duration::from_millis(100));
        if health.failed.load(Ordering::SeqCst) {
            log::warn!("audio stream failed: reopening");
            return;
        }
        if now_ms().saturating_sub(health.beat.load(Ordering::Relaxed)) > 2000 {
            log::warn!("audio stream stopped: reopening");
            return;
        }
        if checked.elapsed() >= Duration::from_secs(2) {
            checked = Instant::now();
            if moved() {
                return;
            }
        }
    }
}

/// Plays output `out`: to the system's default output (`device` = None; it follows when that
/// changes) or to the named device (the virtual cable).
fn run_output(
    mixer: Arc<Mixer>,
    out: usize,
    device: Option<String>,
    mic: Option<Arc<MicBuffer>>,
    stop: Arc<AtomicBool>,
) {
    let default_name = || cpal::default_host().default_output_device().and_then(|d| d.name().ok());
    let mut warned = false;
    while !stop.load(Ordering::SeqCst) {
        let dev = match &device {
            None => cpal::default_host().default_output_device(),
            Some(name) => find_output(name),
        };
        match dev {
            None => {
                if !warned {
                    log::warn!("output {out}: no device available, waiting for one");
                    warned = true;
                }
            }
            Some(dev) => {
                let name = dev.name().ok();
                let health = Health::new();
                if let Some(stream) = open_output(&dev, mixer.clone(), out, mic.clone(), health.clone()) {
                    warned = false;
                    mixer.set_output_active(out, true);
                    watch(&health, &stop, || {
                        // what you hear follows the system's default output
                        device.is_none() && name.is_some() && default_name().map_or(false, |d| Some(d) != name)
                    });
                    // (inactive: sounds finish on the other output instead of waiting for this one)
                    mixer.set_output_active(out, false);
                    drop(stream);
                }
            }
        }
        if !stop.load(Ordering::SeqCst) {
            wait(&stop, Duration::from_secs(2));
        }
    }
}

fn open_output(dev: &Device, mixer: Arc<Mixer>, out: usize, mic: Option<Arc<MicBuffer>>, health: Arc<Health>) -> Option<Stream> {
    let supported = dev.default_output_config().ok()?;
    let config: StreamConfig = supported.config();
    let stream = match supported.sample_format() {
        SampleFormat::F32 => build::<f32>(dev, &config, mixer, out, mic, health),
        SampleFormat::I16 => build::<i16>(dev, &config, mixer, out, mic, health),
        SampleFormat::U16 => build::<u16>(dev, &config, mixer, out, mic, health),
        other => {
            log::error!("unsupported sample format {other:?}");
            None
        }
    }?;
    stream.play().ok()?;
    Some(stream)
}

fn build<T>(
    device: &Device,
    config: &StreamConfig,
    mixer: Arc<Mixer>,
    out: usize,
    mic: Option<Arc<MicBuffer>>,
    health: Arc<Health>,
) -> Option<Stream>
where
    T: SizedSample + FromSample<f32>,
{
    let failed = health.clone();
    let channels = config.channels as usize;
    let rate = config.sample_rate.0;
    let mut scratch: Vec<f32> = Vec::new();

    device
        .build_output_stream(
            config,
            move |data: &mut [T], _| {
                health.alive();
                let frames = data.len() / channels;
                scratch.resize(frames * 2, 0.0);
                mixer.render(out, &mut scratch, rate);
                if let Some(mic) = &mic {
                    // the virtual cable (what others hear): microphone + routed apps
                    mic.mix_into(&mut scratch, rate);
                    super::apps::mix_into(&mut scratch, rate);
                }
                for (i, frame) in data.chunks_exact_mut(channels).enumerate() {
                    let (l, r) = (scratch[i * 2], scratch[i * 2 + 1]);
                    for (c, s) in frame.iter_mut().enumerate() {
                        let v = match (channels, c) {
                            (1, _) => (l + r) * 0.5,
                            (_, 0) => l,
                            (_, 1) => r,
                            _ => 0.0,
                        };
                        *s = T::from_sample(v.clamp(-1.0, 1.0));
                    }
                }
            },
            move |e| {
                log::error!("audio stream error: {e}");
                failed.fail();
            },
            None,
        )
        .ok()
}

// ------------------------------------------------------------ microphone ----

/// Small FIFO carrying microphone audio to the virtual output stream.
#[derive(Default)]
struct MicBuffer {
    inner: Mutex<MicInner>,
}

#[derive(Default)]
struct MicInner {
    queue: VecDeque<f32>, // interleaved stereo
    in_rate: u32,
    frac: f64,
}

impl MicBuffer {
    fn push(&self, stereo: &[f32], in_rate: u32) {
        let mut g = self.inner.lock();
        g.in_rate = in_rate;
        g.queue.extend(stereo.iter().copied());
        let max = in_rate as usize * 2 / 5; // ~200 ms of stereo samples
        while g.queue.len() > max {
            g.queue.pop_front();
            g.queue.pop_front();
        }
    }

    /// Adds buffered microphone audio to `buf`, resampling linearly if needed.
    fn mix_into(&self, buf: &mut [f32], out_rate: u32) {
        let mut g = self.inner.lock();
        if g.in_rate == 0 {
            return;
        }
        let step = g.in_rate as f64 / out_rate as f64;
        let gain = f32::from_bits(MIC_GAIN.load(Ordering::Relaxed));
        for frame in buf.chunks_exact_mut(2) {
            if g.queue.len() < 4 {
                break;
            }
            let f = g.frac as f32;
            frame[0] += (g.queue[0] + (g.queue[2] - g.queue[0]) * f) * gain;
            frame[1] += (g.queue[1] + (g.queue[3] - g.queue[1]) * f) * gain;
            g.frac += step;
            while g.frac >= 1.0 && g.queue.len() >= 4 {
                g.queue.pop_front();
                g.queue.pop_front();
                g.frac -= 1.0;
            }
        }
    }
}

/// Mixes the microphone into the virtual cable; reopens it like the outputs (unplugged, replugged).
fn run_mic(name: String, mic: Arc<MicBuffer>, stop: Arc<AtomicBool>) {
    let mut warned = false;
    while !stop.load(Ordering::SeqCst) {
        match find_input(&name) {
            None => {
                if !warned {
                    log::warn!("microphone '{name}' not found, waiting for it");
                    warned = true;
                }
            }
            Some(device) => {
                let health = Health::new();
                if let Some(stream) = open_input(&device, mic.clone(), health.clone()) {
                    warned = false;
                    watch(&health, &stop, || false);
                    drop(stream);
                }
            }
        }
        if !stop.load(Ordering::SeqCst) {
            wait(&stop, Duration::from_secs(2));
        }
    }
}

fn open_input(device: &Device, mic: Arc<MicBuffer>, health: Arc<Health>) -> Option<Stream> {
    let supported = device.default_input_config().ok()?;
    let config: StreamConfig = supported.config();
    let stream = match supported.sample_format() {
        SampleFormat::F32 => build_in::<f32>(device, &config, mic, health),
        SampleFormat::I16 => build_in::<i16>(device, &config, mic, health),
        SampleFormat::U16 => build_in::<u16>(device, &config, mic, health),
        _ => None,
    }?;
    stream.play().ok()?;
    Some(stream)
}

fn build_in<T>(device: &Device, config: &StreamConfig, mic: Arc<MicBuffer>, health: Arc<Health>) -> Option<Stream>
where
    T: SizedSample,
    f32: FromSample<T>,
{
    let failed = health.clone();
    let channels = config.channels as usize;
    let rate = config.sample_rate.0;
    let mut tmp: Vec<f32> = Vec::new();
    device
        .build_input_stream(
            config,
            move |data: &[T], _| {
                health.alive();
                tmp.clear();
                for frame in data.chunks_exact(channels) {
                    let l = f32::from_sample_(frame[0]);
                    let r = if channels > 1 { f32::from_sample_(frame[1]) } else { l };
                    tmp.push(l);
                    tmp.push(r);
                }
                mic.push(&tmp, rate);
            },
            move |e| {
                log::error!("microphone stream error: {e}");
                failed.fail();
            },
            None,
        )
        .ok()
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
    let host = cpal::default_host();
    let device = if dev.is_empty() { host.default_input_device() } else { find_input(&dev).or_else(|| host.default_input_device()) };
    let Some(device) = device else {
        *err.lock() = "No microphone found.".into();
        return;
    };
    let Ok(supported) = device.default_input_config() else {
        *err.lock() = "Could not open the microphone.".into();
        return;
    };
    let format = supported.sample_format();
    let config: StreamConfig = supported.config();
    rate.store(config.sample_rate.0, Ordering::SeqCst);
    let stream = match format {
        SampleFormat::F32 => build_rec::<f32>(&device, &config, buf),
        SampleFormat::I16 => build_rec::<i16>(&device, &config, buf),
        SampleFormat::U16 => build_rec::<u16>(&device, &config, buf),
        _ => None,
    };
    let Some(stream) = stream else {
        *err.lock() = "Could not open the microphone.".into();
        return;
    };
    if stream.play().is_err() {
        *err.lock() = "Could not start the microphone.".into();
        return;
    }
    while !stop.load(Ordering::SeqCst) {
        thread::sleep(Duration::from_millis(50));
    }
    drop(stream);
}

fn build_rec<T>(device: &Device, config: &StreamConfig, buf: Arc<Mutex<Vec<f32>>>) -> Option<Stream>
where
    T: SizedSample,
    f32: FromSample<T>,
{
    let channels = config.channels as usize;
    device
        .build_input_stream(
            config,
            move |data: &[T], _| {
                let mut b = buf.lock();
                if b.len() > super::MAX_RECORD_SAMPLES {
                    return;
                }
                for frame in data.chunks_exact(channels) {
                    let l = f32::from_sample_(frame[0]);
                    let r = if channels > 1 { f32::from_sample_(frame[1]) } else { l };
                    b.push(l);
                    b.push(r);
                }
            },
            |e| log::error!("recording stream error: {e}"),
            None,
        )
        .ok()
}
