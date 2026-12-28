import QtQuick
import EasyBoard

// One QML file a theme adds to a slot (background, overlay, sidebar, board background).
// A theme from outside runs in the sandbox (a second QML engine with nothing of the app in it, drawn into a
// texture); built-in themes and themes that turned the sandbox off run in the app's own engine.
Item {
    id: slot
    property string source
    property bool active: true
    readonly property var win: Window.window
    readonly property bool sandboxed: !!(win && win.themed && win.theme.sandboxed)
    // sidebar parts size themselves (implicitHeight); the others fill the slot
    property bool fit: false

    implicitWidth: sandboxed ? surface.implicitWidth : loader.implicitWidth
    implicitHeight: sandboxed ? surface.implicitHeight : loader.implicitHeight

    Loader {
        id: loader
        width: parent.width
        height: slot.fit ? undefined : parent.height
        active: slot.active && !slot.sandboxed
        source: slot.source
    }
    SandboxSurface {
        id: surface
        width: parent.width
        height: slot.fit ? implicitHeight : parent.height
        active: slot.active && slot.sandboxed
        themeDir: slot.win && slot.win.themed ? slot.win.theme.dir : ""
        source: slot.source
        host: slot.win ? ({
            animSpeed: slot.win.animSpeed, isDark: slot.win.isDark, systemAccent: slot.win.systemAccent,
            page: slot.win.page, soundPlaying: slot.win.soundPlaying, soundLevel: slot.win.soundLevel,
            playing: slot.win.playing
        }) : ({})
    }
}
