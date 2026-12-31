import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EasyBoard

// The last run ended in a crash or a freeze (src/crash.rs): its report, in a flat window with square corners and a thin title bar.
// Made by Main.qml at start. Like the update window it never wears a theme.
EbPlainWindow {
    id: win
    property string kind: "crash"
    property string report: ""
    property string revertedTheme: ""
    readonly property int fixedWidth: 720
    readonly property int fixedHeight: 480

    // owner: the main window while it is showing (this window then stays above it), otherwise null
    function open(k, text, owner) {
        transientParent = owner || null
        kind = k
        report = text
        revertedTheme = win.backend.crashRevertedTheme()
        visible = true
        raise()
        requestActivate()
    }
    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    title: qsTr("Crash Report")
    flags: Qt.Window | Qt.FramelessWindowHint
    color: "transparent"
    width: fixedWidth
    height: fixedHeight
    minimumWidth: fixedWidth
    maximumWidth: fixedWidth
    minimumHeight: fixedHeight
    maximumHeight: fixedHeight
    // however it is closed, it has been seen
    onClosing: win.backend.dismissCrashReport()
    // no system title bar means no system shadow: ask for one once the window has its surface
    Timer { interval: 200; running: win.visible; onTriggered: win.backend.windowShadow(0) }
    Timer { interval: 900; running: win.visible; onTriggered: win.backend.windowShadow(0) }
    // developer aid: EASYBOARD_SCREENSHOT=file.png saves this window
    Timer {
        interval: 1500
        running: win.visible && win.backend.screenshotPath() !== ""
        onTriggered: win.contentItem.grabToImage(function (r) { r.saveToFile(win.backend.screenshotPath()); Qt.quit() })
    }

    Rectangle {
        anchors.fill: parent
        color: palette.window
        border.width: 1
        border.color: win.ink(0.16)
    }

    // the thin title bar: drag to move, no logo, only a close button
    Rectangle {
        id: bar
        x: 1; y: 1
        width: parent.width - 2
        height: 28
        color: palette.window.hslLightness < 0.5 ? Qt.lighter(palette.window, 1.4) : Qt.lighter(palette.window, 1.06)
        DragHandler {
            target: null
            acceptedButtons: Qt.LeftButton
            onActiveChanged: if (active) win.startSystemMove()
        }
        EbText {
            x: 12
            anchors.verticalCenter: parent.verticalCenter
            text: win.title
            font.pixelSize: 13
            color: palette.windowText
        }
        Rectangle {
            anchors.right: parent.right
            width: 42
            height: parent.height
            color: closeMouse.pressed ? Qt.rgba(0.9, 0.25, 0.28, 0.85) : closeMouse.containsMouse ? Qt.rgba(0.9, 0.25, 0.28, 0.7) : "transparent"
            Rectangle { anchors.centerIn: parent; width: 13; height: 1.5; rotation: 45; color: palette.windowText }
            Rectangle { anchors.centerIn: parent; width: 13; height: 1.5; rotation: -45; color: palette.windowText }
            MouseArea { id: closeMouse; anchors.fill: parent; hoverEnabled: true; onClicked: win.close() }
        }
    }

    component FlatButton: Rectangle {
        id: button
        property string text: ""
        signal clicked()
        implicitWidth: Math.max(84, label.implicitWidth + 28)
        implicitHeight: 34
        radius: 0
        color: win.ink(buttonMouse.pressed ? 0.2 : buttonMouse.containsMouse ? 0.13 : 0.08)
        border.width: 1
        border.color: win.ink(0.14)
        EbText {
            id: label
            anchors.centerIn: parent
            text: button.text
            font.pixelSize: 14
            color: palette.windowText
        }
        MouseArea { id: buttonMouse; anchors.fill: parent; hoverEnabled: true; onClicked: button.clicked() }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.topMargin: bar.height + 1 + 18
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        anchors.bottomMargin: 20
        spacing: 10

        EbText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            text: win.kind === "hang" ? qsTr("EasyBoard stopped responding last time") : qsTr("EasyBoard crashed last time")
            font.pixelSize: 20
            font.weight: Font.Bold
            color: palette.windowText
        }
        EbText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            text: qsTr("A report was saved on this computer. Nothing was sent anywhere.")
            font.pixelSize: 14
            color: palette.windowText
            opacity: 0.7
        }
        EbText {
            visible: win.revertedTheme !== ""
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            text: qsTr("EasyBoard went back to the default theme, because %1 was in use. It is still installed.").arg(win.revertedTheme)
            font.pixelSize: 14
            color: palette.windowText
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: 4
            color: palette.base
            border.width: 1
            border.color: win.ink(0.14)
            Flickable {
                id: flick
                anchors.fill: parent
                anchors.margins: 1
                clip: true
                contentWidth: width
                contentHeight: reportText.implicitHeight + 16
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: EbScrollBar { expandOnScroll: false }
                TextEdit {
                    id: reportText
                    x: 10; y: 8
                    width: flick.width - 20
                    text: win.report
                    readOnly: true
                    selectByMouse: true
                    wrapMode: TextEdit.WrapAnywhere
                    font.family: "monospace"
                    font.pixelSize: 11
                    color: palette.text
                    selectionColor: palette.highlight
                    selectedTextColor: palette.highlightedText
                }
            }
        }

        EbText {
            id: reportLink
            Layout.fillWidth: true
            textFormat: Text.RichText
            font.pixelSize: 14
            color: palette.windowText
            // (rich text ignores linkColor: the color goes into the link itself)
            text: qsTr("Report on %1").arg("<a style=\"color:" + String(win.accent) + "\" href=\"https://github.com/MrRedstonia/EasyBoard/issues\">GitHub</a>")
            onLinkActivated: function (link) { Qt.openUrlExternally(link) }
            HoverHandler { cursorShape: reportLink.hoveredLink !== "" ? Qt.PointingHandCursor : Qt.ArrowCursor }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 4
            spacing: 8
            FlatButton { text: qsTr("Open Crash Reports"); onClicked: win.backend.openCrashReports() }
            Item { Layout.fillWidth: true }
            FlatButton {
                id: copyButton
                property bool copied: false
                text: copied ? qsTr("Copied") : qsTr("Copy")
                onClicked: {
                    reportText.selectAll()
                    reportText.copy()
                    reportText.deselect()
                    copied = true
                    copiedTimer.restart()
                }
                Timer { id: copiedTimer; interval: 1500; onTriggered: copyButton.copied = false }
            }
            FlatButton { text: qsTr("Close"); onClicked: win.close() }
        }
    }
}
