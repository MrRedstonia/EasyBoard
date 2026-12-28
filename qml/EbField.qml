import QtQuick
import QtQuick.Controls

// Themed single-line text input.
TextField {
    id: control

    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    // true: an X without a background shows at the right end while there is text in the field; it clears the field
    property bool clearable: false
    readonly property bool showClear: clearable && text !== ""

    implicitHeight: 42
    leftPadding: 14
    rightPadding: showClear ? 38 : 14
    font.pixelSize: 14
    color: palette.windowText
    placeholderTextColor: ink(0.4)
    selectByMouse: true
    verticalAlignment: TextInput.AlignVCenter

    // grows a little under the mouse, like the buttons (<controls hoverScale>; wide fields a bit less), and stays grown
    // while it has the cursor in it
    readonly property var ebWin: Window.window
    scale: ebWin && ebWin.fieldScale ? ebWin.fieldScale(hovered || activeFocus, width) : 1
    Behavior on scale { enabled: control.ebWin && !control.ebWin.themeSwitching; NumberAnimation { duration: control.ebWin ? control.ebWin.dur(160) : 160; easing.type: Easing.OutCubic } }

    Item {
        id: clearX
        visible: control.showClear
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: 34
        height: Math.min(parent.height, 34)
        Accessible.role: Accessible.Button
        Accessible.name: qsTr("Clear")
        // the X: two thin lines
        Item {
            anchors.centerIn: parent
            width: 11
            height: 11
            opacity: clearMouse.pressed ? 0.5 : clearMouse.containsMouse ? 1 : 0.6
            Behavior on opacity { NumberAnimation { duration: 100 } }
            Repeater {
                model: [45, -45]
                Rectangle {
                    required property int modelData
                    anchors.centerIn: parent
                    width: 15
                    height: 1.6
                    radius: 1
                    rotation: modelData
                    antialiasing: true
                    color: palette.windowText
                }
            }
        }
        MouseArea {
            id: clearMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: { control.clear(); control.forceActiveFocus() }
        }
    }

    background: Rectangle {
        ThemeSurface { anchors.fill: parent; z: -1; radius: parent.radius; control: true }
        radius: Window.window && Window.window.controlRadius ? Window.window.controlRadius(height, 10) : 10
        color: Window.window && Window.window.solid ? Window.window.solid(control.ink(0.06)) : control.ink(0.06)
        border.width: control.activeFocus ? (Window.window && Window.window.focusEdge ? Window.window.focusEdge(2) : 2) : (Window.window && Window.window.edge ? Window.window.edge(1) : 1)
        border.color: control.activeFocus ? palette.highlight
                    : Window.window && Window.window.themeColor ? Window.window.themeColor("controlBorder", control.ink(0.14)) : control.ink(0.14)
        Shadow { z: -2; lift: 3; opacity: strength * 0.6 }
        Sheen { anchors.fill: parent; radius: parent.radius }
    }
}
