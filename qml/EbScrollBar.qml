import QtQuick
import QtQuick.Controls

// Scroll bar that stays visible against the window background.
ScrollBar {
    id: bar
    implicitWidth: 9
    padding: 2.5
    minimumSize: 0.08
    property real cornerRadius: 0      // > 0: track is the right strip of a rounded section
    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    // a theme can color the handle (<colors scrollbar>: its alpha is the resting one; hovering and dragging make
    // it stronger). Otherwise it is the text color.
    readonly property color themed: Window.window && Window.window.themeColor ? Window.window.themeColor("scrollbar", "transparent") : "transparent"
    readonly property bool custom: themed.a > 0
    // thin while it is just showing where you are; it widens when you hover it or scroll
    property bool expandOnScroll: true      // false: it widens only while the mouse is on it
    readonly property bool lively: bar.pressed || bar.hovered || (expandOnScroll && bar.active)
    contentItem: Item {
        implicitWidth: 6
        implicitHeight: 6
        Rectangle {
            anchors.right: parent.right
            width: bar.lively ? 6 : 3
            height: parent.height
            radius: width / 2
            color: bar.custom ? Qt.rgba(bar.themed.r, bar.themed.g, bar.themed.b, Math.min(1, bar.themed.a * (bar.pressed ? 1.83 : bar.hovered ? 1.4 : 1)))
                 : bar.pressed ? bar.ink(0.65) : (bar.hovered ? bar.ink(0.55) : bar.ink(0.4))
            opacity: bar.size < 1 ? 1 : 0
            Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
            Behavior on color { ColorAnimation { duration: 120 } }
            ThemeSurface { anchors.fill: parent; z: -1; radius: parent.radius }
            Shadow { z: -2; opacity: strength * 0.8 }
        }
    }
    // no track behind the handle
    background: Item {}
}
