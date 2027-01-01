//! Lock-light multi-voice mixer shared by every output stream.
//!
//! Each output (0 = what you hear, 1 = what others hear) keeps its own read
//! cursor per voice, so the two device clocks never have to agree.

use crate::{decode::Decoded, stream::StreamBuf};
use parking_lot::Mutex;
use std::sync::{
    atomic::{AtomicBool, AtomicU32, Ordering},
    Arc,
};

pub const OUT_LOCAL: usize = 0;
pub const OUT_VIRTUAL: usize = 1;

/// What a voice plays: a sound decoded as a whole, or a long one decoded as it plays.
enum Source {
    Full(Arc<Decoded>),
    Stream(Arc<StreamBuf>),
}

impl Source {
    /// Length in frames for the progress bar (an estimate for a stream; 1 when unknown).
    fn frames(&self) -> usize {
        match self {
            Source::Full(d) => d.frames(),
            Source::Stream(s) => s.est_frames.max(1),
        }
    }
}

struct Voice {
    sound_id: String,
    src: Source,
    gain: f32,
    looping: bool,
    pos: [f64; 2],
    done: [bool; 2],
    /// How loud the voice is right now, per output (0..1): a peak that falls off smoothly.
    level: [f32; 2],
}

pub struct Mixer {
    voices: Mutex<Vec<Voice>>,
    /// Sounds that were just started: the audio thread takes them over at its next chunk without ever
    /// waiting for a press (and a press never waits for a chunk being mixed).
    incoming: Mutex<Vec<Voice>>,
    /// Reused by `render` (streams are copied into it), so mixing allocates nothing.
    scratch: Mutex<Vec<f32>>,
    active: [AtomicBool; 2],
    out_gain: [AtomicU32; 2],
    loop_all: AtomicBool,
}

impl Mixer {
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            voices: Mutex::new(Vec::new()),
            incoming: Mutex::new(Vec::new()),
            scratch: Mutex::new(Vec::new()),
            active: [AtomicBool::new(false), AtomicBool::new(false)],
            out_gain: [AtomicU32::new(1f32.to_bits()), AtomicU32::new(1f32.to_bits())],
            loop_all: AtomicBool::new(false),
        })
    }

    pub fn set_output_active(&self, out: usize, on: bool) {
        self.active[out].store(on, Ordering::SeqCst);
    }

    pub fn set_output_gain(&self, out: usize, gain: f32) {
        self.out_gain[out].store(gain.clamp(0.0, 2.0).to_bits(), Ordering::Relaxed);
    }

    pub fn set_loop_all(&self, on: bool) {
        self.loop_all.store(on, Ordering::SeqCst);
    }

    pub fn loop_all(&self) -> bool {
        self.loop_all.load(Ordering::SeqCst)
    }

    pub fn play(&self, sound_id: &str, data: Arc<Decoded>, gain: f32, looping: bool) {
        self.incoming.lock().push(Voice {
            sound_id: sound_id.to_string(),
            src: Source::Full(data),
            gain,
            looping,
            pos: [0.0; 2],
            done: [false; 2],
            level: [0.0; 2],
        });
    }

    /// Plays a long sound that is decoded while it plays (see `stream`).
    pub fn play_stream(&self, sound_id: &str, data: Arc<StreamBuf>, gain: f32, looping: bool) {
        self.incoming.lock().push(Voice {
            sound_id: sound_id.to_string(),
            src: Source::Stream(data),
            gain,
            looping,
            pos: [0.0; 2],
            done: [false; 2],
            level: [0.0; 2],
        });
    }

    /// Plays on your own output only (the "what others hear" input never gets it).
    pub fn play_local(&self, sound_id: &str, data: Arc<Decoded>, gain: f32) {
        self.incoming.lock().push(Voice {
            sound_id: sound_id.to_string(),
            src: Source::Full(data),
            gain,
            looping: false,
            pos: [0.0; 2],
            done: [false, true],
            level: [0.0; 2],
        });
    }

    /// Like `play_local`, but starts at `start` (0..1 of the sound) and can loop (the loop restarts
    /// from the beginning of the sound).
    pub fn play_local_from(&self, sound_id: &str, data: Arc<Decoded>, gain: f32, looping: bool, start: f64) {
        let at = start.clamp(0.0, 0.999) * data.frames() as f64;
        self.incoming.lock().push(Voice {
            sound_id: sound_id.to_string(),
            src: Source::Full(data),
            gain,
            looping,
            pos: [at; 2],
            done: [false, true],
            level: [0.0; 2],
        });
    }

    pub fn stop_all(&self) {
        self.incoming.lock().clear();
        self.voices.lock().clear();
    }

    pub fn stop(&self, sound_id: &str) {
        self.incoming.lock().retain(|v| v.sound_id != sound_id);
        self.voices.lock().retain(|v| v.sound_id != sound_id);
    }

    pub fn set_loop(&self, sound_id: &str, on: bool) {
        for v in self.incoming.lock().iter_mut().filter(|v| v.sound_id == sound_id) {
            v.looping = on;
        }
        for v in self.voices.lock().iter_mut().filter(|v| v.sound_id == sound_id) {
            v.looping = on;
        }
    }

    pub fn is_playing(&self, sound_id: &str) -> bool {
        self.incoming.lock().iter().any(|v| v.sound_id == sound_id)
            || self.voices.lock().iter().any(|v| v.sound_id == sound_id)
    }

    /// (sound id, 0.0..=1.0 position) for every playing voice, read from whichever
    /// output is running (your speakers first).
    pub fn playing_progress(&self) -> Vec<(String, f32)> {
        let out = if self.active[OUT_LOCAL].load(Ordering::SeqCst) { OUT_LOCAL } else { OUT_VIRTUAL };
        self.voices
            .lock()
            .iter()
            .map(|v| {
                let frames = v.src.frames().max(1) as f64;
                (v.sound_id.clone(), (v.pos[out] / frames).clamp(0.0, 1.0) as f32)
            })
            .collect()
    }

    /// (sound id, 0.0..=1.0 level) for every playing voice, from the same output as `playing_progress`.
    pub fn playing_levels(&self) -> Vec<(String, f32)> {
        let out = if self.active[OUT_LOCAL].load(Ordering::SeqCst) { OUT_LOCAL } else { OUT_VIRTUAL };
        self.voices.lock().iter().map(|v| (v.sound_id.clone(), v.level[out].min(1.0))).collect()
    }

    pub fn playing_ids(&self) -> Vec<String> {
        let mut ids: Vec<String> = self.voices.lock().iter().map(|v| v.sound_id.clone()).collect();
        ids.extend(self.incoming.lock().iter().map(|v| v.sound_id.clone()));
        ids.sort();
        ids.dedup();
        ids
    }

    /// Fill `buf` (interleaved stereo) for output `out` running at `out_rate`.
    pub fn render(&self, out: usize, buf: &mut [f32], out_rate: u32) {
        buf.fill(0.0);
        let master = f32::from_bits(self.out_gain[out].load(Ordering::Relaxed));
        let loop_all = self.loop_all.load(Ordering::Relaxed);
        let mut voices = self.voices.lock();
        if let Some(mut new) = self.incoming.try_lock() {
            voices.append(&mut new);
        }

        let act = [
            self.active[0].load(Ordering::SeqCst),
            self.active[1].load(Ordering::SeqCst),
        ];
        let mut scratch = self.scratch.lock();
        // the level falls off over about a fifth of a second, so it reads as a level, not as noise
        let fall = (-(buf.len() as f32 / 2.0) / out_rate as f32 / 0.2).exp();
        for v in voices.iter_mut() {
            if v.done[out] {
                continue;
            }
            let looping = v.looping || loop_all;
            let gain = v.gain * master;
            // the voice's own loudness (its volume, not the output's), for the UI
            let mut peak = 0f32;
            let mut pos = v.pos[out];

            let outcome = match &v.src {
                Source::Full(d) => {
                    let step = d.rate as f64 / out_rate as f64;
                    mix(buf, &d.samples, 0, Some(d.frames()), looping, true, &mut pos, step, gain, v.gain, &mut peak).0
                }
                Source::Stream(st) => {
                    let rate = st.rate();
                    let step = rate.max(1) as f64 / out_rate as f64;
                    let mut done = 0; // frames of the chunk filled so far
                    let mut o;
                    loop {
                        let need = (((buf.len() / 2 - done) as f64) * step).ceil() as usize + 3;
                        let base = pos as usize;
                        let (_, end) = st.copy(base, need, &mut scratch);
                        let (oo, n) = mix(&mut buf[done * 2..], &scratch, base, end, looping, false, &mut pos, step, gain, v.gain, &mut peak);
                        o = oo;
                        done += n;
                        if o == Outcome::Wrapped && done < buf.len() / 2 && end != Some(0) {
                            // a loop: start over (the kept head is played at once) and fill the rest of the chunk
                            st.restart();
                            pos = 0.0;
                            continue;
                        }
                        break;
                    }
                    if o == Outcome::Wrapped {
                        st.restart();
                        pos = 0.0;
                        o = Outcome::Played;
                    }
                    st.set_position(out, pos as usize, act[out] && o != Outcome::End);
                    o
                }
            };
            v.pos[out] = pos;
            if outcome == Outcome::End {
                v.done[out] = true;
            }
            v.level[out] = peak.max(v.level[out] * fall);
        }

        // A voice is finished once every *active* output has played it out.
        voices.retain(|v| (0..2).any(|o| act[o] && !v.done[o]));
        drop(voices);

        for x in buf.iter_mut() {
            *x = x.clamp(-1.0, 1.0);
        }
    }
}

#[derive(PartialEq, Clone, Copy)]
enum Outcome {
    /// The whole chunk was filled.
    Played,
    /// The sound is not decoded far enough yet (streams only): what is missing stays silent and the
    /// position waits.
    Waiting,
    /// A looping stream reached its end: it starts over (the decoder is asked to as well).
    Wrapped,
    /// The sound is over.
    End,
}

/// Adds the sound to `buf` (interleaved stereo) from `*pos`, a frame position that may be fractional.
/// `s` holds the frames from frame `base` on; `end` is the sound's length once known. `wrap_here`: a
/// looping sound starts over at once (all of it is in `s`); otherwise the caller restarts it.
#[allow(clippy::too_many_arguments)]
fn mix(
    buf: &mut [f32],
    s: &[f32],
    base: usize,
    end: Option<usize>,
    looping: bool,
    wrap_here: bool,
    pos: &mut f64,
    step: f64,
    gain: f32,
    voice_gain: f32,
    peak: &mut f32,
) -> (Outcome, usize) {
    let have = s.len() / 2; // frames in `s`
    let mut written = 0;
    for frame in buf.as_chunks_mut::<2>().0 {
        let mut i = *pos as usize;
        if end.is_some_and(|e| i >= e) {
            if !looping {
                return (Outcome::End, written);
            }
            if !wrap_here {
                return (Outcome::Wrapped, written);
            }
            *pos %= end.unwrap() as f64;
            i = *pos as usize;
        }
        if i < base || i - base >= have {
            return (Outcome::Waiting, written);
        }
        let frac = (*pos - i as f64) as f32;
        let j = if i + 1 < end.unwrap_or(usize::MAX) {
            if i + 1 - base < have { i + 1 } else { return (Outcome::Waiting, written) }
        } else if looping && wrap_here {
            0
        } else {
            i
        };
        let (a, b) = ((i - base) * 2, j.wrapping_sub(base).wrapping_mul(2));
        let (l, r) = (s[a] + (s[b] - s[a]) * frac, s[a + 1] + (s[b + 1] - s[a + 1]) * frac);
        *peak = peak.max(l.abs().max(r.abs()) * voice_gain);
        frame[0] += l * gain;
        frame[1] += r * gain;
        *pos += step;
        written += 1;
    }
    (Outcome::Played, written)
}
