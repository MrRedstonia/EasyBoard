import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The release notes (Markdown): in Settings, and once after an update.
Popup {
    id: notesPopup
    property string notes: ""
    property string heading: ""
    // the first heading ("## EasyBoard 0.4.0") goes into the title
    function show(raw) {
        var m = /^\s*#{1,3}[ \t]+(.+?)[ \t]*(\r?\n|$)/.exec(raw)
        if (m) { heading = m[1]; notes = raw.substring(m[0].length).replace(/^\s+/, "") }
        else { heading = ""; notes = raw }
        open()
    }
    // `code` in the Markdown gets a background (Qt shows it as plain monospace text otherwise)
    function codeBackground() {
        var w = palette.window
        var hex = function (v) { return ("0" + Math.round(v * 255).toString(16)).slice(-2) }
        return "#" + hex(w.r * 0.84) + hex(w.g * 0.84) + hex(w.b * 0.84)
    }
    function withCodeBoxes(md) {
        var bg = codeBackground()
        var px = Math.round((notesText.font.pixelSize > 0 ? notesText.font.pixelSize : notesText.font.pointSize * 96 / 72) * 0.88)
        return md.replace(/`([^`\n]+)`/g, function (m, c) {
            // (the characters Markdown would act on are written as entities, e.g. two ~ would strike text through)
            c = c.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/[~*_\[\]\\]/g, function (ch) { return "&#" + ch.charCodeAt(0) + ";" })
            return '<span style="background-color:' + bg + '; font-family:monospace; font-size:' + px + 'px;">&nbsp;' + c + '&nbsp;</span>'
        })
    }
    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(680, parent ? parent.width - 80 : 680)
    height: parent ? parent.height - 120 : 600
    modal: true
    focus: true
    padding: 24
    Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, 0.5) }
    background: EbPopupBackground { kind: "dialog" }
    contentItem: ColumnLayout {
        spacing: 12
        RowLayout {
            Layout.fillWidth: true
            EbLabel {
                text: notesPopup.heading !== "" ? qsTr("%1 release notes").arg(notesPopup.heading) : qsTr("Release notes")
                font.pixelSize: 20
                font.weight: Font.DemiBold
                elide: Text.ElideRight
                Layout.fillWidth: true
            }
            Item {
                id: notesClose
                Layout.preferredWidth: 34
                Layout.preferredHeight: 34
                Rectangle {
                    anchors.fill: parent
                    radius: 8
                    color: Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, notesCloseMouse.pressed ? 0.16 : 0.1)
                    opacity: notesCloseMouse.containsMouse ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: 90 } }
                }
                Rectangle { anchors.centerIn: parent; width: 14; height: 1.5; rotation: 45; color: palette.windowText }
                Rectangle { anchors.centerIn: parent; width: 14; height: 1.5; rotation: -45; color: palette.windowText }
                MouseArea { id: notesCloseMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: notesPopup.close() }
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Close")
            }
        }
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Flickable {
                id: notesFlick
                anchors.fill: parent
                clip: true
                contentWidth: width
                contentHeight: notesText.implicitHeight
                interactive: false
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: EbScrollBar {}
                EbLabel { 
                    id: notesText
                    width: notesFlick.width - 16
                    wrapMode: Text.Wrap
                    textFormat: Text.MarkdownText
                    text: notesPopup.withCodeBoxes(notesPopup.notes)
                    linkColor: palette.highlight
                    onLinkActivated: function (l) { Qt.openUrlExternally(l) }
                    HoverHandler { cursorShape: notesText.hoveredLink !== "" ? Qt.PointingHandCursor : Qt.ArrowCursor }
                }
            }
            EbWheel { anchors.fill: parent; flick: notesFlick }
        }
    }
}
