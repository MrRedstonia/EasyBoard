import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EasyBoard

// A newer EasyBoard exists: Not now (asks again next start), Skip this version, Update. After Update the buttons are
// replaced by a progress bar (download, check, install, restart). Installs that can't update themselves get a link.
// Its own window, so it shows up even when EasyBoard only sits in the tray (made by Main.qml's showUpdateDialog).
EbPlainWindow {
    id: dlg
    property var info: ({})
    property var prog: ({ phase: "idle", done: 0, total: 0, error: "" })
    readonly property bool working: prog.phase === "downloading" || prog.phase === "verifying" || prog.phase === "installing" || prog.phase === "restarting"
    readonly property bool failed: prog.phase === "failed"
    readonly property int fixedWidth: 460
    readonly property int fixedHeight: Math.ceil(content.implicitHeight) + 56

    // owner: the main window while it is showing (the update window then stays above it), otherwise null
    function open(r, owner) {
        transientParent = owner || null
        info = r
        prog = { phase: "idle", done: 0, total: 0, error: "" }
        visible = true
        raise()
        requestActivate()
    }

    title: "EasyBoard"
    flags: Qt.Window | Qt.CustomizeWindowHint | Qt.WindowTitleHint | Qt.WindowCloseButtonHint | Qt.WindowStaysOnTopHint
    width: fixedWidth
    height: fixedHeight
    minimumWidth: fixedWidth
    maximumWidth: fixedWidth
    minimumHeight: fixedHeight
    maximumHeight: fixedHeight
    // closing it while it works would leave a half-done update
    onClosing: function (close) { if (working) close.accepted = false }

    Timer {
        interval: 120; repeat: true; running: dlg.visible && (dlg.working || dlg.failed)
        onTriggered: dlg.prog = JSON.parse(dlg.backend.updateProgress())
    }
    // developer aid: EASYBOARD_SCREENSHOT=file.png saves this window
    Timer {
        interval: 1500
        running: dlg.visible && dlg.backend && dlg.backend.screenshotPath() !== ""
        onTriggered: dlg.contentItem.grabToImage(function (r) { r.saveToFile(dlg.backend.screenshotPath()) })
    }

    readonly property string status: {
        switch (prog.phase) {
        case "downloading": return prog.total > 0 ? qsTr("Downloading… %1%").arg(Math.floor(100 * prog.done / prog.total)) : qsTr("Downloading…")
        case "verifying": return qsTr("Checking the download…")
        case "installing": return qsTr("Installing…")
        case "restarting": return qsTr("Restarting EasyBoard…")
        }
        return ""
    }

    Rectangle { anchors.fill: parent; color: palette.window; z: -1 }   // (so the developer screenshot has the window color too)

    // (centered in a fixed-width column: a window rule may make the window bigger than asked)
    ColumnLayout {
        id: content
        width: dlg.fixedWidth - 56
        anchors.centerIn: parent
        spacing: 14
        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            EbLabel {
                text: qsTr("EasyBoard %1 is available").arg(dlg.info.latest || "")
                font.pixelSize: 20
                font.weight: Font.DemiBold
                Layout.alignment: Qt.AlignBaseline
            }
            EbLabel {
                id: releaseLink
                visible: !!dlg.info.url
                Layout.alignment: Qt.AlignBaseline
                textFormat: Text.RichText
                linkColor: palette.highlight
                // (rich text ignores linkColor: the color goes into the link itself)
                text: "<a style=\"color:" + String(palette.highlight) + "\" href=\"" + (dlg.info.url || "") + "\">" + qsTr("What's new") + "</a>"
                onLinkActivated: function (l) { Qt.openUrlExternally(l) }
                HoverHandler { cursorShape: releaseLink.hoveredLink !== "" ? Qt.PointingHandCursor : Qt.ArrowCursor }
            }
            Item { Layout.fillWidth: true }
        }
        EbLabel {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            opacity: 0.7
            text: dlg.info.installable ? qsTr("You have version %1.").arg(dlg.info.current || "")
                : qsTr("You have version %1. This kind of install can't update itself: download the new version from the release page.").arg(dlg.info.current || "")
        }
        EbLabel {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            visible: dlg.failed
            color: "#e5484d"
            text: qsTr("The update failed: %1").arg(dlg.prog.error)
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 8
            Layout.topMargin: 6
            radius: 4
            visible: dlg.working
            color: dlg.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(0, 0, 0, 0.14)
            Rectangle {
                height: parent.height
                radius: 4
                color: dlg.accent
                width: dlg.prog.phase === "downloading" && dlg.prog.total > 0 ? parent.width * dlg.prog.done / dlg.prog.total
                     : dlg.prog.phase === "downloading" ? 0 : parent.width
                Behavior on width { NumberAnimation { duration: 120 } }
            }
        }
        EbLabel { visible: dlg.working; text: dlg.status; opacity: 0.8; font.pixelSize: 14 }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 6
            spacing: 8
            EbButton {
                visible: !dlg.working || dlg.prog.phase === "downloading"
                text: dlg.prog.phase === "downloading" ? qsTr("Cancel") : qsTr("Not now")
                onClicked: {
                    if (dlg.prog.phase === "downloading") dlg.backend.updateCancel()
                    dlg.close()
                }
            }
            EbButton {
                visible: !dlg.working
                text: qsTr("Skip this version")
                onClicked: { dlg.backend.skipUpdate(dlg.info.latest || ""); dlg.close() }
            }
            Item { Layout.fillWidth: true }
            EbButton {
                visible: !dlg.working
                accent: true
                text: dlg.info.installable ? (dlg.failed ? qsTr("Try again") : qsTr("Update")) : qsTr("Open release page")
                onClicked: {
                    if (dlg.info.installable) {
                        dlg.prog = { phase: "downloading", done: 0, total: 0, error: "" }
                        dlg.backend.updateInstall()
                    } else {
                        Qt.openUrlExternally(dlg.info.url)
                        dlg.close()
                    }
                }
            }
        }
    }
}
