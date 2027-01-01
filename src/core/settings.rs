//! Settings, volumes, mutes, hotkeys and the lists the UI shows.

use super::*;

impl Core {
    pub fn finish_setup(&self, input: &str, output: &str, mix_mic: bool, virtual_device: &str) {
        {
            let mut cfg = self.cfg.lock();
            cfg.input_device = input.to_string();
            cfg.output_device = output.to_string();
            cfg.mix_mic = mix_mic;
            cfg.virtual_device = virtual_device.to_string();
            cfg.setup_done = true;
            let _ = cfg.save();
        }
        self.start_audio();
        self.bump();
    }

    /// Where the soundboard plays for you ("" = the system's default output).
    pub fn set_output_device(&self, output: &str) {
        {
            let mut cfg = self.cfg.lock();
            if cfg.output_device == output {
                return;
            }
            cfg.output_device = output.to_string();
            let _ = cfg.save();
        }
        self.start_audio();
        self.apply_gains(true);
    }

    pub fn apply_settings(
        &self,
        input: &str,
        mix_mic: bool,
        virtual_device: &str,
        volume_local: f32,
        volume_virtual: f32,
    ) {
        let restart;
        {
            let mut cfg = self.cfg.lock();
            restart = cfg.input_device != input
                || cfg.mix_mic != mix_mic
                || cfg.virtual_device != virtual_device;
            cfg.input_device = input.to_string();
            cfg.mix_mic = mix_mic;
            cfg.virtual_device = virtual_device.to_string();
            cfg.volume_local = volume_local.clamp(0.0, 1.5);
            cfg.volume_virtual = volume_virtual.clamp(0.0, 1.5);
            if restart {
                let _ = cfg.save();
            }
        }
        if !restart {
            self.save_soon();   // (the volume sliders call this while they're dragged)
        }
        if restart {
            self.start_audio();
        }
        self.apply_gains(restart);
    }

    /// Pushes the configured volumes to the mixer / audio backend, honoring the mute state.
    pub(super) fn apply_gains(&self, mic: bool) {
        let (l, v, m) = {
            let c = self.cfg.lock();
            (c.volume_local, c.volume_virtual, c.volume_mic)
        };
        let mu = *self.soft_muted.lock();
        self.mixer.set_output_gain(OUT_LOCAL, if mu[0] { 0.0 } else { l });
        self.mixer.set_output_gain(OUT_VIRTUAL, if mu[1] { 0.0 } else { v });
        self.sync_app_gain();
        if mic {
            audio::set_mic_volume(if mu[2] { 0.0 } else { m });
        }
    }

    /// Routed apps follow the EasyBoard Sink (soundboard) volume and mute, wherever it was muted.
    fn sync_app_gain(&self) {
        let v = self.cfg.lock().volume_virtual;
        audio::apps::set_gain(if self.muted_state()[1] { 0.0 } else { v });
    }

    /// Current mute state [personal, sink, mic]: the real system state where known, else our own.
    pub fn muted_state(&self) -> [bool; 3] {
        let (a, b) = (*self.sys_muted.lock(), *self.soft_muted.lock());
        [a[0] || b[0], a[1] || b[1], a[2] || b[2]]
    }

    /// Keeps `sys_muted` in sync with changes made outside EasyBoard (e.g. in Pavucontrol).
    pub fn start_mute_watcher(self: &Arc<Self>) {
        let core = self.clone();
        std::thread::spawn(move || {
            // only when the sound server reported a change (and every 30 seconds to be safe), where
            // it reports changes; otherwise every time
            let mut seen = None;
            let mut checked = Instant::now().checked_sub(Duration::from_secs(60)).unwrap_or_else(Instant::now);   // (a PC that has run for under a minute has no such time)
            loop {
                std::thread::sleep(Duration::from_millis(700));
                let now = audio::changes();
                if now.is_none() || now != seen || checked.elapsed() > Duration::from_secs(30) {
                    seen = now;
                    checked = Instant::now();
                    if let Some(m) = audio::get_mutes() {
                        *core.sys_muted.lock() = m;
                    }
                }
                core.sync_app_gain();
            }
        });
    }

    /// Downloaded library sounds as JSON [{name, path}], sorted by name.
    pub fn library_json(&self) -> String {
        let v: Vec<serde_json::Value> = crate::library::audio_files()
            .into_iter()
            .map(|p| {
                json!({ "name": crate::library::title_for(&p), "path": p.to_string_lossy() })
            })
            .collect();
        serde_json::to_string(&v).unwrap()
    }

    /// A file moved: sounds on the board that used `old` now point at `new`.
    pub fn repoint_audio(&self, old: &str, new: &str) {
        // Only the audio path changes: the sound keeps its id, name, color, volume and hotkey.
        let norm = |p: &str| {
            let p = p.replace('\\', "/");
            if cfg!(windows) { p.to_lowercase() } else { p }
        };
        let old = norm(old);
        let mut changed = false;
        {
            let mut cfg = self.cfg.lock();
            for snd in cfg.sounds.iter_mut() {
                if norm(&snd.path) == old {
                    snd.path = new.to_string();
                    changed = true;
                }
            }
            if changed {
                let _ = cfg.save();
            }
        }
        if changed {
            self.bump();
        }
    }

    pub fn set_hidden_colors(&self, csv: &str) {
        let mut cfg = self.cfg.lock();
        cfg.hidden_colors = csv.split(',').map(|s| s.trim().to_ascii_lowercase()).filter(|s| !s.is_empty()).collect();
        let _ = cfg.save();
    }

    /// Text for `--list` / `--list-full`.
    pub fn list_text(&self, opt: &str, full: bool) -> Result<String, String> {
        let spec = opt.trim().strip_prefix("sort=").unwrap_or(opt.trim()).to_ascii_lowercase();
        let (key, desc) = match spec.split_once(':') {
            Some((k, d)) => (k.to_string(), matches!(d, "desc" | "rev" | "reverse")),
            None => (spec.clone(), false),
        };
        let mode = match (key.as_str(), desc) {
            ("" | "id", false) => "id_asc",
            ("" | "id", true) => "id_desc",
            ("name" | "az", false) => "az",
            ("name" | "az", true) => "za",
            ("length", false) => "len_asc",
            ("length", true) => "len_desc",
            ("color" | "colour", false) => "color",
            ("color" | "colour", true) => "color_desc",
            ("added", false) => "added_asc",
            ("added", true) => "added_desc",
            ("manual", _) => "manual",
            (other, _) => return Err(format!("unknown sort '{other}' (use id, name, length, color, added or manual; add :desc to reverse)")),
        };
        let (mut sounds, hidden) = {
            let c = self.cfg.lock();
            (c.sounds.clone(), c.hidden_colors.clone())
        };
        self.sort_sounds(&mut sounds, mode);
        if mode == "manual" && desc {
            sounds.reverse();
        }
        if sounds.is_empty() {
            return Ok("No sounds yet.\n".into());
        }
        let color_name = |c: &Option<String>| -> String {
            match c.as_deref().filter(|c| !c.is_empty()) {
                None => "Default".into(),
                Some(c) => TILE_COLORS
                    .iter()
                    .position(|x| x.eq_ignore_ascii_case(c))
                    .map(|i| TILE_COLOR_NAMES[i].to_string())
                    .unwrap_or_else(|| c.to_string()),
            }
        };
        let is_hidden = |c: &Option<String>| {
            let key = c.as_deref().filter(|c| !c.is_empty()).map(|c| c.to_ascii_lowercase()).unwrap_or_else(|| "default".into());
            hidden.contains(&key)
        };
        let wid = sounds.iter().map(|s| s.id.chars().count()).max().unwrap_or(2);
        let wname = sounds.iter().map(|s| s.name.chars().count()).max().unwrap_or(4);
        let wpath = sounds.iter().map(|s| s.path.chars().count()).max().unwrap_or(4);
        let wcol = sounds.iter().map(|s| color_name(&s.color).chars().count()).max().unwrap_or(7);
        let mut out = String::new();
        for s in &sounds {
            if full {
                out.push_str(&format!(
                    "ID: {:<wid$}  Name: {:<wname$}  Audio File: {:<wpath$}  Image: {:<3}  Color: {:<wcol$}  Hidden: {}\n",
                    s.id,
                    s.name,
                    s.path,
                    if s.image.is_some() { "Yes" } else { "No" },
                    color_name(&s.color),
                    if is_hidden(&s.color) { "Yes" } else { "No" },
                ));
            } else {
                out.push_str(&format!("ID: {:<wid$}  Name: {}\n", s.id, s.name));
            }
        }
        Ok(out)
    }

    /// `personal|sink|mic [on|off|toggle]` (default toggle). `on` = muted.
    pub fn mute_cmd(&self, arg: &str) -> Result<String, String> {
        let mut it = arg.split_whitespace();
        let target = it.next().ok_or("usage: --mute personal|sink|mic [on|off|toggle]")?.to_ascii_lowercase();
        let idx = match target.as_str() {
            "personal" | "local" | "own" => 0,
            "sink" | "virtual" | "cable" | "soundboard" => 1,
            "mic" | "microphone" => 2,
            other => return Err(format!("unknown target '{other}' (use personal, sink or mic)")),
        };
        let mode = it.next().unwrap_or("toggle").to_ascii_lowercase();
        let current = self.muted_state()[idx];
        let on = match mode.as_str() {
            "on" | "mute" => true,
            "off" | "unmute" => false,
            "toggle" => !current,
            other => return Err(format!("expected on, off or toggle, got '{other}'")),
        };
        // Real (system level) mute where the platform supports it; otherwise the volume is set to zero.
        if audio::set_mute(idx, on) {
            self.sys_muted.lock()[idx] = on;
            self.soft_muted.lock()[idx] = false;
        } else {
            self.soft_muted.lock()[idx] = on;
        }
        self.apply_gains(true);
        let name = ["Personal volume", "Soundboard", "Microphone"][idx];
        Ok(format!("{name} {}", if on { "muted" } else { "unmuted" }))
    }

    pub fn set_app_hotkeys(&self, stop_all: &str, loop_all: &str, mute_personal: &str, mute_sink: &str, mute_mic: &str) {
        {
            let mut cfg = self.cfg.lock();
            cfg.hotkey_stop_all = stop_all.trim().to_string();
            cfg.hotkey_loop_all = loop_all.trim().to_string();
            cfg.hotkey_mute_personal = mute_personal.trim().to_string();
            cfg.hotkey_mute_sink = mute_sink.trim().to_string();
            cfg.hotkey_mute_mic = mute_mic.trim().to_string();
            let _ = cfg.save();
        }
        self.bump();
    }

    pub fn set_mic_volume(&self, v: f32) {
        let v = v.clamp(0.0, 1.5);
        {
            self.cfg.lock().volume_mic = v;
        }
        self.save_soon();
        self.apply_gains(true);
    }
}
