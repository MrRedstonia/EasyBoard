//! The sound editor side of the core: opening, effects, recording, previews and saving.

use super::*;

/// Clips shorter than this are opened and rendered on the spot; longer ones on a worker thread.
const SYNC_SECONDS: f64 = 90.0;

impl Core {
    /// Opens a file in the editor; returns the editor state as JSON. A long file or a video opens on a worker
    /// thread: the answer is then {"busy":true} and `editor_load_poll` gives the state when it is ready.
    pub fn editor_load(self: &Arc<Self>, path: &str) -> Result<String, String> {
        let short = !crate::fx::is_video(Path::new(path))
            && crate::decode::probe_duration(Path::new(path)).is_some_and(|d| d < SYNC_SECONDS);
        if short {
            return self.editor_open(path, None);
        }
        let gen = self.load_job.begin();
        let core = self.clone();
        let path = path.to_string();
        std::thread::spawn(move || {
            let out = match core.editor_open(&path, Some(gen)) {
                Ok(j) => j,
                Err(e) => json!({ "error": e }).to_string(),
            };
            core.load_job.finish(gen, out);
        });
        Ok(json!({ "busy": true }).to_string())
    }

    fn editor_open(&self, path: &str, gen: Option<u64>) -> Result<String, String> {
        let (audio, temp) = crate::fx::audio_source(path)?;
        let forget = |temp: &Option<std::path::PathBuf>| {
            if let Some(t) = temp {
                let _ = std::fs::remove_file(t);
            }
        };
        let data = match self.load(&audio) {
            Ok(d) => d,
            Err(e) => {
                forget(&temp);
                return Err(e);
            }
        };
        if gen.is_some_and(|g| !self.load_job.current(g)) {
            forget(&temp);
            return Err("cancelled".into());
        }
        let mut s = self.editor.lock();
        s.open(data, path, temp);
        Ok(s.state(0.0, 1.0).to_string())
    }

    /// "busy", "idle", or the finished editor state (JSON) of a background `editor_load`.
    pub fn editor_load_poll(&self) -> String {
        self.load_job.poll()
    }

    /// Empties the editor.
    pub fn editor_new(&self) -> String {
        self.mixer.stop("_preview");
        let mut s = self.editor.lock();
        s.clear();
        s.state(0.0, 1.0).to_string()
    }

    /// One structural edit (see `Session::edit`); returns the new editor state or {"error": ...}.
    pub fn editor_edit(&self, op: &str, a: f64, b: f64, arg: f64, start: f64, end: f64) -> String {
        self.mixer.stop("_preview");
        let mut s = self.editor.lock();
        match s.edit(op, a, b, arg, start, end) {
            Ok((ns, ne)) => s.state(ns, ne).to_string(),
            Err(e) => json!({ "error": e }).to_string(),
        }
    }

    /// Bakes the selection's effects into the audio; the track-wide ones stay pending.
    pub fn editor_apply_fx(&self, p: fx::Params, sel: Option<fx::SelFx>) -> String {
        self.mixer.stop("_preview");
        let Some(sel) = sel else {
            return json!({ "error": tr!("Select a part of the audio first.") }).to_string();
        };
        let mut s = self.editor.lock();
        match s.apply_fx((p.start, p.end), sel) {
            Ok((ns, ne)) => s.state(ns, ne).to_string(),
            Err(e) => json!({ "error": e }).to_string(),
        }
    }

    /// Plays the edited version through the mixer (id "_preview"), starting `offset` (0..1) into it. Returns
    /// Ok(true) when a long clip is being rendered on a worker thread (`editor_preview_poll` says when it plays).
    pub fn editor_preview(self: &Arc<Self>, p: fx::Params, sel: Option<fx::SelFx>, offset: f64, looping: bool, whole: bool) -> Result<bool, String> {
        let data = self.editor.lock().data().ok_or_else(|| tr!("There is nothing to play."))?;
        self.mixer.stop("_preview");
        self.preview_job.cancel();
        if data.frames() as f64 / data.rate.max(1) as f64 >= SYNC_SECONDS {
            let gen = self.preview_job.begin();
            let core = self.clone();
            std::thread::spawn(move || {
                let out = match core.render_preview(&data, &p, sel, offset, looping, whole, Some(gen)) {
                    Ok(()) => "ok".to_string(),
                    Err(e) => e,
                };
                core.preview_job.finish(gen, out);
            });
            return Ok(true);
        }
        self.render_preview(&data, &p, sel, offset, looping, whole, None)?;
        Ok(false)
    }

    #[allow(clippy::too_many_arguments)]
    fn render_preview(&self, data: &Decoded, p: &fx::Params, sel: Option<fx::SelFx>, offset: f64, looping: bool, whole: bool, gen: Option<u64>) -> Result<(), String> {
        // With a selection only that part (inside the crop) is played, unless `whole`: then the whole crop.
        let out = fx::render(data, p, sel, !whole)?;
        if gen.is_some_and(|g| !self.preview_job.current(g)) {
            return Err("cancelled".into());
        }
        *self.preview_secs.lock() = out.frames() as f64 / out.rate.max(1) as f64;
        // Only you hear the preview, never the "EasyBoard Sink" / "EasyBoard Mic" inputs.
        self.mixer.play_local_from("_preview", Arc::new(out), 1.0, looping, offset);
        Ok(())
    }

    /// "busy", "idle", "ok" or an error message, for a background `editor_preview`.
    pub fn editor_preview_poll(&self) -> String {
        self.preview_job.poll()
    }

    /// Length in seconds of what the last preview plays (for a smooth playhead).
    pub fn editor_preview_secs(&self) -> f64 {
        *self.preview_secs.lock()
    }

    pub fn editor_record_start(&self) -> Result<(), String> {
        let mut r = self.recorder.lock();
        if r.is_some() {
            return Err(tr!("Already recording."));
        }
        self.mixer.stop("_preview");
        let dev = self.cfg.lock().mic_name().to_string();
        *r = Some(audio::start_recording(&dev));
        Ok(())
    }

    /// {"recording": bool, "seconds": f, "level": 0..1, "error": ""}
    pub fn editor_record_info(&self) -> String {
        match self.recorder.lock().as_ref() {
            Some(r) => json!({ "recording": true, "seconds": r.seconds(), "level": r.level(), "peaks": r.peaks(300), "error": r.error() }).to_string(),
            None => json!({ "recording": false, "seconds": 0.0, "level": 0.0, "error": "" }).to_string(),
        }
    }

    /// Stops the recording and inserts it at fraction `at` (or makes it the audio when the editor
    /// is empty). Returns the new editor state or {"error": ...}.
    pub fn editor_record_stop(&self, at: f64, start: f64, end: f64) -> String {
        let Some(rec) = self.recorder.lock().take() else {
            return json!({ "error": tr!("Not recording.") }).to_string();
        };
        match rec.finish() {
            Ok(audio) => {
                let mut s = self.editor.lock();
                let (ns, ne) = s.insert_audio(&audio, at, start, end);
                s.state(ns, ne).to_string()
            }
            Err(e) => json!({ "error": e }).to_string(),
        }
    }

    pub fn editor_stop_record_discard(&self) {
        if let Some(r) = self.recorder.lock().take() {
            let _ = r.finish();
        }
    }

    /// Sound library preview: plays a file on your own output only (id "_lib").
    pub fn play_library_preview(&self, path: &str) -> Result<(), String> {
        let data = self.load(path)?;
        self.mixer.stop("_lib");
        self.mixer.play_local("_lib", data, 1.0);
        Ok(())
    }

    pub fn stop_library_preview(&self) {
        self.mixer.stop("_lib");
    }

    pub fn editor_stop_preview(&self) {
        self.preview_job.cancel();
        self.mixer.stop("_preview");
    }

    /// Saves the edited audio. `dest` empty: replace the original, in its own format when
    /// that can be written (WAV always; others need ffmpeg), otherwise as "<name>.wav" next to
    /// it, and board sounds using the old file are repointed. `dest` given: write a copy there
    /// (format from its extension) and leave everything else alone.
    pub fn editor_save(&self, p: fx::Params, sel: Option<fx::SelFx>, dest: &str, format: &str) -> Result<String, String> {
        let (data, path, video) = {
            let s = self.editor.lock();
            (s.data().ok_or_else(|| tr!("There is nothing to save."))?, s.path.clone(), s.is_video())
        };
        let path = path.as_str();
        if video && dest.trim().is_empty() {
            return Err(tr!("A video can't be replaced. Use \"Save as Copy\"."));
        }
        if path.is_empty() && dest.trim().is_empty() {
            return Err(tr!("This audio has no file yet. Use \"Save as Copy\"."));
        }
        let src = Path::new(path);
        let out = fx::render(&data, &p, sel, false)?;
        let copy = !dest.trim().is_empty();

        let target = if copy {
            let mut t = std::path::PathBuf::from(dest.trim());
            if t.extension().is_none() {
                t.set_extension("wav");
            }
            t
        } else {
            let src_ext = src.extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase();
            let writable = |e: &str| e == "wav" || (fx::FORMATS.contains(&e) && fx::ffmpeg_available());
            let want = format.trim().trim_start_matches('.').to_ascii_lowercase();
            if want.is_empty() || want == src_ext {
                if writable(&src_ext) {
                    src.to_path_buf()
                } else {
                    let t = src.with_extension("wav");
                    if t.exists() {
                        return Err(tr!("%1 already exists; use \"Save as Copy\" instead", t.display()));
                    }
                    t
                }
            } else {
                if !writable(&want) {
                    return Err(tr!("Saving as .%1 needs ffmpeg, which was not found.", want));
                }
                let t = src.with_extension(&want);
                if t.exists() {
                    return Err(tr!("%1 already exists; use \"Save as Copy\" instead", t.display()));
                }
                t
            }
        };
        fx::write_audio(&target, &out)?;

        if !copy {
            let new_path = target.to_string_lossy().to_string();
            if new_path != path {
                // another format: every sound that used the file now uses the new one
                let norm = |p: &str| p.replace('\\', "/");
                {
                    let mut cfg = self.cfg.lock();
                    for s in cfg.sounds.iter_mut().filter(|s| norm(&s.path) == norm(path)) {
                        s.path = new_path.clone();
                    }
                    let _ = cfg.save();
                }
                let _ = std::fs::remove_file(path);
                crate::library::mark_edited(path);
                crate::library::file_converted(path, &new_path);
            } else {
                crate::library::mark_edited(path);
            }
            {
                let mut c = self.cache.lock();
                if let Some(old) = c.map.remove(path) {
                    c.bytes -= old.data.bytes();
                }
            }
            self.durations.lock().clear();
            self.bump();
        }
        Ok(target.display().to_string())
    }
}
