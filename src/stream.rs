//! Long sounds: decoded a little ahead of where they are playing, instead of as a whole.
//!
//! A background thread decodes about `WINDOW_SECS` ahead of the slowest output that still plays the
//! sound and lets go of what has been played, so a four minute song costs a few MB instead of ~90 MB and
//! starts at once. The mixer reads through `copy`; when it is ahead of the decoder it waits (silence)
//! instead of skipping.

use crate::decode::StreamDecoder;
use parking_lot::Mutex;
use std::{
    collections::VecDeque,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering},
        Arc, Weak,
    },
    thread,
    time::Duration,
};

/// How far ahead of the playing position the sound is decoded.
pub const WINDOW_SECS: f64 = 10.0;
/// Sounds longer than this are streamed; shorter ones are decoded whole (and cached).
pub const STREAM_MIN_SECS: f64 = 20.0;
/// Decoded audio is kept this long after it was played (the two outputs are never far apart).
const KEEP_BEHIND_SECS: f64 = 1.0;
/// Pieces the decoder's packets are joined into (stereo frames).
const BLOCK_FRAMES: usize = 24_000;
/// The start of the sound is always kept, so a loop continues from it at once while the decoder starts over.
const HEAD_SECS: f64 = 2.0;

struct Block {
    start: usize,
    /// interleaved stereo
    data: Vec<f32>,
}

impl Block {
    fn end(&self) -> usize {
        self.start + self.data.len() / 2
    }
}

#[derive(Default)]
struct State {
    /// The first `HEAD_SECS` of the sound (interleaved stereo), never let go of.
    head: Vec<f32>,
    /// What follows the head.
    blocks: VecDeque<Block>,
    /// Frames decoded so far (the end of the last block).
    frontier: usize,
    /// The decoder reached the end of the file (`frontier` is then the exact length).
    finished: bool,
}

pub struct StreamBuf {
    state: Mutex<State>,
    rate: AtomicU32,
    /// Where each output (see `mixer`) is in the sound, in frames.
    pos: [AtomicU64; 2],
    /// Whether each output is still playing the sound.
    live: [AtomicBool; 2],
    /// Counts restarts (a loop starts over): the decoder starts again from the beginning when it changes.
    generation: AtomicU64,
    /// Length in frames according to the file's header (for the progress bar); 0 = unknown.
    pub est_frames: usize,
}

impl StreamBuf {
    /// Opens the file (a bad file is reported here, not later) and starts decoding in the background.
    pub fn open(path: &Path, est_secs: f64) -> Result<Arc<Self>, String> {
        let dec = StreamDecoder::open(path)?;
        let rate = dec.rate;
        let buf = Arc::new(StreamBuf {
            state: Mutex::new(State::default()),
            rate: AtomicU32::new(rate),
            pos: [AtomicU64::new(0), AtomicU64::new(0)],
            live: [AtomicBool::new(false), AtomicBool::new(false)],
            generation: AtomicU64::new(0),
            est_frames: (est_secs * rate as f64) as usize,
        });
        let weak = Arc::downgrade(&buf);
        let path = path.to_path_buf();
        thread::Builder::new()
            .name("easyboard-stream".into())
            .spawn(move || worker(weak, path, dec))
            .map_err(|e| e.to_string())?;
        Ok(buf)
    }

    pub fn rate(&self) -> u32 {
        self.rate.load(Ordering::SeqCst)
    }

    /// Copies up to `count` frames starting at frame `start` into `out` (cleared first). Returns how
    /// many frames were available and, once the decoder reached the end of the file, the sound's length.
    pub fn copy(&self, start: usize, count: usize, out: &mut Vec<f32>) -> (usize, Option<usize>) {
        out.clear();
        let st = self.state.lock();
        let end = st.finished.then_some(st.frontier);
        let stop = start + count;
        let mut at = start;
        let head_frames = st.head.len() / 2;
        if at < head_frames {
            let to = stop.min(head_frames);
            out.extend_from_slice(&st.head[at * 2..to * 2]);
            at = to;
        }
        for b in st.blocks.iter() {
            if b.end() <= at {
                continue;
            }
            if b.start > at || at >= stop {
                break; // a hole (already let go of) or enough
            }
            let from = (at - b.start) * 2;
            let to = ((stop.min(b.end())) - b.start) * 2;
            out.extend_from_slice(&b.data[from..to]);
            at = stop.min(b.end());
        }
        ((at - start).min(count), end)
    }

    /// Tells the decoder where an output is (called by the mixer after each chunk).
    pub fn set_position(&self, out: usize, pos: usize, live: bool) {
        self.pos[out].store(pos as u64, Ordering::Relaxed);
        self.live[out].store(live, Ordering::Relaxed);
    }

    /// The sound loops: start decoding from the beginning again.
    pub fn restart(&self) {
        let mut st = self.state.lock();
        // what was decoded after the head is stale now; the head itself is played at once
        st.blocks.clear();
        st.frontier = st.head.len() / 2;
        st.finished = false;
        self.generation.fetch_add(1, Ordering::SeqCst);
    }

    /// The slowest position among the outputs that still play the sound (None: none does).
    fn slowest(&self) -> Option<usize> {
        (0..2)
            .filter(|&o| self.live[o].load(Ordering::Relaxed))
            .map(|o| self.pos[o].load(Ordering::Relaxed) as usize)
            .min()
    }
}

fn worker(weak: Weak<StreamBuf>, path: PathBuf, first: StreamDecoder) {
    let mut dec = Some(first);
    let mut skip = 0usize; // frames to throw away from the next decoded pieces (the kept head)
    let mut seen = 0u64;
    loop {
        let Some(buf) = weak.upgrade() else { return }; // the sound stopped
        if buf.generation.load(Ordering::SeqCst) != seen {
            // starts over, but the head is kept: that much is skipped when decoding again
            let st = buf.state.lock();
            seen = buf.generation.load(Ordering::SeqCst);
            skip = st.frontier;
            drop(st);
            dec = StreamDecoder::open(&path).ok();
            if dec.is_none() {
                buf.state.lock().finished = true;
            }
            continue;
        }
        let rate = buf.rate().max(1) as f64;
        let (frontier, finished) = {
            let st = buf.state.lock();
            (st.frontier, st.finished)
        };
        let slowest = buf.slowest();
        let target = slowest.unwrap_or(0) + (WINDOW_SECS * rate) as usize;
        let Some(d) = dec.as_mut().filter(|_| !finished && frontier < target) else {
            drop(buf);
            thread::sleep(Duration::from_millis(10));
            continue;
        };
        let result = d.next_block();
        if buf.generation.load(Ordering::SeqCst) != seen {
            continue; // restarted while decoding: this piece is from the old pass
        }
        match result {
            Ok(Some(mut block)) => {
                if skip > 0 {
                    let n = skip.min(block.len() / 2);
                    block.drain(..n * 2);
                    skip -= n;
                    if block.is_empty() {
                        continue;
                    }
                }
                let mut st = buf.state.lock();
                if buf.generation.load(Ordering::SeqCst) != seen {
                    continue; // restarted just now (checked again under the lock)
                }
                let head_max = (HEAD_SECS * rate) as usize * 2;
                // the first seconds go to the head, the rest to the blocks
                if st.frontier * 2 == st.head.len() && st.head.len() < head_max {
                    let n = (head_max - st.head.len()).min(block.len());
                    st.head.extend_from_slice(&block[..n]);
                    st.frontier += n / 2;
                    block.drain(..n);
                }
                if !block.is_empty() {
                    let start = st.frontier;
                    st.frontier += block.len() / 2;
                    match st.blocks.back_mut() {
                        Some(last) if last.data.len() / 2 < BLOCK_FRAMES => last.data.extend_from_slice(&block),
                        _ => st.blocks.push_back(Block { start, data: block }),
                    }
                }
                // let go of what was played
                if let Some(s) = slowest {
                    let keep_from = s.saturating_sub((KEEP_BEHIND_SECS * rate) as usize);
                    while st.blocks.front().is_some_and(|b| b.end() <= keep_from) {
                        st.blocks.pop_front();
                    }
                }
            }
            Ok(None) => buf.state.lock().finished = true,
            Err(e) => {
                log::warn!("{}: decoding stopped: {e}", path.display());
                buf.state.lock().finished = true;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        decode::decode_file,
        mixer::{Mixer, OUT_LOCAL},
    };

    /// A 16-bit stereo WAV at 48 kHz whose samples count up (so any skipped or repeated frame shows).
    fn write_wav(path: &Path, secs: usize) {
        let frames = secs * 48_000;
        let mut b = Vec::new();
        let data = (frames * 4) as u32;
        b.extend_from_slice(b"RIFF");
        b.extend_from_slice(&(36 + data).to_le_bytes());
        b.extend_from_slice(b"WAVEfmt ");
        b.extend_from_slice(&16u32.to_le_bytes());
        b.extend_from_slice(&1u16.to_le_bytes());
        b.extend_from_slice(&2u16.to_le_bytes());
        b.extend_from_slice(&48_000u32.to_le_bytes());
        b.extend_from_slice(&(48_000u32 * 4).to_le_bytes());
        b.extend_from_slice(&4u16.to_le_bytes());
        b.extend_from_slice(&16u16.to_le_bytes());
        b.extend_from_slice(b"data");
        b.extend_from_slice(&data.to_le_bytes());
        for i in 0..frames {
            let v = ((i * 7) % 20_000) as i32 - 10_000;
            b.extend_from_slice(&(v as i16).to_le_bytes());
            b.extend_from_slice(&((-v) as i16).to_le_bytes());
        }
        std::fs::write(path, b).unwrap();
    }

    /// Renders `chunks` chunks of 480 frames; for a stream, waits for the decoder first so nothing stalls.
    fn render(m: &Mixer, st: Option<&Arc<StreamBuf>>, chunks: usize) -> Vec<f32> {
        let mut all = Vec::new();
        let mut buf = vec![0f32; 960];
        let mut tmp = Vec::new();
        for _ in 0..chunks {
            if let Some(st) = st {
                let pos = m.playing_progress().first().map_or(0.0, |p| p.1 as f64 * st.est_frames as f64) as usize;
                for _ in 0..2000 {
                    let (n, end) = st.copy(pos, 1500, &mut tmp);
                    if n >= 1500 || end.is_some() {
                        break;
                    }
                    thread::sleep(Duration::from_millis(1));
                }
            }
            m.render(OUT_LOCAL, &mut buf, 48_000);
            all.extend_from_slice(&buf);
        }
        all
    }

    fn mixer() -> Arc<Mixer> {
        let m = Mixer::new();
        m.set_output_active(OUT_LOCAL, true);
        m
    }

    #[test]
    fn streamed_sound_is_identical_to_the_whole_one() {
        let path = std::env::temp_dir().join("easyboard-stream-test.wav");
        write_wav(&path, 45);
        let whole = Arc::new(decode_file(&path).unwrap());
        let chunks = 45 * 100 + 20;

        let a = mixer();
        a.play("x", whole, 1.0, false);
        let expect = render(&a, None, chunks);

        let b = mixer();
        let st = StreamBuf::open(&path, 45.0).unwrap();
        b.play_stream("x", st.clone(), 1.0, false);
        let got = render(&b, Some(&st), chunks);

        assert_eq!(expect.len(), got.len());
        let bad = expect.iter().zip(&got).position(|(x, y)| (x - y).abs() > 1e-6);
        assert!(bad.is_none(), "first difference at sample {bad:?}");
        assert!(!b.is_playing("x"), "the streamed sound should be over");
        // the decoder let go of what was played: far less than the 45 s file is held
        assert!(st.state.lock().blocks.iter().map(|b| b.data.len()).sum::<usize>() / 2 < 20 * 48_000);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn streamed_sound_loops_like_the_whole_one() {
        let path = std::env::temp_dir().join("easyboard-stream-loop-test.wav");
        write_wav(&path, 25);
        let whole = Arc::new(decode_file(&path).unwrap());
        let chunks = 25 * 100 * 2 + 300; // a bit more than two rounds

        let a = mixer();
        a.play("x", whole, 1.0, true);
        let expect = render(&a, None, chunks);

        let b = mixer();
        let st = StreamBuf::open(&path, 25.0).unwrap();
        b.play_stream("x", st.clone(), 1.0, true);
        let got = render(&b, Some(&st), chunks);

        assert_eq!(expect.len(), got.len());
        let bad = expect.iter().zip(&got).position(|(x, y)| (x - y).abs() > 1e-6);
        if let Some(i) = bad {
            let i = i & !1;
            eprintln!("expect {:?}\ngot    {:?}", &expect[i.saturating_sub(4)..i + 8], &got[i.saturating_sub(4)..i + 8]);
        }
        assert!(bad.is_none(), "first difference at sample {bad:?}");
        let _ = std::fs::remove_file(path);
    }
}
