import QtQuick

// EasyBoard's tooltip: a small raised card. (Main.qml puts it into Qt's shared tooltip, so every tooltip
// in the app looks like this one; a theme can still draw its own: <replace part="tooltip">.)
Rectangle {
    id: root
    property string text: ""
    implicitWidth: label.implicitWidth + 24
    implicitHeight: label.implicitHeight + 16
    radius: 8
    color: palette.window.hslLightness < 0.5 ? Qt.lighter(palette.window, 1.9) : Qt.darker(palette.window, 1.04)
    border.width: 1
    border.color: Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, 0.14)
    Shadow { z: -2 }
    Text {
        id: label
        anchors.centerIn: parent
        text: root.text
        color: palette.windowText
        font.pixelSize: 14
        font.weight: Font.Medium
    }
}
