import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EasyBoard

// First start: a small window of its own (the main window opens when it is done) with three steps:
// welcome, audio devices, done. Like the update window it never wears a theme.
EbPlainWindow {
    id: win
    property var mainWindow: null
    signal finished()

    readonly property int fixedWidth: 640
    readonly property int fixedHeight: 600
    width: fixedWidth
    height: fixedHeight
    minimumWidth: fixedWidth
    maximumWidth: fixedWidth
    minimumHeight: fixedHeight
    maximumHeight: fixedHeight
    visible: true
    title: qsTr("EasyBoard Setup")
    flags: Qt.Window | Qt.FramelessWindowHint
    color: "transparent"

    // what EbTitleBar reads from its window
    readonly property var backendRef: backend
    readonly property real windowRadius: backend.platformWindowRadius() > 0 ? backend.platformWindowRadius() : 12
    readonly property bool windowBlurActive: false
    readonly property bool canMaximize: false
    property bool done: false
    // closing the window before the end quits (the main window was never opened)
    onClosing: if (!done) Qt.quit()
    // no system title bar means no system shadow: ask for one once the window has its surface
    Timer { interval: 200; running: win.visible; onTriggered: backend.windowShadow(win.windowRadius) }
    Timer { interval: 900; running: win.visible; onTriggered: backend.windowShadow(win.windowRadius) }

    property int step: backend.screenshotShow().indexOf("setup") === 0 ? Math.max(0, (parseInt(backend.screenshotShow().substring(5)) || 1) - 1) : 0

    // ---- devices
    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }
    property var inputs: []
    property var outputs: []
    property string defaultIn: ""
    property string defaultOut: ""
    property var virtualList: []
    property bool needsVirtual: backend.needsVirtualDevice()
    property string chosenIn: "@default"     // ("" = no input)
    property string chosenOut: ""            // ("" = the system's default)
    readonly property bool haveIn: inputs.length > 0
    readonly property bool haveOut: outputs.length > 0
    function defaultLabel(name) { return name !== "" ? qsTr("System Default (%1)").arg(name) : qsTr("System Default") }
    readonly property var inputModel: haveIn ? [{ id: "@default", label: defaultLabel(defaultIn) }].concat(inputs, [{ id: "", label: qsTr("No input") }]) : []
    readonly property var outputModel: haveOut ? [{ id: "", label: defaultLabel(defaultOut) }].concat(outputs) : []

    // Windows / macOS: find VB-Cable ourselves; only ask when it can't be found.
    readonly property string autoVirtual: {
        for (var i = 0; i < virtualList.length; i++)
            if (/cable input|cable in 16|vb-cable/i.test(virtualList[i])) return virtualList[i]
        return ""
    }
    readonly property bool askVirtual: needsVirtual && autoVirtual === ""

    function indexOfId(model, id) {
        for (var i = 0; i < model.length; i++) if (model[i].id === id) return i
        return -1
    }
    property string lastKey: ""
    function poll() {
        if (inputBox.popup.visible || outputBox.popup.visible || virtualBox.popup.visible) return   // not from under an open menu
        var i = backend.inputs(), o = backend.outputs(), d = backend.defaultDevices(), v = backend.virtualCandidates()
        var key = i + o + d + v
        if (key === lastKey) return
        lastKey = key
        var def = JSON.parse(d)
        inputs = JSON.parse(i)
        outputs = JSON.parse(o)
        defaultIn = def.input
        defaultOut = def.output
        var curV = virtualBox.currentIndex >= 0 ? virtualList[virtualBox.currentIndex] : ""
        virtualList = JSON.parse(v)
        virtualBox.currentIndex = virtualList.indexOf(curV)
        // a device that went away: back to the system's default
        var ii = indexOfId(inputModel, chosenIn)
        if (ii < 0) { chosenIn = "@default"; ii = 0 }
        inputBox.currentIndex = ii
        var oi = indexOfId(outputModel, chosenOut)
        if (oi < 0) { chosenOut = ""; oi = 0 }
        outputBox.currentIndex = oi
    }
    Component.onCompleted: { poll(); showLanguages() }
    // plugged in or removed while this is open
    Timer { interval: 1000; repeat: true; running: win.visible; onTriggered: win.poll() }

    readonly property bool canNext: step !== 1 || (haveOut && (!needsVirtual || autoVirtual !== "" || virtualBox.currentIndex >= 0))
    function next() {
        if (step < 2) { step++; return }
        done = true
        var out = chosenOut
        // no microphone found: no input
        var inp = haveIn ? chosenIn : ""
        backend.finishSetup(inp, out, true, needsVirtual ? (autoVirtual !== "" ? autoVirtual : virtualBox.currentText) : "")
        var installCommand = Qt.platform.os === "osx" && commandBox.checked
        var main = mainWindow
        win.finished()
        // macOS asks for the password; first let this window go away
        if (installCommand) Qt.callLater(function () {
            var err = backend.installCommand()
            if (main && err !== "" && err !== "cancelled") main.toast(qsTr("The easyboard command couldn't be installed: %1").arg(err))
        })
    }

    // ---- the window
    Rectangle {
        anchors.fill: parent
        radius: win.windowRadius
        color: palette.window
        border.width: 1
        border.color: win.ink(0.08)
    }

    EbTitleBar {
        id: titleBar
        z: 10
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: 40
    }

    // the language: only the flag on the button, the names in the menu
    property var languageList: []
    FontMetrics { id: langFm; font: languageBox.entryFont }
    readonly property real languageWidth: {
        var w = 0
        for (var i = 0; i < languageList.length; i++) w = Math.max(w, langFm.advanceWidth(languageList[i].name))
        return Math.ceil(w)
    }
    function buildLanguages() {
        var auto = backend.flagUrl("auto")
        var list = [{ code: "", name: qsTr("System"), flag: auto }]
        var all = JSON.parse(backend.languages())
        for (var i = 0; i < all.length; i++) list.push({ code: all[i].code, name: all[i].name, flag: backend.flagUrl(all[i].code) })
        return list
    }
    function showLanguages() {
        languageList = buildLanguages()
        languageBox.currentIndex = -1
        for (var k = 0; k < languageList.length; k++)
            if (languageList[k].code === backend.languageSetting()) languageBox.currentIndex = k
    }
    EbCombo {
        id: languageBox
        z: 10
        x: win.width - width - 12
        y: titleBar.height + 8
        width: 40
        height: 40
        showArrow: false
        iconOnly: true
        ToolTip.visible: hovered && !popup.visible
        ToolTip.delay: 600
        ToolTip.text: qsTr("Language")
        popupWidth: win.languageWidth + 72      // as wide as the one in Settings: its longest entry, the flag and the room around
        model: win.languageList
        textRole: "name"
        iconRole: "flag"
        onActivated: {
            backend.setLanguage(win.languageList[currentIndex].code)
            if (win.mainWindow) win.mainWindow.language = backend.language()
            // ("System" is written again in the new language)
            Qt.callLater(win.showLanguages)
        }
    }

    // back one step
    Item {
        id: back
        z: 10
        x: 12
        y: titleBar.height + 8
        width: 40; height: 40
        opacity: win.step > 0 ? 1 : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: 200 } }
        Rectangle {
            anchors.fill: parent
            radius: 20
            color: win.ink(backMouse.pressed ? 0.16 : 0.1)
            opacity: backMouse.containsMouse ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 90 } }
        }
        Canvas {
            anchors.centerIn: parent
            width: 20; height: 20
            readonly property color stroke: palette.windowText
            onStrokeChanged: requestPaint()
            onPaint: {
                var ctx = getContext("2d")
                ctx.reset()
                ctx.strokeStyle = stroke
                ctx.lineWidth = 2
                ctx.lineCap = "round"
                ctx.lineJoin = "round"
                ctx.beginPath()
                ctx.moveTo(17, 10); ctx.lineTo(3, 10)
                ctx.moveTo(9, 4); ctx.lineTo(3, 10); ctx.lineTo(9, 16)
                ctx.stroke()
            }
        }
        MouseArea {
            id: backMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: win.step > 0
            onClicked: win.step--
        }
        ToolTip.visible: backMouse.containsMouse
        ToolTip.delay: 600
        ToolTip.text: qsTr("Back")
    }

    component Title: EbText {
        Layout.alignment: Qt.AlignHCenter
        horizontalAlignment: Text.AlignHCenter
        color: palette.windowText
        font.family: "Nunito"
        font.weight: Font.Bold
        font.pixelSize: 34
    }
    component Body: EbText {
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        color: palette.windowText
        opacity: 0.7
        font.pixelSize: 16
        lineHeight: 1.1
    }
    component FieldLabel: EbText {
        color: palette.windowText
        font.pixelSize: 16
        font.weight: Font.DemiBold
    }
    component Hint: EbText {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: palette.windowText
        opacity: 0.55
        font.pixelSize: 13
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.topMargin: titleBar.height
        anchors.leftMargin: 48
        anchors.rightMargin: 48
        anchors.bottomMargin: 36
        spacing: 0

        // the steps slide across the whole window
        Item {
            id: pages
            Layout.fillWidth: true
            Layout.fillHeight: true

            // ---- 1: welcome
            ColumnLayout {
                id: page1
                readonly property int pageIndex: 0
                width: pages.width
                height: pages.height
                x: (pageIndex - win.step) * win.width
                enabled: pageIndex === win.step
                Behavior on x { NumberAnimation { duration: 550; easing.type: Easing.OutCubic } }
                spacing: 18
                Item { Layout.fillHeight: true }
                Image {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 104
                    Layout.preferredHeight: 104
                    sourceSize: Qt.size(208, 208)
                    smooth: true
                    source: win.backend.appIconUrl()
                }
                Title { Layout.topMargin: 6; text: qsTr("Welcome to EasyBoard") }
                Body {
                    Layout.leftMargin: 32
                    Layout.rightMargin: 32
                    text: qsTr("Play sound effects, memes and music with a click or a hotkey. Everyone in your voice chat, game or stream hears them through a virtual microphone, mixed with your own voice, and you hear them too.")
                }
                Item { Layout.fillHeight: true }
            }

            // ---- 2: audio devices
            ColumnLayout {
                id: page2
                readonly property int pageIndex: 1
                width: pages.width
                height: pages.height
                x: (pageIndex - win.step) * win.width
                enabled: pageIndex === win.step
                Behavior on x { NumberAnimation { duration: 550; easing.type: Easing.OutCubic } }
                spacing: 8
                Item { Layout.fillHeight: true }
                Title { text: qsTr("Choose your audio") }
                Body {
                    Layout.topMargin: 6
                    Layout.bottomMargin: 18
                    text: qsTr("Pick the microphone people hear you with, and where you want to hear the sounds.")
                }

                FieldLabel { text: qsTr("Input") }
                EbCombo {
                    id: inputBox
                    Layout.fillWidth: true
                    arrowSize: 22
                    enabled: win.haveIn
                    model: win.inputModel
                    textRole: "label"
                    displayText: win.haveIn ? currentText : qsTr("No Input Device Found")
                    onActivated: win.chosenIn = win.inputModel[currentIndex].id
                }
                Hint { text: qsTr("Your voice is mixed with the sounds.") }

                FieldLabel { Layout.topMargin: 14; text: qsTr("Output") }
                EbCombo {
                    id: outputBox
                    Layout.fillWidth: true
                    arrowSize: 22
                    enabled: win.haveOut
                    model: win.outputModel
                    textRole: "label"
                    displayText: win.haveOut ? currentText : qsTr("No Output Device Found")
                    onActivated: win.chosenOut = win.outputModel[currentIndex].id
                }
                Hint { text: win.haveOut ? qsTr("Where you hear the sounds.") : qsTr("Connect speakers or headphones to continue.") }

                // Windows / macOS: only when VB-Cable wasn't found
                FieldLabel { Layout.topMargin: 14; visible: win.askVirtual; text: qsTr("Virtual cable output") }
                EbCombo {
                    id: virtualBox
                    visible: win.askVirtual
                    Layout.fillWidth: true
                    arrowSize: 22
                    model: win.virtualList
                    currentIndex: -1
                    displayText: currentIndex < 0 ? qsTr("Select your virtual cable output") : currentText
                }
                Hint {
                    visible: win.needsVirtual
                    textFormat: Text.StyledText
                    linkColor: palette.highlight
                    onLinkActivated: function (l) { Qt.openUrlExternally(l) }
                    HoverHandler { cursorShape: parent.hoveredLink !== "" ? Qt.PointingHandCursor : Qt.ArrowCursor }
                    text: win.askVirtual
                        ? (Qt.platform.os === "windows"
                            ? qsTr("VB-Cable wasn't found. Download it <a href=\"https://vb-audio.com/Cable/\">here</a> (vb-audio.com/Cable), install it (then restart your PC) and restart EasyBoard.")
                            : qsTr("VB-Cable wasn't found. Download it <a href=\"https://vb-audio.com/Cable/\">here</a> (vb-audio.com/Cable), install it and restart EasyBoard."))
                        : (Qt.platform.os === "windows"
                            ? qsTr("EasyBoard will use VB-Cable. In Discord, OBS and other apps (or as your system default input), pick \"CABLE Output (VB-Audio Virtual Cable)\" as the microphone.")
                            : qsTr("EasyBoard will use VB-Cable. In your apps, pick \"VB-Cable\" as the microphone."))
                }
                // macOS: a dragged-in app can't put a command into Terminal's PATH itself, so it's done here
                // (Windows' installer and the Linux packages do it themselves)
                EbSwitch {
                    id: commandBox
                    visible: Qt.platform.os === "osx"
                    Layout.topMargin: 10
                    checked: true
                    text: qsTr("Install the easyboard command for Terminal")
                }
                Item { Layout.fillHeight: true }
            }

            // ---- 3: done
            ColumnLayout {
                id: page3
                readonly property int pageIndex: 2
                width: pages.width
                height: pages.height
                x: (pageIndex - win.step) * win.width
                enabled: pageIndex === win.step
                Behavior on x { NumberAnimation { duration: 550; easing.type: Easing.OutCubic } }
                spacing: 18
                Item { Layout.fillHeight: true }
                Rectangle {
                    id: badge
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 96
                    Layout.preferredHeight: 96
                    radius: 48
                    color: win.accent
                    property real draw: 0       // how much of the tick is drawn (0..1)
                    scale: 0.6
                    opacity: 0
                    // the circle pops in and the tick is drawn right behind it
                    readonly property bool shown: win.step === 2
                    onShownChanged: { if (shown) pop.restart(); else { pop.stop(); scale = 0.6; opacity = 0; draw = 0 } }
                    Component.onCompleted: if (shown) pop.restart()
                    ParallelAnimation {
                        id: pop
                        NumberAnimation { target: badge; property: "scale"; from: 0.6; to: 1; duration: 340; easing.type: Easing.OutBack }
                        NumberAnimation { target: badge; property: "opacity"; from: 0; to: 1; duration: 180 }
                        SequentialAnimation {
                            PauseAnimation { duration: 230 }
                            NumberAnimation { target: badge; property: "draw"; from: 0; to: 1; duration: 340; easing.type: Easing.InOutCubic }
                        }
                    }
                    Canvas {
                        anchors.centerIn: parent
                        width: 48; height: 48
                        readonly property color stroke: palette.highlightedText
                        readonly property real draw: badge.draw
                        onStrokeChanged: requestPaint()
                        onDrawChanged: requestPaint()
                        onPaint: {
                            var ctx = getContext("2d")
                            ctx.reset()
                            if (draw <= 0) return
                            ctx.strokeStyle = stroke
                            ctx.lineWidth = 6
                            ctx.lineCap = "round"
                            ctx.lineJoin = "round"
                            // along the tick: down to the corner, then up to the right
                            var l1 = 14.9, l2 = 30.4, d = draw * (l1 + l2)
                            ctx.beginPath()
                            ctx.moveTo(8, 25)
                            if (d <= l1) {
                                ctx.lineTo(8 + 11 * d / l1, 25 + 10 * d / l1)
                            } else {
                                ctx.lineTo(19, 35)
                                var t = (d - l1) / l2
                                ctx.lineTo(19 + 21 * t, 35 - 22 * t)
                            }
                            ctx.stroke()
                        }
                    }
                }
                Title { Layout.topMargin: 6; text: qsTr("Setup complete") }
                Body {
                    Layout.leftMargin: 52
                    Layout.rightMargin: 52
                    text: qsTr("EasyBoard is ready. You can change these choices at any time in Settings.")
                }
                Item { Layout.fillHeight: true }
            }
        }

        // step dots
        Row {
            Layout.alignment: Qt.AlignHCenter
            Layout.bottomMargin: 20
            spacing: 8
            Repeater {
                model: 3
                Rectangle {
                    required property int index
                    width: index === win.step ? 24 : 8
                    height: 8
                    radius: 4
                    color: index === win.step ? win.accent : win.ink(0.22)
                    Behavior on width { NumberAnimation { duration: 320; easing.type: Easing.OutBack; easing.overshoot: 2 } }
                    Behavior on color { ColorAnimation { duration: 250 } }
                }
            }
        }

        EbButton {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: 240
            Layout.preferredHeight: 50
            accent: true
            enabled: win.canNext
            text: win.step === 2 ? qsTr("Get started") : qsTr("Next")
            font.pixelSize: 17
            font.weight: Font.DemiBold
            onClicked: win.next()
        }
    }
}
