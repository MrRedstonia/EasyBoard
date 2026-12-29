import QtQuick
import EasyBoard

// A small stand-alone window (the update and the migration windows). It uses EasyBoard's neutral light or dark look and
// the system's accent color, never a theme's colors or code: these windows are about installing and moving files.
Window {
    id: win
    Backend { id: ownBackend }
    property var backend: ownBackend
    readonly property var look: JSON.parse(ownBackend.plainLook())
    readonly property bool isDark: look.follow ? Qt.styleHints.colorScheme !== Qt.ColorScheme.Light : look.dark
    readonly property string accentName: ownBackend.systemAccent()
    readonly property color accent: accentName !== "" ? accentName : "#3daee9"

    palette.window: isDark ? "#1c1c1c" : "#f3f3f3"
    palette.windowText: isDark ? "#ffffff" : "#1b1b1b"
    palette.base: isDark ? "#242424" : "#ffffff"
    palette.alternateBase: isDark ? "#2a2a2a" : "#f7f7f7"
    palette.text: isDark ? "#ffffff" : "#1b1b1b"
    palette.button: isDark ? "#272727" : "#fbfbfb"
    palette.buttonText: isDark ? "#ffffff" : "#1b1b1b"
    palette.light: isDark ? "#404040" : "#ffffff"
    palette.midlight: isDark ? "#353535" : "#ececec"
    palette.mid: isDark ? "#4a4a4a" : "#c9c9c9"
    palette.dark: isDark ? "#0f0f0f" : "#a0a0a0"
    palette.shadow: isDark ? "#000000" : "#707070"
    palette.highlight: accent
    palette.highlightedText: accent.hslLightness > 0.7 ? "#000000" : "#ffffff"
    color: palette.window
}
