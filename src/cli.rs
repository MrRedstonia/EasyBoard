use clap::Parser;

/// EasyBoard - soundboard with a virtual microphone input.
#[derive(Parser, Debug, Default, Clone)]
#[command(
    name = "easyboard",
    version,
    author = "MrRedstonia <contact@mrredstonia.com>",
    about = "EasyBoard - soundboard with a virtual microphone input"
)]
pub struct Cli {
    /// Runs in the tray without UI.
    #[arg(short = 'n', long = "no-gui")]
    pub no_gui: bool,

    /// Plays sound by unique ID (e.g., 00, 01).
    #[arg(short = 'p', long = "play", value_name = "ID")]
    pub play: Vec<String>,

    /// Loop control: `-l on|off|toggle` for every sound, or `-l ID on|off|toggle` for one.
    #[arg(
        short = 'l',
        long = "loop",
        value_names = ["on|off|toggle|ID", "on|off|toggle"],
        num_args = 1..=2,
        action = clap::ArgAction::Append
    )]
    pub loop_arg: Vec<String>,

    /// Volume: `-v personal|sink|mic [VALUE]`. VALUE is a percentage: `50` sets it, `+10` raises,
    /// `-10` lowers; without VALUE the current volume is printed.
    #[arg(
        short = 'v',
        long = "volume",
        value_names = ["personal|sink|mic", "[+|-]PERCENT"],
        num_args = 1..=2,
        allow_hyphen_values = true,
        action = clap::ArgAction::Append
    )]
    pub volume: Vec<String>,

    /// Mute: `--mute personal|sink|mic [on|off|toggle]` (default toggle).
    #[arg(
        long = "mute",
        value_names = ["personal|sink|mic", "on|off|toggle"],
        num_args = 1..=2,
        action = clap::ArgAction::Append
    )]
    pub mute: Vec<String>,

    /// Lists every sound ("ID / Name"), sorted by ID. Options: `full` (also audio file, image, color and
    /// whether the color is hidden) and `sort=KEY` (id, name, length, color, added or manual; add `:desc`
    /// to reverse), e.g. `--list full sort=name`.
    #[arg(long = "list", value_name = "full|sort=KEY", num_args = 0..=2)]
    pub list: Option<Vec<String>>,

    /// For theme makers: checks a theme (a folder, .ebtheme or .zip) and lists what is wrong with it.
    #[arg(long = "check-theme", value_name = "PATH", hide = true)]
    pub check_theme: Option<String>,

    /// Stops all playing audio.
    #[arg(short = 's', long = "stop")]
    pub stop: bool,

    /// A theme file (.ebtheme, or the older .zip) to open: what a double click on one in the file manager runs. It only
    /// shows the install prompt in the window (themes are installed in the app), so it isn't listed in the help.
    #[arg(value_name = "THEME_FILE", hide = true)]
    pub files: Vec<String>,
}

impl Cli {
    /// The theme files given on the command line, as full paths.
    pub fn theme_files(&self) -> Vec<String> {
        self.files
            .iter()
            .map(|f| {
                std::fs::canonicalize(f)
                    .or_else(|_| std::env::current_dir().map(|d| d.join(f)))
                    .unwrap_or_else(|_| f.into())
                    .to_string_lossy()
                    .trim_start_matches(r"\\?\")
                    .to_string()
            })
            .collect()
    }

    /// The actions as IPC command lines, in a sensible order
    /// (loop settings first, then stop, then plays).
    pub fn commands(&self) -> Result<Vec<String>, String> {
        let mode = |m: &str| -> Result<String, String> {
            match m.to_ascii_lowercase().as_str() {
                v @ ("on" | "off" | "toggle") => Ok(v.to_string()),
                _ => Err(format!("expected on, off or toggle, got '{m}'")),
            }
        };
        let is_mode = |m: &str| ["on", "off", "toggle"].contains(&m.to_ascii_lowercase().as_str());
        let mut v = Vec::new();
        let mut it = self.loop_arg.iter();
        while let Some(a) = it.next() {
            if is_mode(a) {
                v.push(format!("loop {}", mode(a)?));
            } else {
                match it.next() {
                    Some(m) => v.push(format!("loop {a} {}", mode(m)?)),
                    None => {
                        return Err(format!("--loop {a}: a sound ID needs on, off or toggle (e.g. -l {a} toggle)"))
                    }
                }
            }
        }
        let numeric = |t: &str| {
            let t = t.trim_end_matches('%');
            let t = t.strip_prefix(['+', '-']).unwrap_or(t);
            !t.is_empty() && t.parse::<f32>().is_ok()
        };
        let mut it = self.volume.iter().peekable();
        while let Some(target) = it.next() {
            match it.peek() {
                Some(val) if numeric(val) => {
                    let val = it.next().unwrap();
                    v.push(format!("volume {target} {val}"));
                }
                _ => v.push(format!("volume {target}")),
            }
        }
        let mut it = self.mute.iter().peekable();
        while let Some(target) = it.next() {
            match it.peek() {
                Some(m) if is_mode(m) => {
                    let m = it.next().unwrap();
                    v.push(format!("mute {target} {}", m.to_ascii_lowercase()));
                }
                _ => v.push(format!("mute {target}")),
            }
        }
        if self.stop {
            v.push("stop".into());
        }
        v.extend(self.play.iter().map(|id| format!("play {id}")));
        Ok(v)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_theme_file_is_taken_as_a_file_not_a_command() {
        let cli = Cli::try_parse_from(["easyboard", "My Theme.ebtheme"]).unwrap();
        assert_eq!(cli.files, vec!["My Theme.ebtheme".to_string()]);
        assert!(cli.commands().unwrap().is_empty());
        assert!(cli.theme_files()[0].ends_with("My Theme.ebtheme"));
        let cli = Cli::try_parse_from(["easyboard", "-p", "01", "a.zip"]).unwrap();
        assert_eq!(cli.commands().unwrap(), vec!["play 01".to_string()]);
        assert_eq!(cli.files.len(), 1);
    }
}
