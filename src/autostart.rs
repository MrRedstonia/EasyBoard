//! "Launch on startup" for each platform. Best effort: failures are reported to the UI. With "Start
//! minimized on startup" the entry starts EasyBoard with `-n` (in the tray), so only that launch starts
//! minimized: opened by hand, the window always shows.

#[cfg(any(target_os = "linux", target_os = "macos"))]
use std::fs;
use std::path::PathBuf;

fn exe() -> Result<PathBuf, String> {
    // an AppImage runs from a temporary mount that is gone after it ends: the entry has to start the AppImage file itself
    #[cfg(target_os = "linux")]
    if let Some(image) = std::env::var_os("APPIMAGE").map(PathBuf::from).filter(|p| p.is_file()) {
        return Ok(image);
    }
    std::env::current_exe().map_err(|e| e.to_string())
}

#[cfg(target_os = "linux")]
pub fn set(enabled: bool, minimized: bool) -> Result<(), String> {
    let dir = directories::BaseDirs::new()
        .map(|d| d.config_dir().join("autostart"))
        .ok_or_else(|| tr!("no config directory"))?;
    let file = dir.join("easyboard.desktop");
    if !enabled {
        let _ = fs::remove_file(file);
        return Ok(());
    }
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let text = format!(
        "[Desktop Entry]\nType=Application\nName=EasyBoard\nComment=Soundboard with a virtual microphone input\n\
         Exec=\"{}\"{}\nIcon=easyboard\nTerminal=false\nX-GNOME-Autostart-enabled=true\n",
        exe()?.display(),
        if minimized { " -n" } else { "" }
    );
    fs::write(file, text).map_err(|e| e.to_string())
}

#[cfg(target_os = "windows")]
pub fn set(enabled: bool, minimized: bool) -> Result<(), String> {
    extern "C" {
        fn easyboard_run_at_login(enabled: bool, exe: *const std::os::raw::c_char, minimized: bool) -> bool;
    }
    let exe = std::ffi::CString::new(exe()?.to_string_lossy().as_bytes()).map_err(|e| e.to_string())?;
    if unsafe { easyboard_run_at_login(enabled, exe.as_ptr(), minimized) } {
        Ok(())
    } else {
        Err(tr!("could not write to the registry"))
    }
}

#[cfg(target_os = "macos")]
pub fn set(enabled: bool, minimized: bool) -> Result<(), String> {
    let dir = directories::BaseDirs::new()
        .map(|d| d.home_dir().join("Library/LaunchAgents"))
        .ok_or_else(|| tr!("no home directory"))?;
    let file = dir.join("com.mrredstonia.easyboard.plist");
    // "launchctl enable/disable" updates the system's own list of login items too (just deleting the
    // file can leave the entry showing up in System Settings). They never start or stop the app.
    let uid = std::process::Command::new("id")
        .arg("-u")
        .output()
        .ok()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .filter(|u| !u.is_empty());
    let launchctl = |verb: &str| {
        if let Some(uid) = &uid {
            let _ = std::process::Command::new("launchctl")
                .arg(verb)
                .arg(format!("gui/{uid}/com.mrredstonia.easyboard"))
                .output();
        }
    };
    if !enabled {
        launchctl("disable");
        let _ = fs::remove_file(file);
        return Ok(());
    }
    launchctl("enable");
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    // Through LaunchServices (`open`), as when you open EasyBoard yourself: launchd running the
    // program inside the app directly can be refused by macOS for an app that isn't notarized.
    let exe = exe()?;
    let xml = |p: &std::path::Path| p.display().to_string().replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;");
    let args = match exe.ancestors().find(|p| p.extension().map_or(false, |e| e == "app")) {
        Some(app) => format!(
            "<string>/usr/bin/open</string>{}<string>-a</string><string>{}</string>{}",
            // -g: not brought to the front (a minimized start stays in the menu bar)
            if minimized { "<string>-g</string>" } else { "" },
            xml(app),
            if minimized { "<string>--args</string><string>-n</string>" } else { "" }
        ),
        None => format!("<string>{}</string>{}", xml(&exe), if minimized { "<string>-n</string>" } else { "" }),
    };
    let text = format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict>\n\
         <key>Label</key><string>com.mrredstonia.easyboard</string>\n\
         <key>ProgramArguments</key><array>{}</array>\n\
         <key>RunAtLoad</key><true/>\n</dict></plist>\n",
        args
    );
    fs::write(file, text).map_err(|e| e.to_string())
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    #[test]
    fn an_appimage_starts_from_its_own_file() {
        let image = std::env::temp_dir().join(format!("easyboard-autostart-test-{}.AppImage", std::process::id()));
        std::fs::write(&image, "x").unwrap();
        std::env::set_var("APPIMAGE", &image);
        assert_eq!(super::exe().unwrap(), image);
        std::env::remove_var("APPIMAGE");
        assert_eq!(super::exe().unwrap(), std::env::current_exe().unwrap());
        let _ = std::fs::remove_file(image);
    }
}
