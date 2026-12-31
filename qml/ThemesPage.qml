import QtQuick
import QtQuick.Shapes
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import QtQuick.Effects

// Themes page: pick a theme, add one from a zip file ("+"), open the themes folder.
// Themes are folders in <config>/themes (see THEMES.md).
Item {
    id: root
    property var backend
    property var themes: []
    property string current: ""
    signal themeChanged()

    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }
    function reload() {
        if (!backend) return
        themes = JSON.parse(backend.themes())
        current = Window.window && Window.window.themed ? Window.window.theme.id : ""
    }
    function apply(id) {
        var err = backend.setTheme(id)
        if (err !== "") { if (Window.window) Window.window.toast(err); return }
        root.themeChanged()
        current = id
    }
    onVisibleChanged: if (visible) reload()
    Component.onCompleted: { acknowledged = backend.themeWarningAcknowledged(); warningClosed = backend.themeWarningClosed(); reload() }

    EbFileDialog {
        backend: root.backend
        id: zipDialog
        title: qsTr("Choose a theme (.ebtheme)")
        nameFilters: [qsTr("Theme files (*.ebtheme *.zip)"), qsTr("All files (*)")]
        onAccepted: root.installZip(root.backend.urlToPath(selectedFile.toString()))
    }
    // A theme zip with JavaScript asks before it is installed (read without installing it, so Cancel
    // leaves everything as it was). Installed themes don't ask again: their card shows an open padlock.
    // Themes are other people's code: nothing is installed until the warning at the top is acknowledged.
    // (A theme that was refused before that is not installed when the box is ticked: choose it again.)
    property bool acknowledged: false
    property bool warningClosed: false
    function setAcknowledged(on) {
        acknowledged = on
        backend.setThemeWarningAcknowledged(on)
    }
    function installZip(path) {
        if (!acknowledged) {
            if (Window.window) Window.window.toast(qsTr("Read the warning at the top and tick “I understand the risks”, then install the theme again"), 5000)
            return
        }
        var t = JSON.parse(backend.inspectTheme(path))
        if (t.error !== "") { if (Window.window) Window.window.toast(t.error); return }
        if (t.unsandboxed) { t.path = path; jsPopup.ask(t); return }
        doInstall(path)
    }
    function doInstall(path) {
        var r = JSON.parse(backend.installTheme(path))
        if (r.error !== "") { if (Window.window) Window.window.toast(r.error); return }
        reload()
        apply(r.id)
        if (Window.window) Window.window.toast(r.updated ? qsTr("Theme updated") : qsTr("Theme installed"))
    }

    // a theme card: a small picture of its colors (or its preview image), name, a short description
    // (two lines at most) and the author
    component ThemeCard: Rectangle {
        id: card
        property string themeId: ""
        property string name: ""
        property string author: ""
        property string version: ""      // only passed for themes you added
        property string description: ""
        property string windowColor: ""
        property string accent: ""
        property string textColor: ""
        property string preview: ""
        property bool removable: false
        property bool unsandboxed: false          // a theme you added that runs code outside the sandbox
        property string jsReason: ""        // (why, in the author's words)
        property var styles: []        // [{id, name}] when the theme has styles
        property string chosenStyle: ""
        readonly property bool selected: root.current === themeId
        width: root.cardW
        height: swatch.height + 104
        radius: 14
        color: cardMouse.containsMouse ? root.ink(0.10) : root.ink(0.05)
        border.width: selected ? 2 : 1
        border.color: selected ? palette.highlight : root.ink(0.14)

        // the picture: the theme's own thumbnail, or a little sketch of the app in its colors.
        // Everything inside is cut to the rounded corners.
        Item {
            id: swatch
            x: 10; y: 10
            width: parent.width - 20
            height: Math.round(width * 0.5)
            readonly property real radius: 10
            Item {
                id: swatchContent
                anchors.fill: parent
                Rectangle { anchors.fill: parent; color: card.windowColor !== "" ? card.windowColor : palette.window }
                Image {
                    anchors.fill: parent
                    visible: card.preview !== ""
                    source: card.preview
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    mipmap: true
                }
                Item {
                    id: sketch
                    anchors.fill: parent
                    visible: card.preview === ""
                    // a theme without its own accent uses the system's
                    readonly property color accentC: card.accent !== "" ? card.accent
                        : (Window.window && Window.window.systemAccent ? Window.window.systemAccent : palette.highlight)
                    readonly property color textC: card.textColor !== "" ? card.textColor : palette.windowText
                    Rectangle { x: 0; y: 0; width: Math.round(parent.width * 0.11); height: parent.height; color: Qt.rgba(0, 0, 0, 0.18) }
                    Rectangle { x: Math.round(parent.width * 0.03); y: 10; width: 10; height: 10; radius: 3; color: parent.accentC }
                    EbText { 
                        x: Math.round(parent.width * 0.16); y: 8
                        text: "Aa"
                        font.pixelSize: Math.round(swatch.height * 0.2)
                        color: parent.textC
                    }
                    Grid {
                        x: Math.round(parent.width * 0.16); y: Math.round(parent.height * 0.42)
                        columns: 4; spacing: 6
                        Repeater {
                            model: 8
                            Rectangle {
                                required property int index
                                width: Math.round((swatch.width * 0.8 - 18) / 4); height: Math.round(swatch.height * 0.2); radius: 5
                                color: index === 2 ? sketch.accentC : Qt.rgba(0.5, 0.5, 0.5, 0.25)
                            }
                        }
                    }
                }
            }
            // the picture, cut to smooth rounded corners (anti-aliased edges)
            ShaderEffectSource { id: swatchTex; anchors.fill: parent; visible: false; sourceItem: swatchContent; hideSource: true; live: true }
            ShaderEffect {
                anchors.fill: parent
                property variant src: swatchTex
                property size size: Qt.size(width, height)
                property real radius: swatch.radius
                fragmentShader: "rounded.frag.qsb"
            }
            Rectangle {
                anchors.fill: parent
                radius: swatch.radius
                color: "transparent"
                border.width: 1
                border.color: root.ink(0.12)
            }
        }
        EbLabel { 
            id: nameLabel
            x: 12; y: swatch.y + swatch.height + 8
            width: parent.width - 24
            text: card.name
            font.weight: Font.DemiBold
            elide: Text.ElideRight
        }
        // two lines at most; the author sits below two lines' room even when it's shorter, so the
        // authors line up
        EbLabel { 
            id: descLabel
            x: 12; y: nameLabel.y + 22
            width: parent.width - 24
            text: card.description
            font.pixelSize: 13
            opacity: 0.8
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
        }
        FontMetrics { id: descMetrics; font: descLabel.font }
        EbLabel { 
            x: 12; y: descLabel.y + Math.max(descLabel.height, 2 * descMetrics.height) + 4
            width: parent.width - 24
            text: (card.author !== "" ? qsTr("by %1").arg(card.author) : "") + (card.version !== "" ? (card.author !== "" ? "  ·  " : "") + qsTr("v%1").arg(card.version) : "")
            font.pixelSize: 13
            opacity: 0.6
            elide: Text.ElideRight
        }
        MouseArea {
            id: cardMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (!card.selected) root.apply(card.themeId)
        }
        // the theme's styles (light / dark, ...): a drop-down in the bottom right corner of the picture
        EbCombo {
            id: styleBox
            visible: card.styles.length > 1
            // wide enough for the longest style name (e.g. "Translucent (EXPERIMENTAL)"), never wider than the picture
            // small: no growing under the mouse, square-ish corners, the arrow close to the name; the box fits the name
            // shown, the menu the longest one
            arrowSize: 12
            arrowMargin: 10
            textPadding: 10
            leftPadding: 0           // (the control's own padding would come on top of the text's)
            rightPadding: 0
            grow: false
            solid: true              // a picker, not part of the look it picks: plain and solid in every theme
            cornerRadius: 8
            width: Math.max(64, Math.min(shownMetrics.advanceWidth + textPadding + Math.round(arrowSize * 0.75) + arrowMargin + 10, swatch.width - 12))
            popupWidth: styleMetrics.advanceWidth + 40
            TextMetrics { id: shownMetrics; font: styleBox.font; text: styleBox.displayText }
            TextMetrics {
                id: styleMetrics
                font: styleBox.font
                text: card.styles.reduce(function (a, v) { return v.name.length > a.length ? v.name : a }, "")
            }
            implicitHeight: 30
            font.pixelSize: 13
            x: swatch.x + swatch.width - width - 6
            y: swatch.y + swatch.height - height - 6
            model: card.styles.map(function (v) { return v.name })
            currentIndex: Math.max(0, card.styles.map(function (v) { return v.id }).indexOf(card.chosenStyle))
            onActivated: function (i) {
                var err = root.backend.setThemeStyle(card.themeId, card.styles[i].id)
                if (err !== "") { if (Window.window) Window.window.toast(err); return }
                if (card.selected) root.themeChanged()
                root.reload()
            }
        }
        // an open padlock: the theme runs code outside the sandbox (top left of the preview, dark like the remove button)
        Rectangle {
            visible: card.unsandboxed
            x: swatch.x + 6
            y: swatch.y + 6
            width: 26; height: 24; radius: 12
            color: Qt.rgba(0, 0, 0, 0.55)
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, 0.25)
            Item {
                anchors.centerIn: parent
                width: 12; height: 14
                // the lock's body and its shackle, lifted on one side
                Rectangle { x: 0; y: 6; width: 12; height: 8; radius: 2; color: "#ffd257" }
                Shape {
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath {
                        strokeColor: "#ffd257"
                        strokeWidth: 1.7
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        PathSvg { path: "M 2.6 6 L 2.6 3.6 A 3.4 3.4 0 0 1 9.4 3.6 L 9.4 1.5" }
                    }
                }
            }
            // hovering shows what that means (clicks still go to the card)
            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.NoButton
                onContainsMouseChanged: containsMouse ? root.showJsTip(parent, card.jsReason) : jsTip.close()
            }
        }
        // remove a theme you added (built-in ones stay): in the preview's top right corner, dark and
        // round so it stays readable on any preview
        Rectangle {
            id: removeBtn
            visible: card.removable
            x: swatch.x + swatch.width - width - 6
            y: swatch.y + 6
            width: 24; height: 24; radius: 12
            color: rmMouse.containsMouse ? Qt.rgba(0.85, 0.2, 0.22, 0.95) : Qt.rgba(0, 0, 0, 0.5)
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, 0.25)
            Label { anchors.centerIn: parent; text: "✕"; font.pixelSize: 11; color: "white" }
            MouseArea {
                id: rmMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    var wasCurrent = card.selected
                    var err = root.backend.removeTheme(card.themeId)
                    if (err !== "") { if (Window.window) Window.window.toast(err); return }
                    if (wasCurrent) root.themeChanged()
                    root.reload()
                }
            }
        }
    }

    // laid out like the Sound library: full width with the same margin left and right
    readonly property real gridW: col.width
    readonly property int columns: Math.max(1, Math.floor((gridW + 12) / (240 + 12)))
    readonly property real cardW: Math.floor((gridW - (columns - 1) * 12) / columns)

    EbWheel { anchors.fill: parent; flick: scroll }
    Flickable {
        id: scroll
        anchors.fill: parent
        contentWidth: width
        contentHeight: col.implicitHeight
        clip: true
        interactive: false
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        ScrollBar.vertical: EbScrollBar {}

        ColumnLayout {
            id: col
            // Room for the scroll bar is kept once the content overflows, and given back only when it is clearly shorter than the
            // window: the narrower column wraps text differently, and a few pixels of that would otherwise flip this back and forth
            property bool scrollable: false
            function updateScrollable() {
                if (!scrollable && scroll.contentHeight > scroll.height + 0.5) scrollable = true
                else if (scrollable && scroll.contentHeight < scroll.height - 40) scrollable = false
            }
            Connections { target: scroll; function onContentHeightChanged() { col.updateScrollable() } function onHeightChanged() { col.updateScrollable() } }
            x: (Window.window ? Window.window.pageLeft : 32)
            width: scroll.width - (Window.window ? Window.window.pageLeft + Window.window.pageRight : 64) - (scrollable ? 12 : 0)
            spacing: 14

            Item { Layout.preferredHeight: Window.window && Window.window.newLayout ? 2 : 14 }
            // A warning for everyone who installs themes: they're other people's code.
            Rectangle {
                visible: !root.warningClosed
                Layout.fillWidth: true
                implicitHeight: warnCol.implicitHeight + 28
                radius: 12
                color: Qt.rgba(0.9, 0.28, 0.3, 0.13)
                border.width: 1
                border.color: Qt.rgba(0.9, 0.28, 0.3, root.acknowledged ? 0.35 : 0.7)
                // closes the warning (only once "I understand" is ticked)
                Item {
                    id: warnClose
                    anchors.top: parent.top
                    anchors.right: parent.right
                    anchors.topMargin: 8
                    anchors.rightMargin: 8
                    width: 28; height: 28
                    opacity: root.acknowledged ? (closeMouse.containsMouse ? 1 : 0.7) : 0.3
                    Rectangle { anchors.centerIn: parent; width: 14; height: 2; radius: 1; rotation: 45; color: "#e5484d" }
                    Rectangle { anchors.centerIn: parent; width: 14; height: 2; radius: 1; rotation: -45; color: "#e5484d" }
                    MouseArea {
                        id: closeMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: root.acknowledged ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: {
                            if (!root.acknowledged) {
                                if (Window.window) Window.window.toast(qsTr("Tick “I understand the risks” to close this"), 5000)
                                return
                            }
                            root.warningClosed = true
                            root.backend.setThemeWarningClosed(true)
                        }
                    }
                    Accessible.name: qsTr("Close")
                    Accessible.role: Accessible.Button
                }
                ColumnLayout {
                    id: warnCol
                    x: 16; y: 14
                    width: parent.width - 32
                    spacing: 8
                    RowLayout {
                        spacing: 10
                        Rectangle {
                            Layout.preferredWidth: 22; Layout.preferredHeight: 22
                            radius: 11
                            color: "#e5484d"
                            EbText { anchors.centerIn: parent; text: "!"; color: "white"; font.pixelSize: 14; font.weight: Font.Bold }
                        }
                        EbLabel { text: qsTr("Only install themes you trust"); font.pixelSize: 16; font.weight: Font.DemiBold; color: "#e5484d" }
                    }
                    EbLabel {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        text: qsTr("A theme from someone else contains code, and installing it comes with security risks. EasyBoard runs a theme's code in a sandbox that keeps it away from your files and the internet, but a theme can ask to run outside it. EasyBoard then shows you a warning and only installs it if you agree, and a theme you install that way can do anything you can on your computer. Only install themes from people you trust, and check that a theme's code is safe before you install it (a theme file is a zip archive: its .qml and .js files can be read in any text editor).")
                    }
                    CheckBox {
                        text: qsTr("I understand the risks")
                        checked: root.acknowledged
                        onToggled: root.setAcknowledged(checked)
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                EbLabel { text: qsTr("Themes"); font.pixelSize: Window.window && Window.window.newLayout ? 34 : 30; font.family: Window.window ? Window.window.titleFamily : Qt.application.font.family; font.weight: Window.window ? Window.window.titleWeight : Font.Medium; Layout.fillWidth: true }
            }
            RowLayout {
                Layout.fillWidth: true
                // (the button is taller than the text and sits level with its bottom: the row pulls in at the top
                // so the text keeps its place)
                Layout.topMargin: -20
                spacing: 12
                Label { 
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignBottom
                    wrapMode: Text.Wrap
                    opacity: 0.6
                    font.pixelSize: 13
                    textFormat: Text.StyledText
                    // (a near-white accent would vanish in the glow below: then links use the text color)
                    linkColor: palette.highlight.hslLightness > 0.85 ? palette.windowText : palette.highlight
                    // over a picture or an animated background: a soft shadow keeps it readable
                    layer.enabled: !!(Window.window && Window.window.wallpaperBehind)
                    layer.effect: MultiEffect {
                        shadowEnabled: true
                        shadowColor: palette.windowText.hslLightness > 0.5 ? "black" : "white"
                        shadowOpacity: 0.9
                        shadowBlur: 0.5
                        shadowVerticalOffset: 0
                        shadowHorizontalOffset: 0
                    }
                    text: qsTr("Click a theme to use it. Add one with + (an .ebtheme file, or drop it here), or put its folder in the <a href=\"folder\">themes folder</a>. <a href=\"docs\">How to make a theme</a>")
                    onLinkActivated: function (l) {
                        if (l === "docs")
                            Qt.openUrlExternally("https://github.com/MrRedstonia/EasyBoard/blob/main/THEMES.md")
                        else
                            root.backend.openThemesFolder()
                    }
                }
                    Rectangle {
                        id: addButton
                        Layout.preferredWidth: 36
                        Layout.preferredHeight: 36
                        Layout.alignment: Qt.AlignBottom
                        radius: 9
                        opacity: root.acknowledged ? 1 : 0.4
                        color: Window.window && Window.window.controlFill ? Window.window.controlFill(addMouse.pressed ? 2 : addMouse.containsMouse ? 1 : 0) : root.ink(0.08)
                        border.width: 1
                        border.color: root.ink(0.14)
                        // drawn rather than a "+" character: a font's "+" sits a little off center
                        Rectangle { anchors.centerIn: parent; width: 14; height: 2; radius: 1; color: palette.windowText }
                        Rectangle { anchors.centerIn: parent; width: 2; height: 14; radius: 1; color: palette.windowText }
                        MouseArea {
                            id: addMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.acknowledged ? zipDialog.openDialog() : (Window.window && Window.window.toast(qsTr("Read the warning at the top and tick “I understand” to install themes"), 5000))
                        }
                    }
            }

            Flow {
                Layout.fillWidth: true
                spacing: 12
                ThemeCard {
                    // EasyBoard's own look: always its own colors, not the active theme's
                    themeId: ""
                    name: qsTr("Default")
                    author: "EasyBoard"
                    description: qsTr("EasyBoard's own look: follows your system, with the options in Settings > Appearance.")
                    windowColor: Window.window ? Window.window.defaultLook.window : ""
                    accent: Window.window ? Window.window.defaultLook.accent : ""
                    textColor: Window.window ? Window.window.defaultLook.text : ""
                }
                Repeater {
                    model: root.themes
                    ThemeCard {
                        required property var modelData
                        themeId: modelData.id
                        name: modelData.name
                        author: modelData.author
                        version: modelData.builtin ? "" : (modelData.version || "")
                        description: modelData.description + (modelData.blocked ? "\n" + qsTr("Its code is not run: %1").arg(modelData.blocked) : "")
                        windowColor: modelData.window
                        accent: modelData.accent
                        textColor: modelData.text
                        preview: modelData.preview
                        removable: !modelData.builtin
                        unsandboxed: modelData.unsandboxed === true
                        jsReason: modelData.unsandboxedReason || ""
                        styles: modelData.styles || []
                        chosenStyle: modelData.style || ""
                    }
                }
            }
            Item { Layout.preferredHeight: 24 }
        }
    }

    // the padlock's hover card: what running outside the sandbox means, and the author's reason
    function showJsTip(tag, reason) {
        var p = tag.mapToItem(root, 0, tag.height + 6)
        jsTip.reason = reason
        jsTip.x = Math.max(8, Math.min(p.x, root.width - jsTip.width - 8))
        jsTip.y = p.y
        jsTip.open()
    }
    Popup {
        id: jsTip
        property string reason: ""
        parent: root
        width: 300
        padding: 12
        closePolicy: Popup.NoAutoClose
        background: Rectangle {
            radius: 12
            color: Window.window && Window.window.popupFill ? Window.window.popupFill(Qt.tint(Window.window.opaqueWindow, root.ink(0.08))) : Qt.tint(palette.window, root.ink(0.08))
            border.width: 1
            border.color: root.ink(0.18)
        }
        contentItem: ColumnLayout {
            spacing: 6
            Label {
                Layout.fillWidth: true
                text: qsTr("Sandbox turned off")
                font.weight: Font.DemiBold
                color: "#ffd257"
            }
            Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                font.pixelSize: 13
                opacity: 0.8
                text: qsTr("This theme turned the sandbox off. Its code runs with the same access as EasyBoard: it can read and change your files and connect to the internet.")
            }
            Label {
                Layout.fillWidth: true
                Layout.topMargin: 2
                wrapMode: Text.Wrap
                font.pixelSize: 13
                text: jsTip.reason !== "" ? qsTr("The author's reason: %1").arg(jsTip.reason)
                      : qsTr("The author did not say why the sandbox is off. That is usually a bad sign.")
                color: jsTip.reason !== "" ? palette.windowText : "#e5484d"
                font.weight: jsTip.reason !== "" ? Font.Normal : Font.DemiBold
            }
        }
    }

    // "This theme turns the sandbox off": shown before a theme zip that does is installed
    Popup {
        id: jsPopup
        property var theme: null
        function ask(t) { theme = t; open() }
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        focus: true
        width: 500
        padding: 24
        closePolicy: Popup.CloseOnEscape
        Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, 0.5) }
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 120 } }
        background: EbPopupBackground { kind: "dialog" }
        readonly property string reason: theme ? (theme.unsandboxedReason || theme.jsReason || "") : ""
        contentItem: ColumnLayout {
            spacing: 14
            EbLabel { 
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: qsTr("This theme turns the sandbox off")
                font.pixelSize: 20
                font.weight: Font.DemiBold
            }
            EbLabel { 
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                opacity: 0.8
                text: jsPopup.theme
                      ? (jsPopup.theme.author !== ""
                         ? qsTr("“%1” by %2 turns off the sandbox that keeps a theme's code contained.").arg(jsPopup.theme.name).arg(jsPopup.theme.author)
                         : qsTr("“%1” turns off the sandbox that keeps a theme's code contained.").arg(jsPopup.theme.name))
                        + " " + qsTr("Its code can then read and change your files and connect to the internet. Only install it if you trust the author.")
                      : ""
            }
            // the author's reason, or a warning in red when there is none
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: reasonCol.implicitHeight + 24
                radius: 10
                color: jsPopup.reason !== "" ? root.ink(0.06) : Qt.rgba(0.9, 0.28, 0.3, 0.12)
                border.width: 1
                border.color: jsPopup.reason !== "" ? root.ink(0.12) : Qt.rgba(0.9, 0.28, 0.3, 0.5)
                ColumnLayout {
                    id: reasonCol
                    x: 12; y: 12
                    width: parent.width - 24
                    spacing: 4
                    Label {
                        visible: jsPopup.reason !== ""
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        text: qsTr("Why the sandbox is off, according to the author:")
                        font.pixelSize: 13
                        opacity: 0.6
                    }
                    Label {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        text: jsPopup.reason !== "" ? jsPopup.reason
                              : qsTr("The author did not say why the sandbox is off. That is usually a bad sign.")
                        color: jsPopup.reason !== "" ? palette.windowText : "#e5484d"
                        font.weight: jsPopup.reason !== "" ? Font.Normal : Font.DemiBold
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 6
                spacing: 8
                Item { Layout.fillWidth: true }
                EbButton { text: qsTr("Cancel"); onClicked: jsPopup.close() }
                EbButton {
                    text: qsTr("Install")
                    accent: true
                    onClicked: {
                        var path = jsPopup.theme.path
                        jsPopup.close()
                        root.doInstall(path)
                    }
                }
            }
        }
    }

    // theme files can be dropped anywhere on the page
    DropArea {
        anchors.fill: parent
        onEntered: function (drag) {
            drag.accepted = drag.hasUrls && /\.(ebtheme|zip)$/i.test(drag.urls[0].toString())
        }
        onDropped: function (drop) {
            if (drop.hasUrls) root.installZip(root.backend.urlToPath(drop.urls[0].toString()))
        }
    }
}
