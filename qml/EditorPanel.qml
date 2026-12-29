import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts

// The window for adding or editing a sound: a centered popup over the board.
Item {
    id: panel
    property var backend
    property var colors: []
    property real boundRight: -1        // the right edge the flyout lines up with (window coordinates)
    property bool open: false
    onOpenChanged: {
        if (open) dlg.open()
        else { selectBtn.close(); dlg.close() }
    }
    signal deleteRequested(string id)

    property string editId: ""          // "" = adding a new sound
    property string audioPath: ""
    property string newImagePath: ""    // freshly chosen picture (will be copied)
    property string existingImage: ""   // picture already stored in the data folder
    property bool removeImage: false
    property string hotkeyText: ""
    onHotkeyTextChanged: if (hotkeyField.value !== hotkeyText) hotkeyField.value = hotkeyText
    property string tileColor: ""
    property string errorText: ""

    readonly property var colorNames: [qsTr("Default"), qsTr("Red"), qsTr("Orange"), qsTr("Yellow"),
                                       qsTr("Green"), qsTr("Teal"), qsTr("Blue"), qsTr("Purple"), qsTr("Magenta"),
                                       qsTr("Pink"), qsTr("Light green"), qsTr("Light blue")]

    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    // (takes no room in the page layout; the popup floats over everything)
    Layout.preferredWidth: 0
    Layout.fillHeight: true
    function closeNow() { open = false }

    function openNew() {
        editId = ""; audioPath = ""; newImagePath = ""; existingImage = ""
        removeImage = false; hotkeyText = ""; tileColor = ""; hotkeyField.capturing = false; errorText = ""
        nameField.text = ""; volumeSlider.value = 1.0; loopSwitch.checked = false
        open = true
    }

    function openEdit(s) {
        editId = s.id; audioPath = s.path; newImagePath = ""; existingImage = s.image
        removeImage = false; hotkeyText = s.hotkey; tileColor = s.color; hotkeyField.capturing = false; errorText = ""
        nameField.text = s.name; volumeSlider.value = s.volume; loopSwitch.checked = s["loop"]
        open = true
    }

    function isAudioFile(p) { return /\.(mp3|wav|flac|ogg|oga|opus|m4a|aac|aif|aiff|caf)$/i.test(p) }
    property bool fetchingImage: false
    function isWebLink(u) { return /^https?:\/\//i.test(u) }
    // (a Timer can't reach the window itself: Window.window only works on visual items)
    function showError(m) { if (Window.window) Window.window.toast(m) }
    // a picture dropped as a web link is downloaded in the background; one from disk is used as it is,
    // or converted first when it's in a format Qt can't show (WebP, AVIF, HEIC...)
    function fetchImage(u) {
        fetchingImage = true
        if (isWebLink(u)) backend.imageFromUrl(u)
        else backend.prepareImage(u)
        imageFetchTimer.start()
    }
    Timer {
        id: imageFetchTimer
        interval: 150
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            var r = JSON.parse(backend.imageFetchState())
            if (r.state === "loading") return
            stop()
            panel.fetchingImage = false
            if (r.state === "done") { panel.newImagePath = r.path; panel.removeImage = false }
            else if (r.state === "error") panel.showError(r.error)
        }
    }

    function isImageFile(p) { return /\.(png|jpe?g|webp|avif|heic|heif|bmp|gif|svg)$/i.test(p) }

    function baseName(p) {
        var s = p.replace(/\\/g, "/")
        return s.substring(s.lastIndexOf("/") + 1)
    }

    function save() {
        errorText = ""
        if (audioPath === "") { errorText = qsTr("Choose an audio file."); return }
        var name = nameField.text.trim()
        if (name === "") name = baseName(audioPath).replace(/\.[^.]+$/, "")
        var err
        if (editId === "")
            err = backend.addSound(name, audioPath, newImagePath, volumeSlider.value,
                                   loopSwitch.checked, hotkeyText, tileColor)
        else
            err = backend.updateSound(editId, name, audioPath, newImagePath, removeImage,
                                      volumeSlider.value, loopSwitch.checked, hotkeyText, tileColor)
        if (err !== "") { errorText = err; return }
        open = false
    }

    EbFileDialog {
        backend: panel.backend
        id: audioDialog
        title: qsTr("Choose an audio file")
        nameFilters: [qsTr("Audio files (*.mp3 *.wav *.flac *.ogg *.oga *.opus *.m4a *.aac *.aif *.aiff *.caf)"),
                      qsTr("All files (*)")]
        onAccepted: {
            panel.audioPath = backend.urlToPath(selectedFile.toString())
            if (nameField.text === "")
                nameField.text = panel.baseName(panel.audioPath).replace(/\.[^.]+$/, "")
        }
    }
    EbFileDialog {
        backend: panel.backend
        id: imageDialog
        title: qsTr("Choose a picture")
        nameFilters: [qsTr("Pictures (*.png *.jpg *.jpeg *.webp *.avif *.heic *.heif *.bmp *.gif *.svg)"), qsTr("All files (*)")]
        onAccepted: panel.fetchImage(backend.urlToPath(selectedFile.toString()))
    }

    // A panel that slides in over the right side of the page (the page stays where it is underneath)
    // while the flyout is up the window keeps a picture of the page for its surface to show through
    readonly property var ebWin: Window.window
    Popup {
        id: dlg
        parent: Overlay.overlay
        readonly property real gap: 12
        // its right edge lines up with the edge of the tile box
        readonly property real targetX: Math.min(panel.boundRight > 0 ? panel.boundRight : 1e6, (parent ? parent.width : 1000) - gap) - width
        readonly property real top: (panel.Window.window && panel.Window.window.barH ? panel.Window.window.barH : 40) + gap
        width: 350
        y: top
        height: (parent ? parent.height : 800) - top - gap
        x: targetX
        modal: false
        dim: false
        focus: true
        padding: 0
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onClosed: panel.open = false
        enter: Transition {
            NumberAnimation { property: "x"; from: (dlg.parent ? dlg.parent.width : 1000); to: dlg.targetX; duration: 200; easing.type: Easing.OutCubic }
        }
        exit: Transition {
            NumberAnimation { property: "x"; to: (dlg.parent ? dlg.parent.width : 1000); duration: 160; easing.type: Easing.InCubic }
        }
        background: EbPopupBackground { kind: "panel" }
        contentItem: ColumnLayout {
            spacing: 0

            // header
            RowLayout {
                Layout.fillWidth: true
                Layout.margins: 20
                Layout.bottomMargin: 10
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    EbLabel {
                        Layout.fillWidth: true
                        text: panel.editId === "" ? qsTr("New sound") : qsTr("Edit sound")
                        font.pixelSize: 22
                        font.weight: Font.Bold
                    }
                    EbLabel {
                        Layout.fillWidth: true
                        text: panel.editId !== "" ? qsTr("ID %1").arg(panel.editId) : qsTr("Add a sound to your board")
                        font.pixelSize: 13
                        opacity: 0.5
                        elide: Text.ElideRight
                    }
                }
                EbButton {
                    text: "✕"
                    font.pixelSize: 16
                    implicitWidth: 36
                    implicitHeight: 36
                    onClicked: panel.open = false
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: panel.ink(0.08) }

            // the fields scroll; the buttons stay at the bottom
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                EbWheel { anchors.fill: parent; flick: scroll }
                Flickable {
                    id: scroll
                    anchors.fill: parent
                    readonly property real availableWidth: width
                    contentWidth: width
                    contentHeight: col.implicitHeight + 28
                    clip: true
                    interactive: false          // wheel + scroll bar only
                    boundsBehavior: Flickable.StopAtBounds
                    boundsMovement: Flickable.StopAtBounds
                    rebound: Transition { NumberAnimation { properties: "x,y"; duration: 0 } }
                    flickableDirection: Flickable.VerticalFlick
                    ScrollBar.vertical: EbScrollBar {}

                    ColumnLayout {
                        id: col
                        x: 20
                        y: 16
                        width: scroll.availableWidth - 40
                        spacing: 12
                // Square picture
                Rectangle {
                    id: picBox
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 180
                    Layout.preferredHeight: 180
                    radius: 14
                    color: Window.window && Window.window.solid ? Window.window.solid(((Window.window && Window.window.tintOn) ? Window.window.tintFill(0) : panel.ink(0.07))) : panel.ink(0.07)
                    border.width: picDrop.containsDrag ? 3 : 1
                    border.color: picDrop.containsDrag ? palette.highlight : panel.ink(0.16)

                    DropArea {
                        id: picDrop
                        anchors.fill: parent
                        onEntered: function (drag) {
                            var ok = false
                            if (drag.hasUrls)
                                for (var i = 0; i < drag.urls.length; i++) {
                                    var u = drag.urls[i].toString()
                                    if (panel.isWebLink(u) || panel.isImageFile(backend.urlToPath(u))) ok = true
                                }
                            if (!ok && drag.hasText && panel.isWebLink(drag.text.trim())) ok = true
                            drag.accepted = ok
                        }
                        onDropped: function (drop) {
                            var p = Window.window ? Window.window.droppedPicture(drop) : ""
                            if (p !== "") panel.fetchImage(p)
                        }
                    }

                    RoundedImage {
                        anchors.fill: parent
                        radius: picBox.radius
                        // a GIF plays all the time here, while the flyout is open
                        animate: dlg.visible && !!(Window.window && Window.window.visible)
                        source: {
                            var p = panel.newImagePath !== "" ? panel.newImagePath
                                  : (panel.removeImage ? "" : panel.existingImage)
                            if (p === "") return ""
                            p = p.replace(/\\/g, "/")
                            return "file://" + (p.charAt(0) === "/" ? p : "/" + p)
                        }
                    }
                    EbText { 
                        anchors.centerIn: parent
                        visible: panel.fetchingImage
                        text: qsTr("Downloading…")
                        font.pixelSize: 15
                        color: palette.windowText
                        opacity: 0.7
                    }
                    Column {
                        anchors.centerIn: parent
                        visible: !panel.fetchingImage && panel.newImagePath === "" && (panel.removeImage || panel.existingImage === "")
                        spacing: 4
                        EbText { anchors.horizontalCenter: parent.horizontalCenter; text: "+"; font.pixelSize: 48; color: palette.windowText; opacity: 0.5 }
                        EbText { anchors.horizontalCenter: parent.horizontalCenter; text: qsTr("Add picture"); font.pixelSize: 14; color: palette.windowText; opacity: 0.5 }
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: imageDialog.openDialog()
                    }
                }
                EbButton {
                    Layout.alignment: Qt.AlignHCenter
                    visible: panel.newImagePath !== "" || (!panel.removeImage && panel.existingImage !== "")
                    text: qsTr("Remove picture")
                    implicitHeight: 32
                    onClicked: { panel.newImagePath = ""; panel.removeImage = true }
                }

                EbLabel { text: qsTr("Name"); opacity: 0.7 }
                EbField {
                    id: nameField
                    Layout.fillWidth: true
                    placeholderText: qsTr("Sound name")
                }

                EbLabel { text: qsTr("Audio file"); opacity: 0.7 }
                // Wide path box with the "Select File" button inside it
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 44
                    radius: 10
                    color: Window.window && Window.window.solid ? Window.window.solid(((Window.window && Window.window.tintOn) ? Window.window.tintFill(0) : panel.ink(0.06))) : panel.ink(0.06)
                    border.width: audioDrop.containsDrag ? 2 : 1
                    border.color: audioDrop.containsDrag ? palette.highlight : panel.ink(0.14)

                    DropArea {
                        id: audioDrop
                        anchors.fill: parent
                        onEntered: function (drag) {
                            var ok = false
                            if (drag.hasUrls)
                                for (var i = 0; i < drag.urls.length; i++)
                                    if (panel.isAudioFile(backend.urlToPath(drag.urls[i].toString()))) ok = true
                            drag.accepted = ok
                        }
                        onDropped: function (drop) {
                            if (!drop.hasUrls) return
                            for (var i = 0; i < drop.urls.length; i++) {
                                var f = backend.urlToPath(drop.urls[i].toString())
                                if (panel.isAudioFile(f)) {
                                    panel.audioPath = f
                                    if (nameField.text === "")
                                        nameField.text = panel.baseName(f).replace(/\.[^.]+$/, "")
                                    break
                                }
                            }
                        }
                    }

                    // hovering shows the full path of a file that is not in the sounds folder
                    MouseArea {
                        anchors.fill: parent
                        acceptedButtons: Qt.NoButton
                        hoverEnabled: true
                        ToolTip.visible: containsMouse && panel.audioPath !== "" && !selectBtn.isLibrary(panel.audioPath)
                        ToolTip.delay: 500
                        ToolTip.text: panel.audioPath
                    }
                    // button that clears the chosen file (a backspace key)
                    EbButton {
                        id: clearBtn
                        visible: panel.audioPath !== ""
                        anchors.right: selectBtn.left
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        implicitWidth: 34
                        implicitHeight: 34
                        leftPadding: 0; rightPadding: 0
                        onClicked: panel.audioPath = ""
                        Image {
                            anchors.centerIn: parent
                            width: 18; height: 18
                            sourceSize: Qt.size(36, 36)
                            source: Window.window ? Window.window.iconFor("backspace", palette.windowText) : ""
                            fillMode: Image.PreserveAspectFit
                        }
                        ToolTip.visible: hovered; ToolTip.delay: 500; ToolTip.text: qsTr("Clear")
                    }
                    EbText { 
                        anchors.left: parent.left
                        anchors.leftMargin: 14
                        anchors.right: clearBtn.visible ? clearBtn.left : selectBtn.left
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        text: panel.audioPath !== "" ? selectBtn.shownPath(panel.audioPath) : "../../"
                        elide: Text.ElideLeft
                        font.pixelSize: 15
                        color: palette.windowText
                        opacity: panel.audioPath !== "" ? 1 : 0.4
                    }
                    EbAudioPicker {
                        id: selectBtn
                        backend: panel.backend
                        anchors.right: parent.right
                        anchors.rightMargin: 5
                        anchors.verticalCenter: parent.verticalCenter
                        implicitHeight: 34
                        onPicked: function (f) {
                            panel.audioPath = f
                            if (nameField.text === "")
                                nameField.text = panel.baseName(f).replace(/\.[^.]+$/, "")
                        }
                        onCustomRequested: audioDialog.openDialog()
                    }
                }

                EbLabel { text: qsTr("Color"); opacity: 0.7; visible: !Window.window || Window.window.shown("editor.color") }
                Flow {
                    // a theme that draws every tile the same can leave the color choice out (<hide element="editor.color">)
                    visible: !Window.window || Window.window.shown("editor.color")
                    Layout.fillWidth: true
                    spacing: 10
                    Repeater {
                        model: panel.colors
                        Rectangle {
                            id: swatch
                            required property int index
                            required property string modelData
                            readonly property string label: panel.colorNames[index] || modelData
                            width: 32; height: 32; radius: 16
                            readonly property string shown: Window.window && Window.window.tileSwatch ? Window.window.tileSwatch(modelData) : modelData
                            color: shown === "" ? panel.ink(0.10) : shown
                            border.width: panel.tileColor === modelData || activeFocus ? 3 : 1
                            border.color: activeFocus ? palette.highlight
                                        : (panel.tileColor === modelData ? palette.windowText : panel.ink(0.25))
                            activeFocusOnTab: true
                            Keys.onSpacePressed: panel.tileColor = modelData
                            Keys.onReturnPressed: panel.tileColor = modelData
                            Accessible.role: Accessible.RadioButton
                            Accessible.name: label
                            Accessible.checked: panel.tileColor === modelData
                            Accessible.onPressAction: panel.tileColor = modelData
                            EbText { 
                                anchors.centerIn: parent
                                visible: swatch.shown === ""
                                text: "∅"
                                color: palette.windowText
                                opacity: 0.6
                                font.pixelSize: 16
                            }
                            MouseArea {
                                id: swatchArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: { panel.tileColor = swatch.modelData; swatch.forceActiveFocus() }
                            }
                            ToolTip.visible: swatchArea.containsMouse
                            ToolTip.delay: 250
                            ToolTip.text: swatch.label
                        }
                    }
                }

                EbLabel { text: qsTr("Volume"); opacity: 0.7 }
                RowLayout {
                    Layout.fillWidth: true
                    EbSlider { id: volumeSlider; Layout.fillWidth: true; from: 0; to: 2; value: 1 }
                    EbLabel { text: Math.round(volumeSlider.value * 100) + "%"; Layout.preferredWidth: 48; horizontalAlignment: Text.AlignRight }
                }

                EbSwitch {
                    id: loopSwitch
                    text: qsTr("Loop this sound")
                    Layout.fillWidth: true
                }

                EbLabel { text: qsTr("Hotkey"); opacity: 0.7 }
                EbHotkey {
                    id: hotkeyField
                    Layout.fillWidth: true
                    value: panel.hotkeyText
                    onEdited: function (v) { panel.hotkeyText = v }
                }

                EbLabel { 
                    visible: panel.errorText !== ""
                    text: panel.errorText
                    color: "#e5484d"
                    wrapMode: Text.Wrap
                    Layout.fillWidth: true
                }

                    }
                }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: panel.ink(0.08) }
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 68
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 20
                    anchors.rightMargin: 20
                    spacing: 8
                    EbButton {
                        visible: panel.editId !== ""
                        danger: true
                        text: qsTr("Delete")
                        onClicked: panel.deleteRequested(panel.editId)
                    }
                    Item { Layout.fillWidth: true }
                    EbButton { text: qsTr("Cancel"); onClicked: panel.open = false }
                    EbButton {
                        accent: true
                        text: panel.editId === "" ? qsTr("Add") : qsTr("Save")
                        onClicked: panel.save()
                    }
                }
            }
        }
    }
}
