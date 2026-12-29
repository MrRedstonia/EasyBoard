use cxx_qt_build::{CxxQtBuilder, QmlModule};

fn main() {
    // Windows: embed the app icon (assets/app_icon.ico) and version info into easyboard.exe.
    #[cfg(windows)]
    {
        let mut res = winresource::WindowsResource::new();
        res.set_icon("assets/app_icon.ico");
        res.set("ProductName", "EasyBoard");
        res.set("FileDescription", "EasyBoard");
        res.set("CompanyName", "MrRedstonia");
        if let Err(e) = res.compile() {
            println!("cargo:warning=could not embed the Windows icon: {e}");
        }
    }
    println!("cargo:rerun-if-changed=assets/app_icon.ico");

    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();

    // App routing on macOS (Core Audio process taps): Objective-C++ with ARC, built on its own
    // so the flags don't reach the C++ shim.
    if target_os == "macos" {
        cc::Build::new()
            .cpp(true)
            .file("cpp/apptap_mac.mm")
            .file("cpp/mac_app.mm")
            .flag("-fobjc-arc")
            .flag("-std=c++17")
            .compile("easyboard_apptap");
        for fw in ["CoreAudio", "AppKit", "Foundation", "ImageIO", "CoreGraphics", "CoreFoundation"] {
            println!("cargo:rustc-link-lib=framework={fw}");
        }
    }
    // pictures through the Windows Imaging Component (cpp/shim.cpp)
    if target_os == "windows" {
        for lib in ["windowscodecs", "ole32"] {
            println!("cargo:rustc-link-lib={lib}");
        }
    }
    println!("cargo:rerun-if-changed=cpp/apptap_mac.mm");
    println!("cargo:rerun-if-changed=cpp/mac_app.mm");
    println!("cargo:rerun-if-changed=cpp/apptap_win.cpp");

    compile_translations();

    CxxQtBuilder::new()
        .qt_module("Quick")
        .qt_module("QuickControls2")
        .qt_module("Widgets")
        .qt_module("Network")
        .qml_module(QmlModule {
            uri: "EasyBoard",
            version_major: 1,
            version_minor: 0,
            rust_files: &["src/ui/backend.rs"],
            qml_files: &[
                "qml/Main.qml",
                "qml/Migration.qml",
                "qml/FrostSurface.qml",
                "qml/SetupWizard.qml",
                "qml/BoardPage.qml",
                "qml/SoundTile.qml",
                "qml/EditorPanel.qml",
                "qml/SettingsPage.qml",
                "qml/EbButton.qml",
                "qml/DockRound.qml",
                "qml/EbLabel.qml",
                "qml/EbTitleBar.qml",
                "qml/EbTip.qml",
                "qml/EbResizeEdges.qml",
                "qml/EbText.qml",
                "qml/EbField.qml",
                "qml/EbCombo.qml",
                "qml/EbSlider.qml",
                "qml/EbSwitch.qml",
                "qml/RoundedImage.qml",
                "qml/StudioPage.qml",
                "qml/EbScrollBar.qml",
                "qml/EbWheel.qml",
                "qml/EbHotkey.qml",
                "qml/TrayMenu.qml",
                "qml/EbAudioPicker.qml",
                "qml/LibraryPage.qml",
                "qml/AppRoutingPage.qml",
                "qml/Wallpaper.qml",
                "qml/ThemesPage.qml",
                "qml/ThemeSlot.qml",
                "qml/EbFileDialog.qml",
                "qml/ThemeSurface.qml",
                "qml/Shadow.qml",
                "qml/Sheen.qml",
                "qml/Rim.qml",
                "qml/LiquidPopup.qml",
                "qml/EbPopupBackground.qml",
                "qml/ReleaseNotesPopup.qml",
                "qml/UpdateDialog.qml",
                "qml/EbPlainWindow.qml",
            ],
            qrc_files: &["qml/rounded.frag.qsb"],
            ..Default::default()
        })
        .qobject_header("cpp/sandbox.h")
        .cc_builder(|cc| {
            cc.file("cpp/shim.cpp");
            cc.file("cpp/sandbox.cpp");
            cc.file("cpp/blur.cpp");
            // sandbox.cpp draws into the window's own graphics device (QRhi, a Qt header without a stable API)
            for dir in qt_private_gui_dirs() {
                cc.include(dir);
            }
            // App routing on Windows (WASAPI process loopback)
            if target_os == "windows" {
                cc.file("cpp/apptap_win.cpp");
            }
        })
        .build();

    println!("cargo:rerun-if-changed=cpp/shim.cpp");
    println!("cargo:rerun-if-changed=cpp/sandbox.cpp");
    println!("cargo:rerun-if-changed=cpp/blur.cpp");
    println!("cargo:rerun-if-changed=cpp/sandbox.h");
    println!("cargo:rerun-if-changed=assets/app_icon.png");
    println!("cargo:rerun-if-changed=assets/tray_icon.png");
    println!("cargo:rerun-if-changed=assets/tray_icon_light.png");
}

/// Compiles translations/*.ts into .qm files (Qt's lrelease) and writes `translations.rs`, the list that
/// src/i18n.rs embeds. Without lrelease the program is built with English only.
fn compile_translations() {
    use std::{fmt::Write, path::PathBuf};
    println!("cargo:rerun-if-changed=translations");
    let out = PathBuf::from(std::env::var("OUT_DIR").unwrap());
    let qmake = std::env::var("QMAKE").unwrap_or_else(|_| {
        ["qmake6", "qmake"].iter().find(|q| std::process::Command::new(q).arg("-v").output().is_ok()).unwrap_or(&"qmake").to_string()
    });
    let bins = std::process::Command::new(&qmake)
        .args(["-query", "QT_INSTALL_BINS"])
        .output()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default();
    let lrelease = ["lrelease", "lrelease6", "lrelease.exe"]
        .iter()
        .map(|n| PathBuf::from(&bins).join(n))
        .find(|p| p.exists())
        .unwrap_or_else(|| PathBuf::from("lrelease"));
    let mut list = String::from("pub static CATALOGS: &[(&str, &[u8])] = &[\n");
    let mut files: Vec<_> = std::fs::read_dir("translations").map(|d| d.flatten().map(|e| e.path()).collect()).unwrap_or_default();
    files.sort();
    for ts in files.iter().filter(|p| p.extension().is_some_and(|e| e == "ts")) {
        let stem = ts.file_stem().unwrap().to_string_lossy().to_string();
        let Some(code) = stem.strip_prefix("easyboard_") else { continue };
        let qm = out.join(format!("{stem}.qm"));
        let ok = std::process::Command::new(&lrelease)
            .args(["-silent", "-compress"])
            .arg(ts)
            .arg("-qm")
            .arg(&qm)
            .status()
            .is_ok_and(|s| s.success());
        if ok {
            writeln!(list, "    ({code:?}, include_bytes!({:?})),", qm.to_string_lossy()).unwrap();
        } else {
            println!("cargo:warning=lrelease failed for {stem}: that language is left out");
        }
    }
    list.push_str("];\n");
    std::fs::write(out.join("translations.rs"), list).unwrap();
}

/// Where Qt keeps QtGui's private headers (<qt>/include/QtGui/<version>/QtGui), found through qmake.
fn qt_private_gui_dirs() -> Vec<std::path::PathBuf> {
    use std::path::PathBuf;
    let qmake = std::env::var("QMAKE").unwrap_or_else(|_| {
        ["qmake6", "qmake"].iter().find(|q| std::process::Command::new(q).arg("-v").output().is_ok()).unwrap_or(&"qmake").to_string()
    });
    let query = |k: &str| -> String {
        std::process::Command::new(&qmake)
            .args(["-query", k])
            .output()
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
            .unwrap_or_default()
    };
    let (headers, version, libs) = (query("QT_INSTALL_HEADERS"), query("QT_VERSION"), query("QT_INSTALL_LIBS"));
    let mut out = Vec::new();
    for base in [PathBuf::from(&headers).join("QtGui"), PathBuf::from(&libs).join("QtGui.framework/Headers")] {
        let d = base.join(&version);
        if d.join("QtGui/rhi/qrhi.h").exists() {
            out.push(d.join("QtGui"));
            out.push(d);
        }
    }
    out
}
