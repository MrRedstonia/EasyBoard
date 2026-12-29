import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EasyBoard

// Shown on the first start after an update that moves EasyBoard's files (see migrate.rs). It is its own small window,
// before the main one is made.
Window {
    id: win
    readonly property int fixedWidth: 480
    readonly property int fixedHeight: 330
    width: fixedWidth
    height: fixedHeight
    minimumWidth: fixedWidth
    maximumWidth: fixedWidth
    minimumHeight: fixedHeight
    maximumHeight: fixedHeight
    visible: true
    title: "EasyBoard"
    color: palette.window
    flags: Qt.Window | Qt.CustomizeWindowHint | Qt.WindowTitleHint
    // closing it would leave the files half moved: only the Quit button ends it
    onClosing: function (close) { close.accepted = false }

    Backend { id: backend }

    property var st: ({ phase: "idle", progress: 0, files: 0, filesTotal: 0, error: "" })
    readonly property bool failed: st.phase === "failed"
    Timer {
        interval: 80
        repeat: true
        running: true
        onTriggered: win.st = JSON.parse(backend.migrationState())
    }
    // developer aid: EASYBOARD_SCREENSHOT=file.png saves this window
    Timer {
        interval: 1200
        running: backend.screenshotPath() !== ""
        onTriggered: win.contentItem.grabToImage(function (r) { r.saveToFile(backend.screenshotPath()) })
    }

    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }
    readonly property string status: {
        switch (st.phase) {
        case "copying": return qsTr("Copying files…")
        case "verifying": return qsTr("Verifying files…")
        case "updating": return qsTr("Updating your settings…")
        case "cleaning": return qsTr("Cleaning old files…")
        case "done": return qsTr("Done")
        case "failed": return qsTr("Something went wrong")
        }
        return qsTr("Getting ready…")
    }

    Rectangle { anchors.fill: parent; color: palette.window; z: -1 }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 32
        spacing: 14

        RowLayout {
            Layout.fillWidth: true
            spacing: 14
            BusyIndicator {
                running: !win.failed
                visible: !win.failed
                implicitWidth: 40
                implicitHeight: 40
            }
            EbLabel {
                text: win.failed ? qsTr("Migration failed") : qsTr("Migrating")
                font.pixelSize: 30
                font.weight: Font.Bold
                font.family: "Nunito"
                Layout.fillWidth: true
            }
        }

        EbLabel {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            opacity: 0.7
            text: win.failed
                ? qsTr("Your files were not touched: nothing is deleted before everything has been copied and checked. Reason: %1").arg(win.st.error)
                : qsTr("EasyBoard is moving your files to a new folder structure. This only happens once and can take a moment. Please keep EasyBoard open.")
        }

        Item { Layout.fillHeight: true }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 8
            radius: 4
            color: win.ink(0.14)
            visible: !win.failed
            Rectangle {
                width: parent.width * win.st.progress
                height: parent.height
                radius: 4
                color: palette.highlight
                Behavior on width { NumberAnimation { duration: 120 } }
            }
        }
        EbLabel {
            visible: !win.failed
            text: win.status + (win.st.filesTotal > 0 && win.st.phase !== "done" && win.st.phase !== "updating"
                  ? "  (" + qsTr("%1 of %2 files").arg(win.st.files).arg(win.st.filesTotal) + ")" : "")
            opacity: 0.8
            font.pixelSize: 14
        }

        RowLayout {
            visible: win.failed
            Layout.alignment: Qt.AlignRight
            spacing: 10
            EbButton { text: qsTr("Quit"); onClicked: backend.migrationQuit() }
            EbButton { text: qsTr("Try again"); accent: true; onClicked: backend.migrationRetry() }
        }
    }
}
