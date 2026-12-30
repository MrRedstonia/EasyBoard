use std::{fs::File, path::Path};
use symphonia::core::{
    audio::SampleBuffer, codecs::DecoderOptions, errors::Error, formats::FormatOptions,
    io::MediaSourceStream, meta::MetadataOptions, probe::Hint,
};

/// A fully decoded clip: interleaved stereo f32 at the file's own sample rate.
pub struct Decoded {
    pub samples: Vec<f32>,
    pub rate: u32,
}

impl Decoded {
    pub fn frames(&self) -> usize {
        self.samples.len() / 2
    }
    pub fn bytes(&self) -> usize {
        self.samples.len() * 4
    }
}

/// Duration in seconds from the container header, without decoding. None if unknown.
pub fn probe_duration(path: &Path) -> Option<f64> {
    let file = File::open(path).ok()?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let probed = symphonia::default::get_probe()
        .format(&hint, mss, &FormatOptions::default(), &MetadataOptions::default())
        .ok()?;
    let track = probed
        .format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != symphonia::core::codecs::CODEC_TYPE_NULL)?;
    let mut frames = track.codec_params.n_frames?;
    let rate = track.codec_params.sample_rate?;
    // Some WAV files (written while recording, or by a program that could not go back and fix the header) claim a huge
    // length (2^30 frames and the like). Raw samples take as many bytes as they take, so the file's size caps it.
    let codec = track.codec_params.codec;
    let raw = symphonia::default::get_codecs().get_codec(codec).is_some_and(|d| d.short_name.starts_with("pcm_"));
    if raw {
        let bits = track.codec_params.bits_per_sample.or(track.codec_params.bits_per_coded_sample);
        if let (Some(bits), Some(ch), Ok(len)) = (bits, track.codec_params.channels, std::fs::metadata(path).map(|m| m.len())) {
            let per_frame = (ch.count() as u64 * u64::from(bits).div_ceil(8)).max(1);
            frames = frames.min(len / per_frame);
        }
    }
    Some(frames as f64 / rate as f64)
}

/// Decodes a file piece by piece (a packet at a time), for sounds too long to keep decoded as a whole.
pub struct StreamDecoder {
    format: Box<dyn symphonia::core::formats::FormatReader>,
    decoder: Box<dyn symphonia::core::codecs::Decoder>,
    track_id: u32,
    sbuf: Option<SampleBuffer<f32>>,
    /// Sample rate of the sound.
    pub rate: u32,
}

impl StreamDecoder {
    pub fn open(path: &Path) -> Result<Self, String> {
        let file = File::open(path).map_err(|e| tr!("cannot open %1: %2", path.display(), e))?;
        let mss = MediaSourceStream::new(Box::new(file), Default::default());

        let mut hint = Hint::new();
        if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
            hint.with_extension(ext);
        }

        let probed = symphonia::default::get_probe()
            .format(&hint, mss, &FormatOptions::default(), &MetadataOptions::default())
            .map_err(|e| tr!("unsupported or corrupt audio file: %1", e))?;
        let format = probed.format;

        let track = format
            .tracks()
            .iter()
            .find(|t| t.codec_params.codec != symphonia::core::codecs::CODEC_TYPE_NULL)
            .ok_or_else(|| tr!("no audio track found"))?;
        let track_id = track.id;
        let rate = track.codec_params.sample_rate.unwrap_or(44_100);

        let decoder = symphonia::default::get_codecs()
            .make(&track.codec_params, &DecoderOptions::default())
            .map_err(|e| tr!("unsupported codec: %1", e))?;
        Ok(Self { format, decoder, track_id, sbuf: None, rate })
    }

    /// The next piece as interleaved stereo f32 (mono is doubled); `None` at the end of the file.
    pub fn next_block(&mut self) -> Result<Option<Vec<f32>>, String> {
        loop {
            let packet = match self.format.next_packet() {
                Ok(p) => p,
                Err(Error::IoError(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => return Ok(None),
                Err(Error::ResetRequired) => return Ok(None),
                Err(e) => return Err(e.to_string()),
            };
            if packet.track_id() != self.track_id {
                continue;
            }
            match self.decoder.decode(&packet) {
                Ok(buf) => {
                    let spec = *buf.spec();
                    self.rate = spec.rate;
                    let channels = spec.channels.count().max(1);
                    if self.sbuf.as_ref().is_none_or(|s| s.capacity() < buf.capacity()) {
                        self.sbuf = Some(SampleBuffer::<f32>::new(buf.capacity() as u64, spec));
                    }
                    let sb = self.sbuf.as_mut().unwrap();
                    sb.copy_interleaved_ref(buf);
                    let mut out = Vec::with_capacity(sb.samples().len() / channels * 2);
                    for frame in sb.samples().chunks_exact(channels) {
                        out.push(frame[0]);
                        out.push(if channels > 1 { frame[1] } else { frame[0] });
                    }
                    return Ok(Some(out));
                }
                Err(Error::DecodeError(_)) => continue, // skip a bad packet
                Err(e) => return Err(e.to_string()),
            }
        }
    }
}

pub fn decode_file(path: &Path) -> Result<Decoded, String> {
    let mut d = StreamDecoder::open(path)?;
    // room for the whole file up front: a very long one would otherwise be copied again at every doubling
    let mut out: Vec<f32> = Vec::with_capacity(probe_duration(path).map_or(0, |s| (s * d.rate as f64 * 2.0) as usize).min(1 << 30));
    while let Some(block) = d.next_block()? {
        out.extend_from_slice(&block);
    }
    if out.is_empty() {
        return Err(tr!("file contains no audio"));
    }
    Ok(Decoded { samples: out, rate: d.rate })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A 16-bit stereo 48 kHz WAV of `secs` seconds whose header claims `claimed` bytes of samples.
    fn wav(path: &Path, secs: usize, claimed: u32) {
        let data = secs * 48_000 * 4;
        let mut b = Vec::new();
        b.extend_from_slice(b"RIFF");
        b.extend_from_slice(&(if claimed == u32::MAX { u32::MAX } else { claimed + 36 }).to_le_bytes());
        b.extend_from_slice(b"WAVEfmt ");
        b.extend_from_slice(&16u32.to_le_bytes());
        b.extend_from_slice(&1u16.to_le_bytes());
        b.extend_from_slice(&2u16.to_le_bytes());
        b.extend_from_slice(&48_000u32.to_le_bytes());
        b.extend_from_slice(&(48_000u32 * 4).to_le_bytes());
        b.extend_from_slice(&4u16.to_le_bytes());
        b.extend_from_slice(&16u16.to_le_bytes());
        b.extend_from_slice(b"data");
        b.extend_from_slice(&claimed.to_le_bytes());
        b.resize(b.len() + data, 0);
        std::fs::write(path, b).unwrap();
    }

    #[test]
    fn a_wav_header_that_claims_too_much_is_cut_to_the_file() {
        let path = std::env::temp_dir().join("easyboard-probe-test.wav");
        wav(&path, 30, 4_294_967_295);
        let secs = probe_duration(&path).unwrap();
        assert!((secs - 30.0).abs() < 0.01, "{secs}");
        wav(&path, 30, 30 * 48_000 * 4);
        let secs = probe_duration(&path).unwrap();
        assert!((secs - 30.0).abs() < 0.01, "{secs}");
        let _ = std::fs::remove_file(path);
    }
}
