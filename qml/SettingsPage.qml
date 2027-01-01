import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs

Item {
    id: root
    property var backend
    property var inputList: []
    property var outputList: []
    // the language menu: the system's setting first, then each language by its own name, with its flag
    property var languageList: []
    FontMetrics { id: labelFm; font.pixelSize: 15 }
    readonly property int labelWidth: {
        var t = [qsTr("Personal volume"), Qt.platform.os === "linux" ? qsTr("EasyBoard Sink volume") : qsTr("Soundboard volume"),
                 root.needsVirtual ? qsTr("Microphone volume") : qsTr("EasyBoard Mic volume"), qsTr("Stop all sounds"), qsTr("Loop all sounds"),
                 qsTr("Mute Personal volume"), Qt.platform.os === "linux" ? qsTr("Mute EasyBoard Sink") : qsTr("Mute Soundboard volume"),
                 root.needsVirtual ? qsTr("Mute Microphone volume") : qsTr("Mute EasyBoard Mic")]
        var w = 180
        for (var i = 0; i < t.length; i++) w = Math.max(w, Math.ceil(labelFm.advanceWidth(t[i])) + 16)
        return Math.min(w, 200)
    }
    FontMetrics { id: langFm; font: languageBox.entryFont }
    readonly property real languageWidth: {
        var w = 0
        for (var i = 0; i < languageList.length; i++) w = Math.max(w, langFm.advanceWidth(languageList[i].name))
        return Math.ceil(w)
    }
    function buildLanguages() {
        var auto = backend.flagUrl("auto")
        var list = [{ code: "", name: qsTr("System"), flag: auto, buttonFlag: auto }]
        var all = JSON.parse(backend.languages())
        for (var i = 0; i < all.length; i++) { var f = backend.flagUrl(all[i].code); list.push({ code: all[i].code, name: all[i].name, flag: f, buttonFlag: f }) }
        return list
    }
    // the system's default first ("@default"), then the devices, and "No input" (empty id) last
    function defaultLabel(name) { return name !== "" ? qsTr("System Default (%1)").arg(name) : qsTr("System Default") }
    function withDefaults(raw, def) {
        return [{ id: "@default", label: defaultLabel(def.input) }].concat(JSON.parse(raw), [{ id: "", label: qsTr("No input") }])
    }
    function outputsWithDefault(raw, def) { return [{ id: "", label: defaultLabel(def.output) }].concat(JSON.parse(raw)) }
    readonly property bool hasInput: inputBox.currentIndex >= 0 && inputList[inputBox.currentIndex].id !== ""
    property var virtualList: []
    property bool needsVirtual: backend ? backend.needsVirtualDevice() : false
    property bool loading: false
    component MuteButton: Rectangle {
        id: mb
        property int which: 0
        Layout.preferredWidth: 32
        Layout.preferredHeight: 32
        radius: Window.window && Window.window.controlRadius ? Window.window.controlRadius(32, 8) : 8
        ThemeSurface { anchors.fill: parent; z: -1; radius: parent.radius; control: true }
        scale: Window.window && Window.window.controlScale ? Window.window.controlScale(mbMouse.containsMouse, mbMouse.pressed, width) : 1
        Behavior on scale { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
        Shadow { z: -2; lift: 3; opacity: strength * 0.6 }
        Sheen { anchors.fill: parent; radius: parent.radius }
        color: Window.window && Window.window.controlFill ? Window.window.controlFill(mbMouse.pressed ? 2 : mbMouse.containsMouse ? 1 : 0)
             : (mbMouse.containsMouse ? root.ink(0.13) : root.ink(0.08))
        border.width: (Window.window && Window.window.edge ? Window.window.edge(1) : 1)
        border.color: root.ink(0.14)
        Image {
            anchors.centerIn: parent
            width: 18; height: 18
            sourceSize: Qt.size(36, 36)
            source: root.backend ? root.backend.iconUrl(root.muted[mb.which] ? "muted" : "speaker", String(palette.windowText)) : ""
        }
        MouseArea {
            id: mbMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.backend.toggleMute(["personal", "sink", "mic"][mb.which])
        }
    }
    readonly property var muted: Window.window ? Window.window.muted : [false, false, false]
    property bool checking: false
    property string updateText: ""

    // `automatic`: the result of the check made at startup, where "up to date" is not worth saying
    function showUpdate(raw, automatic) {
        if (!raw) return
        var r = JSON.parse(raw)
        // (a newer version has no text here: the check opens the update window)
        if (r.state === "available")
            updateText = ""
        else if (r.state === "uptodate") {
            updateText = automatic ? "" : r.message ? r.message : qsTr("You're up to date (version %1).").arg(r.current)
            upToDateTimer.restart()
        } else
            updateText = r.message
    }
    Timer { id: upToDateTimer; interval: 5000; onTriggered: root.updateText = "" }
    Timer {
        interval: 300; repeat: true; running: root.checking
        onTriggered: {
            var r = root.backend.updateResult()
            if (r !== "") {
                root.checking = false
                root.showUpdate(r)
                var info = JSON.parse(r)
                if (info.state === "available") root.Window.window.showUpdateDialog(info)
            }
        }
    }
    readonly property string autoVirtual: {
        for (var i = 0; i < virtualList.length; i++)
            if (/cable input|cable in 16|vb-cable/i.test(virtualList[i])) return virtualList[i]
        return ""
    }
    readonly property bool askVirtual: needsVirtual && autoVirtual === ""

    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    property string lastInputsRaw: ""
    // the device lists come from a cache at once; a moment later they are checked again in case a
    // microphone was plugged in or removed
    Timer {
        id: devTimer
        interval: 1500
        repeat: true
        running: root.visible   // keeps checking while the page stays open
        onTriggered: root.refreshDevices()
    }
    // the drop-downs of the devices, made again when the devices changed (or the language: "System Default" and "No input")
    function refreshDevices() {
        if (inputBox.popup.visible || outputBox.popup.visible || virtualBox.popup.visible) return   // don't pull the list from under an open menu
        var raw = backend.inputs()
        var rawOut = backend.outputs()
        var defRaw = backend.defaultDevices()
        var key = raw + rawOut + defRaw
        if (key === lastInputsRaw) return
        lastInputsRaw = key
        var def = JSON.parse(defRaw)
        var cur = inputBox.currentIndex >= 0 ? inputList[inputBox.currentIndex].id : ""
        var curO = outputBox.currentIndex >= 0 ? outputList[outputBox.currentIndex].id : ""
        var curV = virtualBox.currentIndex >= 0 ? virtualList[virtualBox.currentIndex] : ""
        loading = true
        inputList = withDefaults(raw, def)
        outputList = outputsWithDefault(rawOut, def)
        virtualList = JSON.parse(backend.virtualCandidates())
        inputBox.currentIndex = -1
        for (var i = 0; i < inputList.length; i++) if (inputList[i].id === cur) inputBox.currentIndex = i
        outputBox.currentIndex = -1
        for (var j = 0; j < outputList.length; j++) if (outputList[j].id === curO) outputBox.currentIndex = j
        virtualBox.currentIndex = virtualList.indexOf(curV)
        loading = false
    }
    function refresh() {
        if (!backend) return
        loading = true
        var raw = backend.inputs()
        var rawOut = backend.outputs()
        var defRaw = backend.defaultDevices()
        lastInputsRaw = raw + rawOut + defRaw
        var def = JSON.parse(defRaw)
        inputList = withDefaults(raw, def)
        outputList = outputsWithDefault(rawOut, def)
        virtualList = JSON.parse(backend.virtualCandidates())
        devTimer.restart()
        var s = JSON.parse(backend.settings())
        inputBox.currentIndex = -1
        for (var i = 0; i < inputList.length; i++)
            if (inputList[i].id === s.input) inputBox.currentIndex = i
        outputBox.currentIndex = -1
        for (var j = 0; j < outputList.length; j++)
            if (outputList[j].id === s.output) outputBox.currentIndex = j
        virtualBox.currentIndex = virtualList.indexOf(s.virtualDevice)
        localSlider.value = Math.round(s.volumeLocal * 100) / 100
        virtualSlider.value = Math.round(s.volumeVirtual * 100) / 100
        micSlider.value = Math.round(s.volumeMic * 100) / 100
        stopHk.value = s.hotkeyStopAll
        loopHk.value = s.hotkeyLoopAll
        mutePersonalHk.value = s.hotkeyMutePersonal
        muteSinkHk.value = s.hotkeyMuteSink
        muteMicHk.value = s.hotkeyMuteMic
        launchBox.checked = s.launchOnStartup
        minimizedBox.checked = s.startMinimized
        trayBox.checked = s.closeToTray
        updBox.checked = s.checkUpdates
        refreshLanguages()
        followBox.checked = s.themeFollow
        trayFollowBox.checked = s.trayFollow
        trayThemeBox.currentIndex = s.trayDark ? 0 : 1
        themeBox.currentIndex = s.themeDark ? 0 : 1
        tintBox.checked = s.tint
        idsBox.checked = s.showIds
        wpBox.checked = s.wallpaperOn
        wallpaperSet = s.wallpaperSet
        wpMode = s.wallpaperMode
        wpShadow.checked = s.wallpaperTextShadow
        wpBlur.value = s.wallpaperBlur
        wpOpacity.value = s.wallpaperOpacity
        wpBright.value = s.wallpaperBrightness
        showUpdate(backend.updateResult(), true)
        loading = false
    }

    function apply() {
        if (loading || !backend) return
        backend.applySettings(
            inputBox.currentIndex >= 0 ? inputList[inputBox.currentIndex].id : "",
            true,
            virtualBox.currentIndex >= 0 ? virtualList[virtualBox.currentIndex] : "",
            localSlider.value, virtualSlider.value)
    }

    // ---- background picture
    // a theme decides the light/dark look, the accent tint and the background itself
    readonly property bool themed: Window.window ? Window.window.themed : false
    property bool wallpaperSet: false
    property string wpMode: "board"      // "board" | "behind" | "all"
    // the background picture's preview, choices and sliders all share this width
    readonly property int wpWidth: 320
    property bool fetchingWallpaper: false
    function isImageFile(p) { return /\.(png|jpe?g|webp|avif|heic|heif|bmp|gif|svg)$/i.test(p) }
    function isWebLink(u) { return /^https?:\/\//i.test(u) }
    // (a Timer can't reach the window itself: Window.window only works on visual items)
    function showError(m) { if (Window.window) Window.window.toast(m) }
    function applyWallpaper() {
        if (loading || !backend) return
        backend.setWallpaperOptions(wpBox.checked, wpMode, wpBlur.value, wpOpacity.value, wpBright.value, wpShadow.checked)
    }
    function useWallpaper(path) {
        var err = backend.setWallpaperFile(path)
        if (err !== "") { if (Window.window) Window.window.toast(err); return }
        wallpaperSet = true
        applyWallpaper()
    }
    // a picture dropped as a web link is downloaded first; one from disk is used as it is, or
    // converted first when it's in a format Qt can't show (WebP, AVIF, HEIC...)
    function fetchWallpaper(u) {
        fetchingWallpaper = true
        if (isWebLink(u)) backend.imageFromUrl(u)
        else backend.prepareImage(u)
        wpFetchTimer.start()
    }
    Timer {
        id: wpFetchTimer
        interval: 150
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            var r = JSON.parse(root.backend.imageFetchState())
            if (r.state === "loading") return
            stop()
            root.fetchingWallpaper = false
            if (r.state === "done") root.useWallpaper(r.path)
            else if (r.state === "error") root.showError(r.error)
        }
    }
    EbFileDialog {
        backend: root.backend
        id: wpDialog
        title: qsTr("Choose a background picture")
        nameFilters: [qsTr("Pictures (*.png *.jpg *.jpeg *.webp *.avif *.heic *.heif *.bmp *.gif *.svg)"), qsTr("All files (*)")]
        onAccepted: root.fetchWallpaper(root.backend.urlToPath(selectedFile.toString()))
    }

    // ---- release notes (Markdown from GitHub, or the copy shipped with the app)
    function showNotes() { notesPopup.show(root.backend.releaseNotes()) }
    ReleaseNotesPopup { id: notesPopup }

    function applyAppearance() {
        if (loading || !backend) return
        backend.setAppearance(followBox.checked, themeBox.currentIndex === 0, trayFollowBox.checked, trayThemeBox.currentIndex === 0, tintBox.checked, idsBox.checked)
    }

    // Re-reads just the three volumes (used when they were changed from the command line).
    function refreshVolumes() {
        if (!backend) return
        var s = JSON.parse(backend.settings())
        loading = true
        localSlider.value = Math.round(s.volumeLocal * 100) / 100
        virtualSlider.value = Math.round(s.volumeVirtual * 100) / 100
        micSlider.value = Math.round(s.volumeMic * 100) / 100
        loading = false
    }

    function applyHotkeys() {
        if (loading || !backend) return
        backend.setAppHotkeys(stopHk.value, loopHk.value, mutePersonalHk.value, muteSinkHk.value, muteMicHk.value)
    }

    function applyBehavior() {
        if (loading || !backend) return
        backend.setBehavior(launchBox.checked, minimizedBox.checked, trayBox.checked)
    }

    function refreshLanguages() {
        languageList = buildLanguages()
        languageBox.currentIndex = -1
        for (var k = 0; k < languageList.length; k++)
            if (languageList[k].code === backend.languageSetting()) languageBox.currentIndex = k
    }
    // "System" is made again in the new language
    Connections { target: root.Window.window; function onLanguageChanged() { root.refreshLanguages(); root.lastInputsRaw = ""; root.refreshDevices() } }
    Component.onCompleted: refresh()

    EbWheel { anchors.fill: parent; flick: scroll }

    Flickable {
        id: scroll
        anchors.fill: parent
        readonly property real availableWidth: width
        contentWidth: width
        contentHeight: col.implicitHeight
        clip: true
        interactive: false          // wheel + scroll bar only, no click-and-drag scrolling
        boundsBehavior: Flickable.StopAtBounds
        boundsMovement: Flickable.StopAtBounds
        rebound: Transition { NumberAnimation { properties: "x,y"; duration: 0 } }
        flickableDirection: Flickable.VerticalFlick
        ScrollBar.vertical: EbScrollBar {}

        ColumnLayout {
            id: col
            x: (Window.window ? Window.window.pageLeft : 32)
            width: Math.min(scroll.availableWidth - (Window.window ? Window.window.pageLeft + Window.window.pageRight : 64), 500)
            spacing: 14

            Item { Layout.preferredHeight: Window.window && Window.window.newLayout ? 2 : 14 }

            EbLabel { text: qsTr("Settings"); font.pixelSize: Window.window && Window.window.newLayout ? 34 : 30; font.family: Window.window ? Window.window.titleFamily : Qt.application.font.family; font.weight: Window.window ? Window.window.titleWeight : Font.Medium }

            // -------- volumes
            EbLabel { text: qsTr("Volumes"); font.pixelSize: 20; font.weight: Font.DemiBold; Layout.topMargin: 8 }

            RowLayout {
                Layout.fillWidth: true
                EbLabel { text: qsTr("Personal volume"); Layout.preferredWidth: root.labelWidth; wrapMode: Text.Wrap; font.pixelSize: 15 }
                EbSlider { id: localSlider; Layout.fillWidth: true; stepSize: 0.01; snapMode: Slider.SnapAlways; enabled: !root.muted[0]; from: 0; to: 1.5; value: 1; onMoved: root.apply() }
                MuteButton { which: 0 }
                EbLabel { text: Math.round(localSlider.value * 100) + "%"; color: Math.round(localSlider.value * 100) > 100 ? "#e5484d" : palette.windowText; opacity: root.muted[0] ? 0.4 : 1; Layout.preferredWidth: 40; horizontalAlignment: Text.AlignRight }
            }
            RowLayout {
                Layout.fillWidth: true
                EbLabel { 
                    text: Qt.platform.os === "linux" ? qsTr("EasyBoard Sink volume") : qsTr("Soundboard volume")
                    Layout.preferredWidth: root.labelWidth; wrapMode: Text.Wrap; font.pixelSize: 15
                }
                EbSlider { id: virtualSlider; Layout.fillWidth: true; stepSize: 0.01; snapMode: Slider.SnapAlways; enabled: !root.muted[1]; from: 0; to: 1.5; value: 1; onMoved: root.apply() }
                MuteButton { which: 1 }
                EbLabel { text: Math.round(virtualSlider.value * 100) + "%"; color: Math.round(virtualSlider.value * 100) > 100 ? "#e5484d" : palette.windowText; opacity: root.muted[1] ? 0.4 : 1; Layout.preferredWidth: 40; horizontalAlignment: Text.AlignRight }
            }
            RowLayout {
                Layout.fillWidth: true
                visible: root.hasInput
                EbLabel { text: root.needsVirtual ? qsTr("Microphone volume") : qsTr("EasyBoard Mic volume"); Layout.preferredWidth: root.labelWidth; wrapMode: Text.Wrap; font.pixelSize: 15 }
                EbSlider {
                    id: micSlider
                    Layout.fillWidth: true
                    stepSize: 0.01
                    snapMode: Slider.SnapAlways
                    enabled: !root.muted[2]
                    from: 0; to: 1.5; value: 1
                    onMoved: { if (!root.loading && root.backend) root.backend.setMicVolume(value) }
                }
                MuteButton { which: 2 }
                EbLabel { text: Math.round(micSlider.value * 100) + "%"; color: Math.round(micSlider.value * 100) > 100 ? "#e5484d" : palette.windowText; opacity: root.muted[2] ? 0.4 : 1; Layout.preferredWidth: 40; horizontalAlignment: Text.AlignRight }
            }

            // -------- devices
            EbLabel { text: qsTr("Input"); font.pixelSize: 20; font.weight: Font.DemiBold; Layout.topMargin: 16 }
            EbCombo {
                id: inputBox
                Layout.fillWidth: true
                model: root.inputList
                textRole: "label"
                displayText: currentIndex < 0 ? qsTr("Please Select Your Input") : currentText
                onActivated: root.apply()
            }
            EbLabel { 
                visible: root.needsVirtual
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                opacity: 0.6
                font.pixelSize: 13
                text: Qt.platform.os === "windows"
                    ? qsTr("Remember to choose \"CABLE Output (VB-Audio Virtual Cable)\" as your microphone in apps or as the system default")
                    : qsTr("Remember to choose \"VB-Cable\" as your microphone in apps or as the system default")
            }

            EbLabel { text: qsTr("Output"); font.pixelSize: 20; font.weight: Font.DemiBold; Layout.topMargin: 16 }
            EbCombo {
                id: outputBox
                Layout.fillWidth: true
                model: root.outputList
                textRole: "label"
                displayText: currentIndex < 0 ? qsTr("Please Select Your Output") : currentText
                onActivated: { if (!root.loading && root.backend) root.backend.setOutputDevice(root.outputList[currentIndex].id) }
            }

            // Only shown when the virtual cable (VB-Cable) was not found automatically.
            EbLabel { text: qsTr("Virtual cable output"); font.pixelSize: 20; font.weight: Font.DemiBold; visible: root.askVirtual; Layout.topMargin: 16 }
            EbCombo {
                id: virtualBox
                visible: root.askVirtual
                Layout.fillWidth: true
                model: root.virtualList
                displayText: currentIndex < 0 ? qsTr("Select your virtual cable output") : currentText
                onActivated: root.apply()
            }
            EbLabel { 
                visible: root.askVirtual
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                opacity: 0.6
                font.pixelSize: 13
                textFormat: Text.StyledText
                linkColor: palette.highlight
                onLinkActivated: function (l) { Qt.openUrlExternally(l) }
                text: Qt.platform.os === "windows"
                    ? qsTr("VB-Cable wasn't found. Download it <a href=\"https://vb-audio.com/Cable/\">here</a>, install it and restart EasyBoard.")
                    : qsTr("VB-Cable wasn't found. Download it <a href=\"https://vb-audio.com/Cable/\">here</a>, install it and restart EasyBoard.")
            }

            // -------- behavior
            EbLabel { text: qsTr("Behavior"); font.pixelSize: 20; font.weight: Font.DemiBold; Layout.topMargin: 16 }
            EbSwitch {
                id: launchBox
                text: qsTr("Launch on startup")
                onToggled: root.applyBehavior()
            }
            // only the launch at startup starts minimized; opened by hand, the window always shows
            EbSwitch {
                id: minimizedBox
                text: qsTr("Start minimized on startup")
                enabled: launchBox.checked
                onToggled: root.applyBehavior()
            }
            EbSwitch {
                id: trayBox
                text: qsTr("Close to system tray")
                onToggled: root.applyBehavior()
            }

            // -------- hotkeys
            EbLabel { text: qsTr("Hotkeys"); font.pixelSize: 20; font.weight: Font.DemiBold; Layout.topMargin: 16 }
            RowLayout {
                Layout.fillWidth: true
                EbLabel { text: qsTr("Stop all sounds"); Layout.preferredWidth: root.labelWidth; wrapMode: Text.Wrap; font.pixelSize: 15 }
                EbHotkey { id: stopHk; Layout.fillWidth: true; onEdited: root.applyHotkeys() }
            }
            RowLayout {
                Layout.fillWidth: true
                EbLabel { text: qsTr("Loop all sounds"); Layout.preferredWidth: root.labelWidth; wrapMode: Text.Wrap; font.pixelSize: 15 }
                EbHotkey { id: loopHk; Layout.fillWidth: true; onEdited: root.applyHotkeys() }
            }
            RowLayout {
                Layout.fillWidth: true
                EbLabel { text: qsTr("Mute Personal volume"); Layout.preferredWidth: root.labelWidth; wrapMode: Text.Wrap; font.pixelSize: 15 }
                EbHotkey { id: mutePersonalHk; Layout.fillWidth: true; onEdited: root.applyHotkeys() }
            }
            RowLayout {
                Layout.fillWidth: true
                EbLabel { text: Qt.platform.os === "linux" ? qsTr("Mute EasyBoard Sink") : qsTr("Mute Soundboard volume"); Layout.preferredWidth: root.labelWidth; wrapMode: Text.Wrap; font.pixelSize: 15 }
                EbHotkey { id: muteSinkHk; Layout.fillWidth: true; onEdited: root.applyHotkeys() }
            }
            RowLayout {
                Layout.fillWidth: true
                EbLabel { text: root.needsVirtual ? qsTr("Mute Microphone volume") : qsTr("Mute EasyBoard Mic"); Layout.preferredWidth: root.labelWidth; wrapMode: Text.Wrap; font.pixelSize: 15 }
                EbHotkey { id: muteMicHk; Layout.fillWidth: true; onEdited: root.applyHotkeys() }
            }

            // -------- appearance
            EbLabel { text: qsTr("Appearance"); font.pixelSize: 20; font.weight: Font.DemiBold; Layout.topMargin: 16 }
            EbLabel { 
                visible: root.themed
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                opacity: 0.6
                font.pixelSize: 13
                text: root.themed ? qsTr("The theme \"%1\" is in use, so the theme, accent tint and background picture options are turned off. Choose \"Default\" on the Themes page to use them.").arg(Window.window.theme.name) : ""
            }
            EbSwitch {
                id: followBox
                enabled: !root.themed
                text: qsTr("App follows system theme")
                onToggled: root.applyAppearance()
            }
            EbCombo {
                id: themeBox
                visible: !followBox.checked
                enabled: !root.themed
                Layout.preferredWidth: 160
                model: [qsTr("Dark"), qsTr("Light")]
                onActivated: root.applyAppearance()
            }
            EbSwitch {
                id: trayFollowBox
                text: qsTr("Tray follows system theme")
                onToggled: root.applyAppearance()
            }
            EbCombo {
                id: trayThemeBox
                visible: !trayFollowBox.checked
                Layout.preferredWidth: 160
                model: [qsTr("Dark"), qsTr("Light")]
                onActivated: root.applyAppearance()
            }
            EbSwitch {
                id: tintBox
                enabled: !root.themed
                text: qsTr("Tint the app with the accent color")
                onToggled: root.applyAppearance()
            }
            EbSwitch {
                id: idsBox
                text: qsTr("Show sound IDs on the board")
                onToggled: root.applyAppearance()
            }
            // background picture: set a little apart from the switches above
            EbSwitch {
                id: wpBox
                enabled: !root.themed
                Layout.topMargin: 14
                text: qsTr("Use a picture as the background")
                onToggled: root.applyWallpaper()
            }
            ColumnLayout {
                id: wpGroup
                visible: wpBox.checked && !root.themed
                Layout.fillWidth: true
                Layout.bottomMargin: 8
                spacing: 10

                // preview + drop zone: a file from your computer or a picture / link from a browser
                Rectangle {
                    id: wpDropBox
                    Layout.preferredWidth: root.wpWidth
                    Layout.maximumWidth: root.wpWidth
                    Layout.preferredHeight: 200
                    radius: 12
                    // always solid: the window's own background never shows through the preview
                    color: Window.window ? Qt.tint(Window.window.opaqueWindow, root.ink(0.06)) : root.ink(0.06)
                    border.width: wpDrop.containsDrag ? 3 : 1
                    border.color: wpDrop.containsDrag ? palette.highlight : root.ink(0.14)
                    Wallpaper {
                        anchors.fill: parent
                        anchors.margins: 1
                        radius: wpDropBox.radius - 1
                        settings: Window.window ? Window.window.wallpaper : ({ url: "", blur: 0, opacity: 1, brightness: 1 })
                    }
                    EbLabel { 
                        anchors.centerIn: parent
                        visible: root.fetchingWallpaper || !root.wallpaperSet
                        text: root.fetchingWallpaper ? qsTr("Downloading…") : qsTr("Drop a picture here")
                        opacity: 0.6
                    }
                    DropArea {
                        id: wpDrop
                        anchors.fill: parent
                        onEntered: function (drag) {
                            var ok = false
                            if (drag.hasUrls)
                                for (var i = 0; i < drag.urls.length; i++) {
                                    var u = drag.urls[i].toString()
                                    if (root.isWebLink(u) || root.isImageFile(root.backend.urlToPath(u))) ok = true
                                }
                            if (!ok && drag.hasText && root.isWebLink(drag.text.trim())) ok = true
                            drag.accepted = ok
                        }
                        onDropped: function (drop) {
                            var p = Window.window ? Window.window.droppedPicture(drop) : ""
                            if (p !== "") root.fetchWallpaper(p)
                        }
                    }
                    Row {
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 10
                        spacing: 6
                        // clear the current picture (a backspace key, as for sound files)
                        EbButton {
                            translucent: true       // see-through over the picture, whatever the mode below
                            visible: root.wallpaperSet
                            implicitWidth: 34
                            implicitHeight: 34
                            leftPadding: 0; rightPadding: 0
                            onClicked: { root.backend.clearWallpaper(); root.wallpaperSet = false }
                            Image {
                                anchors.centerIn: parent
                                width: 18; height: 18
                                sourceSize: Qt.size(36, 36)
                                source: Window.window ? Window.window.iconFor("backspace", palette.windowText) : ""
                                fillMode: Image.PreserveAspectFit
                            }
                            ToolTip.visible: hovered; ToolTip.delay: 500; ToolTip.text: qsTr("Clear picture")
                        }
                        EbButton {
                            translucent: true
                            implicitHeight: 34
                            text: root.wallpaperSet ? qsTr("Change picture…") : qsTr("Choose picture…")
                            onClicked: wpDialog.openDialog()
                        }
                    }
                }

                EbLabel { text: qsTr("Picture should appear"); Layout.topMargin: 4 }
                // the three choices side by side, as wide as the sliders together; long names wrap onto two lines
                RowLayout {
                    Layout.preferredWidth: root.wpWidth
                    Layout.maximumWidth: root.wpWidth
                    spacing: 8
                    Repeater {
                        model: [
                            { mode: "board", text: qsTr("In soundboard section only") },
                            { mode: "behind", text: qsTr("In the background") },
                            { mode: "all", text: qsTr("Behind UI elements") }
                        ]
                        EbButton {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1          // equal thirds
                            Layout.fillHeight: true
                            wrap: true
                            font.pixelSize: 13
                            leftPadding: 6
                            rightPadding: 6
                            text: modelData.text
                            accent: root.wpMode === modelData.mode
                            onClicked: { root.wpMode = modelData.mode; root.applyWallpaper() }
                        }
                    }
                }

                RowLayout {
                    Layout.preferredWidth: root.wpWidth
                    Layout.maximumWidth: root.wpWidth
                    Layout.topMargin: 4
                    EbLabel { text: qsTr("Blur"); Layout.preferredWidth: 80 }
                    EbSlider { id: wpBlur; Layout.fillWidth: true; from: 0; to: 1; value: 0; onMoved: root.applyWallpaper() }
                    EbLabel { text: Math.round(wpBlur.value * 100) + "%"; Layout.preferredWidth: 40; horizontalAlignment: Text.AlignRight }
                }
                RowLayout {
                    Layout.preferredWidth: root.wpWidth
                    Layout.maximumWidth: root.wpWidth
                    EbLabel { text: qsTr("Opacity"); Layout.preferredWidth: 80 }
                    EbSlider { id: wpOpacity; Layout.fillWidth: true; from: 0; to: 1; value: 1; onMoved: root.applyWallpaper() }
                    EbLabel { text: Math.round(wpOpacity.value * 100) + "%"; Layout.preferredWidth: 40; horizontalAlignment: Text.AlignRight }
                }
                RowLayout {
                    Layout.preferredWidth: root.wpWidth
                    Layout.maximumWidth: root.wpWidth
                    EbLabel { text: qsTr("Brightness"); Layout.preferredWidth: 80 }
                    EbSlider { id: wpBright; Layout.fillWidth: true; from: 0; to: 2; value: 1; onMoved: root.applyWallpaper() }
                    EbLabel { text: Math.round(wpBright.value * 100) + "%"; Layout.preferredWidth: 40; horizontalAlignment: Text.AlignRight }
                }
                EbSwitch {
                    id: wpShadow
                    text: qsTr("Add shadows to text")
                    onToggled: root.applyWallpaper()
                }
            }

            // -------- updates
            EbLabel { text: qsTr("Updates"); font.pixelSize: 20; font.weight: Font.DemiBold; Layout.topMargin: 16 }
            EbSwitch {
                id: updBox
                text: qsTr("Check for updates on startup")
                onToggled: { if (!root.loading && root.backend) root.backend.setCheckUpdates(checked) }
            }
            EbButton {
                text: root.checking ? qsTr("Checking…") : qsTr("Check for updates")
                enabled: !root.checking
                onClicked: { upToDateTimer.stop(); root.updateText = ""; root.checking = true; root.backend.startUpdateCheck() }
            }
            // the result goes under the button, over the empty space above the next heading, so the layout does not change
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 0
                Layout.topMargin: -8
                Layout.bottomMargin: -6
                EbLabel {
                    width: parent.width
                    wrapMode: Text.Wrap
                    textFormat: Text.StyledText
                    linkColor: palette.highlight
                    text: root.updateText
                    onLinkActivated: function (l) { Qt.openUrlExternally(l) }
                }
            }

            // -------- language
            EbLabel { text: qsTr("Language"); font.pixelSize: 20; font.weight: Font.DemiBold; Layout.topMargin: 16 }
            EbCombo {
                id: languageBox
                // as wide as its longest entry: flag, name and the arrow
                textPadding: 10
                arrowMargin: 10
                Layout.preferredWidth: root.languageWidth + 72
                model: root.languageList
                textRole: "name"
                iconRole: "flag"
                buttonIconRole: "buttonFlag"
                onActivated: {
                    if (root.loading || !root.backend) return
                    root.backend.setLanguage(root.languageList[currentIndex].code)
                    if (Window.window) Window.window.language = root.backend.language()
                }
            }

            // -------- about
            EbLabel { text: qsTr("About"); font.pixelSize: 20; font.weight: Font.DemiBold; Layout.topMargin: 32 }
            EbLabel { 
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: "EasyBoard " + (root.backend ? JSON.parse(root.backend.settings()).version : "") + "\nMrRedstonia · contact@mrredstonia.com"
                opacity: 0.55
            }
            EbLabel { 
                id: repoLink
                Layout.fillWidth: true
                textFormat: Text.RichText
                linkColor: palette.highlight
                // (rich text ignores linkColor: the color goes into the links themselves)
                readonly property string linkCss: "style=\"color:" + String(palette.highlight) + "\""
                text: "<a " + linkCss + " href=\"https://github.com/MrRedstonia/EasyBoard\">GitHub</a> · <a " + linkCss + " href=\"notes:\">" + qsTr("Release notes") + "</a>"
                onLinkActivated: function (link) {
                    if (link === "notes:") { notesPopup.show(root.backend.releaseNotes()) }
                    else Qt.openUrlExternally(link)
                }
                HoverHandler { cursorShape: repoLink.hoveredLink !== "" ? Qt.PointingHandCursor : Qt.ArrowCursor }
            }

            Item { Layout.preferredHeight: 24 }
        }
    }
}
