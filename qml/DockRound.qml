import QtQuick
import QtQuick.Controls

// A round glyph button next to the dock (<layout boardButtons="dock"> and editorButtons="dock"): the Soundboard's Loop /
// Hear yourself / Stop and the Sound editor's Preview / Reset / Loop. Made like the dock, so both pages look the same.
Item {
    id: dr
    readonly property var win: Window.window
    property string icon: ""
    property string tip: ""
    property bool active: false
    signal clicked()
    // keeps the dock's size (so nothing moves); the button itself is the smaller round button inside
    width: win ? win.dockHeight : 56
    height: width
    opacity: enabled ? 1 : 0.4
    Rectangle {
        id: drButton
        anchors.centerIn: parent
        width: 46
        height: 46
        radius: height / 2
        // switched on: a clearly filled button with a ring in the icon color; over a theme surface (glass) the fill keeps
        // the theme's own see-through color, so the surface still shows through it
        readonly property color onColor: win ? win.sideColor("activeColor", palette.highlight) : palette.highlight
        readonly property color onInk: win ? win.sideColor("activeIconColor", win.sideColor("iconColor", palette.windowText)) : palette.windowText
        color: dr.active ? Qt.rgba(onColor.r, onColor.g, onColor.b, win && win.surfaceControls ? onColor.a : Math.max(onColor.a, 0.9))
             : drMouse.containsMouse && dr.enabled ? (win ? win.sideColor("hoverColor", win.ink(0.12)) : "#20ffffff")
             : win ? win.themeColor("control", win.ink(0.08)) : "#14ffffff"
        border.width: win ? (dr.active ? win.edge(2) : win.edge(1)) : 1
        border.color: dr.active ? Qt.rgba(onInk.r, onInk.g, onInk.b, 0.55) : win ? win.themeColor("controlBorder", win.ink(0.14)) : "#24ffffff"
        ThemeSurface { anchors.fill: parent; z: -1; radius: drButton.radius }
        Shadow { z: -2 }
        Sheen { anchors.fill: parent; radius: drButton.radius }
        scale: drMouse.pressed ? 0.94 : drMouse.containsMouse && dr.enabled ? (win && win.themed ? win.theme.sidebar.hoverScale : 1.06) : 1
        Behavior on scale { NumberAnimation { duration: win ? win.dur(160) : 160; easing.type: Easing.OutCubic } }
        // the glyph, in the exact middle
        Image {
            anchors.centerIn: parent
            width: 26
            height: 26
            sourceSize: Qt.size(52, 52)
            source: win ? win.iconFor(dr.icon, dr.active ? drButton.onInk : win.sideColor("iconColor", palette.windowText)) : ""
            fillMode: Image.PreserveAspectFit
            smooth: true
        }
        MouseArea {
            id: drMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: dr.clicked()
        }
        ToolTip.visible: drMouse.containsMouse && dr.tip !== "" && !(win && win.themed && !win.theme.sidebar.tooltips)
        ToolTip.text: dr.tip
        ToolTip.delay: 400
    }
    Accessible.role: Accessible.Button
    Accessible.name: dr.tip
}
