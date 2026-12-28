import QtQuick

// Liquid Glass's tooltip (<replace part="tooltip">): a small rounded bubble of glass. EasyBoard puts it into
// the one shared tooltip, so every tooltip in the app uses it, and gives it `text`.
Rectangle {
    id: root
    property string text: ""
    readonly property var w: Window.window
    implicitWidth: label.implicitWidth + 22
    implicitHeight: label.implicitHeight + 12
    radius: height / 2
    color: w && w.themeColor ? w.themeColor("menu", palette.toolTipBase) : palette.toolTipBase
    Glass { anchors.fill: parent; z: -1; radius: root.radius }
    // the edge again, above the fill
    Glass { anchors.fill: parent; z: 1; radius: root.radius; kind: "lens" }
    Shadow { z: -2 }
    Text {
        id: label
        anchors.centerIn: parent
        text: root.text
        color: palette.toolTipText
        font.pixelSize: 12
    }
}
