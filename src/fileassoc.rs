//! Makes EasyBoard the program that opens `.ebtheme` files (theme files), so a double click in the file manager
//! offers to install the theme. Best effort, and quiet: nothing here is worth stopping the app for.
//!
//! * Linux: the packages (.deb, .rpm, AUR) bring a mime type and a launcher that lists it. For everything else (AppImage,
//!   tar.gz, `cargo install`) EasyBoard writes the same two files for the user, once, and tells the desktop about them.
//! * Windows: the installer registers the extension (see easyboard.iss).
//! * macOS: the app bundle declares the file type in its Info.plist (see build-app.sh); the open event arrives in cpp/shim.cpp.

/// The mime type of a theme file (a zip archive with a theme.xml in it).
#[cfg(any(target_os = "linux", test))]
pub const MIME_XML: &str = include_str!("../packaging/linux/easyboard-mime.xml");

/// The user's own launcher: `exe` is what to run (the AppImage itself, when running from one).
#[cfg(any(target_os = "linux", test))]
fn desktop_entry(exe: &str) -> String {
    format!(
        "[Desktop Entry]\nType=Application\nName=EasyBoard\nComment=Soundboard with a virtual microphone input\n\
         Exec=\"{exe}\" %f\nIcon=easyboard\nTerminal=false\nCategories=AudioVideo;Audio;\nStartupWMClass=easyboard\n\
         MimeType=application/x-ebtheme;\n"
    )
}

#[cfg(target_os = "linux")]
pub fn register() {
    use std::{fs, path::Path, process::Command};
    // installed as a package: the system already knows
    if Path::new("/usr/share/mime/packages/easyboard.xml").exists() && Path::new("/usr/share/applications/easyboard.desktop").exists() {
        return;
    }
    let Some(dirs) = directories::BaseDirs::new() else { return };
    let data = dirs.data_dir();
    let exe = std::env::var("APPIMAGE")
        .ok()
        .filter(|a| Path::new(a).is_file())
        .or_else(|| std::env::current_exe().ok().map(|e| e.to_string_lossy().into_owned()));
    let Some(exe) = exe else { return };

    // writes a file only when it differs, and says whether it did
    let put = |path: &Path, text: &[u8]| -> bool {
        if fs::read(path).ok().as_deref() == Some(text) {
            return false;
        }
        if let Some(p) = path.parent() {
            let _ = fs::create_dir_all(p);
        }
        fs::write(path, text).is_ok()
    };
    let mime_changed = put(&data.join("mime/packages/easyboard.xml"), MIME_XML.as_bytes());
    let icon_changed = put(&data.join("icons/hicolor/512x512/apps/easyboard.png"), crate::ui::backend::app_icon_bytes());
    let desk_changed = put(&data.join("applications/easyboard.desktop"), desktop_entry(&exe).as_bytes());
    let quiet = |prog: &str, args: &[&str]| {
        let _ = Command::new(prog)
            .args(args)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .status();
    };
    if mime_changed {
        quiet("update-mime-database", &[&data.join("mime").to_string_lossy()]);
    }
    if desk_changed {
        quiet("update-desktop-database", &[&data.join("applications").to_string_lossy()]);
    }
    if icon_changed {
        quiet("gtk-update-icon-cache", &["-f", "-t", &data.join("icons/hicolor").to_string_lossy()]);
    }
    if mime_changed || desk_changed {
        quiet("xdg-mime", &["default", "easyboard.desktop", "application/x-ebtheme"]);
    }
}

#[cfg(not(target_os = "linux"))]
pub fn register() {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_mime_type_and_the_launcher_agree() {
        assert!(MIME_XML.contains("application/x-ebtheme") && MIME_XML.contains("*.ebtheme"));
        let d = desktop_entry("/opt/EasyBoard.AppImage");
        assert!(d.contains("Exec=\"/opt/EasyBoard.AppImage\" %f"));
        assert!(d.contains("MimeType=application/x-ebtheme;"));
        let packaged = include_str!("../packaging/easyboard.desktop");
        assert!(packaged.contains("MimeType=application/x-ebtheme;") && packaged.contains("%f"));
    }
}
