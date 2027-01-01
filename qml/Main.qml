import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects
import Qt.labs.platform as Platform
import EasyBoard

ApplicationWindow {
    id: win
    // The size it opens with: the one it had when EasyBoard last ran (set here, before the window is shown, so that the
    // system's first size for it is already the right one). The very first run opens at 1190 x 810 and then settles on a
    // width with room for 5 columns of tiles (see `restoreGeometry`).
    readonly property var savedGeometry: { var raw = backend.windowGeometry(); return raw === "" ? null : JSON.parse(raw) }
    width: savedGeometry ? Math.max(400, savedGeometry.width) : 1190
    height: savedGeometry ? Math.max(400, savedGeometry.height) : 810
    // Logical pixels: Qt scales them with the display's zoom, so this feels the same on every screen.
    // 810 is the whole window including its title bar. On a screen too short for that (high zoom on a
    // small display) it still fits.
    minimumWidth: 600
    minimumHeight: Math.min(810, Screen.desktopAvailableHeight > 0 ? Screen.desktopAvailableHeight : 810) - frameH
    title: "EasyBoard"
    // developer aid: EASYBOARD_SCREENSHOT=file.png (and EASYBOARD_SCREENSHOT_PAGE=studio ...) saves the window
    Timer {
        interval: 2500
        running: backend.screenshotPath() !== ""
        onTriggered: {
            var w = backend.screenshotShow()
            if (w === "add") { win.page = "board"; editor.openNew() }
            else if (w === "hide" || w === "crash") win.hide()
            else if (w === "settings-lost") configDialog.open()
            else if (w === "notes") { win.page = "settings"; notesShot.start() }
            else if (w === "sort") { win.page = "board"; board.openSortMenu() }
            else if (w === "edit" && win.sounds.length > 0) { win.page = "board"; editor.openEdit({ id: win.sounds[1].id, path: win.sounds[1].path, image: win.sounds[1].image, hotkey: win.sounds[1].hotkey, color: win.sounds[1].color, name: win.sounds[1].name, volume: win.sounds[1].volume, "loop": win.sounds[1]["loop"] }) }
            else if (w.indexOf("setup") === 0) {}
            else if (w.indexOf("theme:") === 0) { backend.setTheme(w.substring(6)); win.loadTheme() }
            else if (w !== "") win.page = w
        }
    }
    Timer { id: notesShot; interval: 700; onTriggered: if (settingsLoader.item) settingsLoader.item.showNotes() }
    // Ctrl+F: to the Soundboard (from any page) and into its search field
    Shortcut {
        sequences: [StandardKey.Find]
        enabled: win.setupDone
        onActivated: { win.page = "board"; Qt.callLater(board.focusSearch) }
    }
    Timer {
        interval: 40000
        running: backend.screenshotPath() !== ""
        onTriggered: { backend.saveScreenshot(); Qt.quit() }
    }
    // EasyBoard draws its own title bar (EbTitleBar) and resize edges
    flags: Qt.Window | Qt.FramelessWindowHint
    // (the first start has its own window first: see SetupWizard)
    visible: setupDone && !backend.startHidden()
    // Theme: EasyBoard defines its own neutral palette for light/dark (so "follow system" looks exactly
    // like picking dark/light by hand) and only takes the accent color from the system. The optional
    // tint mixes that accent into the surfaces.
    SystemPalette { id: sys; colorGroup: SystemPalette.Active }
    property bool themeFollow: true
    property bool themeDark: true
    property var muted: [false, false, false]
    property bool trayFollow: true
    property bool trayThemeDark: true
    property bool sysDark: true
    property bool tintSetting: false
    // a theme replaces the accent tint, the system light/dark choice and the background picture
    readonly property bool tintOn: tintSetting && !themed
    property bool showIds: true

    // ---- theme (Themes page; see THEMES.md). null = EasyBoard's own look
    property var theme: null
    readonly property bool themed: theme !== null
    // the new look's layout (floating sidebar, one spacing everywhere): the default look, and themes with <layout design="modern"/>
    readonly property bool newLayout: !themed || (theme.layout.design === "modern" && theme.sidebar.position === "left")
    property int themeRev: 0               // bumped on every theme change (icons are re-read)
    function loadTheme() {
        var raw = backend.themeJson()
        var t = raw === "" ? null : JSON.parse(raw)
        // Qt's own palette first, so menus and pop-ups open in the theme's colors right away
        var spec = ""
        if (t) {
            var map = { window: "window", windowText: "text", base: "base", text: "text", button: "button",
                        buttonText: "text", highlight: "accent", highlightedText: "highlightedText",
                        toolTipBase: "tooltip", toolTipText: "text", link: "accent", linkVisited: "accent" }
            for (var role in map) if (t.colors[map[role]]) spec += role + "=" + t.colors[map[role]] + ";"
        }
        backend.applyThemePalette(spec)
        // (first: everything that changes size because of the new theme must not animate)
        themeSwitching = true
        themeSwitchTimer.restart()
        theme = t
        themeRev++
        styleToolTips()
    }
    // just after a theme is applied, layouts jump to their new size instead of animating there (the dock
    // would otherwise visibly shrink from the old sidebar's size)
    property bool themeSwitching: false
    Timer { id: themeSwitchTimer; interval: 400; onTriggered: win.themeSwitching = false }

    // ---- tooltips: every tooltip in the app is one shared ToolTip; a theme's <replace part="tooltip"> draws it,
    // otherwise the normal one is used
    property var sharedTip: null
    property bool tipReplaced: false
    Item { Component.onCompleted: { win.sharedTip = ToolTip.toolTip; win.styleToolTips() } }
    // a theme's tooltip from the sandbox: this item is the tooltip, the part is drawn into it
    Component {
        id: sandboxTipComponent
        Item {
            id: sbTip
            property string text: ""
            property string partUrl: ""
            implicitWidth: sbPart.implicitWidth
            implicitHeight: sbPart.implicitHeight
            SandboxPart { id: sbPart; anchors.fill: parent; source: sbTip.partUrl; values: ({ text: sbTip.text }) }
        }
    }
    Component { id: ebTipComponent; EbTip {} }
    Component { id: tipHolderComponent; Item {} }
    function styleToolTips() {
        if (!sharedTip) return
        var url = part("tooltip")
        var comp = null
        if (url !== "") comp = win.sandboxedParts ? sandboxTipComponent : Qt.createComponent(url)
        else if (!themed) comp = ebTipComponent
        if (comp === null) {
            // never replaced yet: Qt's own tooltip stays as it is
            if (!tipReplaced) return
            // after a theme's tooltip: a plain one like Qt's (Qt doesn't give the original back intact)
            var plain = plainTipComponent.createObject(null)
            plain.text = Qt.binding(function () { return win.sharedTip ? win.sharedTip.text : "" })
            setTip(plain)
            return
        }
        if (comp.status !== Component.Ready) { console.warn("tooltip:", comp.errorString()); return }
        var tip = comp.createObject(null)
        if (url !== "" && win.sandboxedParts) tip.partUrl = url
        tip.text = Qt.binding(function () { return win.sharedTip ? win.sharedTip.text : "" })
        setTip(tip)
    }
    // the drawn tooltip is the background; an empty content item gives the tooltip its size
    function setTip(tip) {
        var holder = tipHolderComponent.createObject(null)
        holder.implicitWidth = Qt.binding(function () { return tip.implicitWidth })
        holder.implicitHeight = Qt.binding(function () { return tip.implicitHeight })
        sharedTip.padding = 0
        sharedTip.background = tip
        sharedTip.contentItem = holder
        tipReplaced = true
    }
    Component {
        id: plainTipComponent
        Rectangle {
            property string text: ""
            implicitWidth: plainLabel.implicitWidth + 12
            implicitHeight: plainLabel.implicitHeight + 8
            color: palette.toolTipBase
            border.color: palette.mid
            Text { id: plainLabel; anchors.centerIn: parent; text: parent.text; color: palette.toolTipText }
        }
    }
    // a color from the theme's <colors>, or the fallback
    // (a theme can write "system" for any color: the system's accent color)
    function themeColor(key, fallback) { return themed && theme.colors[key] ? (theme.colors[key] === "system" ? systemAccent : theme.colors[key]) : fallback }
    // controls grow under the mouse and sink when pressed (<controls hoverScale pressScale>)
    // The theme's factor is for a small control; a wide one (a long drop-down) grows by about as many
    // pixels as a small one would, not by the same percentage, so it never visibly lurches sideways.
    function controlScale(hovered, pressed, width) {
        if (!themed) return 1
        var f = pressed ? theme.controls.pressScale : hovered ? theme.controls.hoverScale : 1
        var damp = width > 0 ? Math.min(1, 140 / width) : 1
        return 1 + (f - 1) * damp
    }
    // text fields grow under the mouse by the same percentage as small controls; wide ones by about as many pixels
    function fieldScale(hovered, width) {
        if (!themed || !hovered) return 1
        return 1 + (theme.controls.hoverScale - 1) * Math.min(1, 260 / Math.max(width, 1))
    }
    readonly property bool menuAnimation: themed && theme.controls.menuAnimation
    // surfaces with a sheen get their edge from its rim: no extra flat border on top (one edge, not two)
    function edge(w) { return themed && (theme.depth.sheen > 0 || theme.controls.borders === false) ? 0 : w }
    // the width of a focus / selected / open border (<controls borders="false">: none)
    function focusEdge(w) { return themed && theme.controls.borders === false ? 0 : w }
    // Sound editor / App routing width (<layout pageWidth pageAlign>): usually at most 920 px from the left
    function pageWidth(avail) {
        var pw = themed ? theme.layout.pageWidth : ""
        if (pw === "full") return avail
        var n = parseInt(pw)
        return Math.min(avail, n > 0 ? n : 920)
    }
    function pageOffset(avail, w) { return themed && theme.layout.pageAlign === "center" ? Math.floor((avail - w) / 2) : 0 }
    // a soft shadow picture (Shadow.qml) and the theme's control corner radius (<controls radius>)
    readonly property string shadowUrl: backend.shadowUrl()
    function controlRadius(h, fallback) { return themed ? (theme.controls.radius >= 0 ? Math.min(theme.controls.radius, h / 2) : fallback) : fallback }
    // a theme's replacement for one of EasyBoard's parts (<replace part="..." file="..."/>), or ""
    function part(name) { return themed && theme.parts[name] ? theme.parts[name] : "" }
    // The new default design. A theme keeps the 0.3 behavior of each of these unless it asks for the new
    // one (<tiles pictureStyle="cover" addStyle="dashed">, <layout boardButtonStyle="glyph">,
    // <controls hiddenColors="border">, <font titleWeight>).
    readonly property bool coverPictures: !themed || theme.tiles.pictureStyle === "cover"
    readonly property bool glyphBoardButtons: !themed || theme.layout.boardButtonStyle === "glyph"
    readonly property bool borderHiddenColors: !themed || theme.controls.hiddenColors === "border"
    readonly property bool dashedAdd: !themed || theme.tiles.addStyle === "dashed"
    // Page titles: Nunito in the default look, the theme's font otherwise
    readonly property string titleFamily: themed ? (theme.font.titleFamily !== "" ? theme.font.titleFamily : font.family) : "Nunito"
    readonly property int titleWeight: themed ? (theme.font.titleWeight > 0 ? theme.font.titleWeight : Font.Light) : Font.Bold
    // Loop / Stop sit on the right in the new design, on the left in a theme
    readonly property var boardButtonOrder: !newLayout ? ["loop", "stop", "hear", "|"] : ["|", "hear", "loop", "stop"]
    // false for elements the theme hides with <hide element="..."/>
    function shown(name) { return !themed || theme.hide.indexOf(name) < 0 }
    // theme animation speed (1 = normal, 0 = no animations); durations are divided by it
    readonly property real animSpeed: themed ? theme.animSpeed : 1
    function dur(ms) { return animSpeed <= 0 ? 0 : ms / animSpeed }
    // theme elements only run while the window can be seen (not in the tray or minimized)
    // the language in use ("en_US", "pt_BR", ...): themes can read it to show their own texts in it
    property string language: backend ? backend.language() : "en"
    readonly property bool animate: visible && visibility !== Window.Minimized
    // a theme from outside runs its code in the sandbox (see ThemeSlot.qml and SandboxPart)
    readonly property bool sandboxedParts: themed && theme.sandboxed === true
    // what sandboxed code may know (the small parts on tiles read it from here; see cpp/sandbox.h)
    SandboxHost {
        themeDir: win.themed ? win.theme.dir : ""
        host: ({
            animSpeed: win.animSpeed, isDark: win.isDark, systemAccent: win.systemAccent, page: win.page,
            soundPlaying: win.soundPlaying, soundLevel: win.soundLevel, playing: win.playing, language: win.language
        })
    }
    // QML files a theme adds to one of the slots (background, overlay, sidebarTop, sidebarBottom, boardBackground)
    function themeElements(slot) {
        if (!themed) return []
        return theme.elements.filter(function (e) { return e.slot === slot }).map(function (e) { return e.url })
    }
    FontLoader { id: themeFont; source: win.themed && win.theme.font.url !== "" ? win.theme.font.url : "" }
    // the sidebar / dock page names (<sidebar font fontFile fontSize fontWeight>)
    FontLoader { id: sideFont; source: win.themed && win.theme.sidebar.fontFile !== "" ? win.theme.sidebar.fontFile : "" }
    readonly property font sidebarFont: {
        var f = { family: win.font.family, pixelSize: 15 }
        if (themed) {
            if (theme.sidebar.fontFile !== "" && sideFont.status === FontLoader.Ready) f.family = sideFont.name
            else if (theme.sidebar.font !== "") f.family = theme.sidebar.font
            if (theme.sidebar.fontSize > 0) f.pixelSize = theme.sidebar.fontSize
            if (theme.sidebar.fontWeight > 0) f.weight = theme.sidebar.fontWeight
        }
        return Qt.font(f)
    }
    // the names under the dock's icons: small, medium weight (like iOS's tab bar)
    readonly property font dockFont: {
        var f = { family: sidebarFont.family, pixelSize: themed && theme.sidebar.fontSize > 0 ? theme.sidebar.fontSize : 13, weight: themed && theme.sidebar.fontWeight > 0 ? theme.sidebar.fontWeight : Font.DemiBold }
        return Qt.font(f)
    }
    // without a theme (or a theme without <font>) the system font stays exactly as it is
    font: {
        if (!themed) return Qt.application.font
        var f = { family: Qt.application.font.family, pointSize: Qt.application.font.pointSize }
        if (theme.font.url !== "" && themeFont.status === FontLoader.Ready) f.family = themeFont.name
        else if (theme.font.family === "system") {
            // the platform's normal text font, as EasyBoard 0.3 used it (family|point size|pixel size)
            var s = backend.systemFont().split("|")
            if (s[0] !== "") f.family = s[0]
            if (parseFloat(s[1]) > 0) f.pointSize = parseFloat(s[1])
            else if (parseInt(s[2]) > 0) { delete f.pointSize; f.pixelSize = parseInt(s[2]) }
        }
        else if (theme.font.family !== "") f.family = theme.font.family
        if (theme.font.size > 0) { delete f.pointSize; f.pixelSize = theme.font.size }
        return Qt.font(f)
    }

    // EasyBoard's own look exactly as it will be when "Default" is picked (its card on the Themes page):
    // your settings (system / dark / light, accent tint) and the system accent, never the active theme's
    property string systemAccent: "#3daee9"
    readonly property bool plainDark: themeFollow ? (themed ? sysDark : sys.window.hslLightness < 0.5) : themeDark
    readonly property var defaultLook: {
        var a = Qt.color(systemAccent)
        var v = a.hslSaturation < 0.05 ? a : Qt.hsla(a.hslHue, Math.min(1, a.hslSaturation * 1.25 + 0.2), 0.5, 1)
        var w = Qt.color(plainDark ? "#1c1c1c" : "#f3f3f3")
        return { window: String(tintSetting ? Qt.tint(w, Qt.rgba(v.r, v.g, v.b, 0.16)) : w),
                 text: plainDark ? "#ffffff" : "#1b1b1b", accent: systemAccent }
    }
    readonly property bool isDark: themed ? theme.dark : (themeFollow ? sys.window.hslLightness < 0.5 : themeDark)
    readonly property color accent: themeColor("accent", sys.highlight)
    // tray icon: follows the system (taskbar) theme, or its own light/dark choice
    readonly property bool trayDark: trayFollow ? sysDark : trayThemeDark
    // a more saturated version of the accent, used for all tints
    readonly property color vivid: accent.hslSaturation < 0.05 ? accent
        : Qt.hsla(accent.hslHue, Math.min(1, accent.hslSaturation * 1.25 + 0.2), 0.5, 1)
    function tinted(c, a) { return Qt.tint(c, Qt.rgba(vivid.r, vivid.g, vivid.b, a)) }
    // fill for neutral buttons / boxes while tinting is on: level 0 normal, 1 hover, 2 pressed
    function tintFill(level) { return Qt.rgba(vivid.r, vivid.g, vivid.b, [0.18, 0.28, 0.36][level]) }
    // surface color helper used by the pages: base color plus (when enabled) a clear accent tint
    function surface(c, a) { return tintOn ? tinted(c, a) : c }

    palette.window: themeColor("window", surface(isDark ? "#1c1c1c" : "#f3f3f3", 0.16))
    palette.windowText: themeColor("text", isDark ? "#ffffff" : "#1b1b1b")
    palette.base: themeColor("base", surface(isDark ? "#242424" : "#ffffff", 0.12))
    palette.alternateBase: isDark ? "#2a2a2a" : "#f7f7f7"
    palette.text: themeColor("text", isDark ? "#ffffff" : "#1b1b1b")
    palette.button: themeColor("button", surface(isDark ? "#272727" : "#fbfbfb", 0.12))
    palette.buttonText: themeColor("text", isDark ? "#ffffff" : "#1b1b1b")
    palette.brightText: "#ffffff"
    palette.light: isDark ? "#404040" : "#ffffff"
    palette.midlight: isDark ? "#353535" : "#ececec"
    palette.mid: isDark ? "#4a4a4a" : "#c9c9c9"
    palette.dark: isDark ? "#0f0f0f" : "#a0a0a0"
    palette.shadow: isDark ? "#000000" : "#707070"
    palette.highlight: accent
    palette.highlightedText: themeColor("highlightedText", accent.hslLightness > 0.7 ? "#000000" : "#ffffff")
    palette.link: accent
    palette.toolTipBase: themeColor("tooltip", isDark ? "#242424" : "#ffffff")
    palette.toolTipText: themeColor("text", isDark ? "#ffffff" : "#1b1b1b")
    palette.placeholderText: isDark ? Qt.rgba(1, 1, 1, 0.43) : Qt.rgba(0, 0, 0, 0.47)
    // Rounded window corners (a theme can change them: <layout windowRadius="0"/>), none while maximized. The window
    // is always see-through, since that can't change after creation; the background below paints the whole window.
    readonly property real windowRadius: visibility === Window.Maximized || visibility === Window.FullScreen ? 0
                                         : themed && theme.layout.windowRadius >= 0 ? theme.layout.windowRadius : (platformRadius > 0 ? platformRadius : 12)
    // where the system rounds windows itself (Windows 11), EasyBoard's corners match
    readonly property int platformRadius: backend.platformWindowRadius()
    color: "transparent"

    // <window blur="true"> in theme.xml: the system blurs what is behind the window (where it can), and the
    // window's own background turns see-through (theme.window.opacity). `windowBlurActive` says whether the
    // system does it; where it can't, or the theme doesn't ask, the window stays solid. Themes can read it.
    readonly property bool wantsBlur: themed && theme.window.blur === true
    property bool windowBlurActive: false
    readonly property color windowFill: windowBlurActive ? Qt.alpha(themeColor("background", palette.window), theme.window.opacity)
                                                          : themeColor("background", palette.window)
    function applyBlur() {
        if (!visible || (!wantsBlur && !windowBlurActive)) return
        var active = backend.windowBlur(wantsBlur, Math.round(windowRadius)) && wantsBlur
        if (windowBlurActive !== active) windowBlurActive = active
    }
    // no system title bar means no system shadow: ask for one (not when maximized)
    function applyShadow() {
        if (!visible || stateWait) return
        backend.windowShadow(windowRadius > 0 || visibility !== Window.Maximized && visibility !== Window.FullScreen ? Math.round(windowRadius) : -1)
    }
    onWantsBlurChanged: Qt.callLater(applyBlur)
    onWindowRadiusChanged: { if (windowBlurActive) Qt.callLater(applyBlur); Qt.callLater(applyShadow) }
    // the window may not have its system surface yet at the first try
    Timer { interval: 400; running: win.wantsBlur && !win.windowBlurActive && win.visible; onTriggered: win.applyBlur() }

    Backend { id: backend }

    // Clicking on empty window space ends text editing in any field.
    TapHandler {
        gesturePolicy: TapHandler.ReleaseWithinBounds
        onTapped: win.contentItem.forceActiveFocus()
    }

    // Startup update check (can be switched off in Settings > Updates).
    property int updateTries: 0
    Timer {
        interval: 500; running: true
        onTriggered: {
            if (JSON.parse(backend.settings()).checkUpdates) { backend.startUpdateCheck(); updatePoll.start() }
        }
    }
    Timer {
        id: updatePoll
        interval: 250; repeat: true
        onTriggered: {
            var raw = backend.updateResult()
            if (raw === "" && ++win.updateTries < 80) return
            updatePoll.stop()
            if (raw === "") return
            var r = JSON.parse(raw)
            if (r.state === "available" && r.latest !== JSON.parse(backend.settings()).skippedUpdate)
                win.showUpdateDialog(r)
        }
    }
    // The update window is its own window (no parent), so it also shows while EasyBoard only sits in the tray.
    // Settings > Updates opens the same one (also for a version that was skipped).
    // the last run crashed or froze: its report (src/crash.rs)
    Component { id: crashWindow; CrashReport {} }
    property var crashWin: null
    Timer {
        interval: 700
        running: true
        onTriggered: {
            if (backend.configWasUnreadable()) configDialog.open()
            var kind = backend.crashKind()
            if (kind === "") return
            crashWin = crashWindow.createObject(null)
            crashWin.open(kind, backend.crashReport(), win.visible && win.visibility !== Window.Minimized ? win : null)
        }
    }
    Component { id: updateWindow; UpdateDialog {} }
    property var updateWin: null
    function showUpdateDialog(r) {
        if (!updateWin) updateWin = updateWindow.createObject(null, { backend: win.backendRef })
        updateWin.open(r, win.visible && win.visibility !== Window.Minimized ? win : null)
    }

    // Pages get the backend through this property. Writing "backend: backend" inside a
    // page would bind the page's own (empty) property to itself.
    property var backendRef: backend

    // The title bar counts towards the 810: the window manager's frame (known after the window is
    // shown). On Wayland the compositor draws it and doesn't tell apps, so KDE's Breeze height is assumed.
    property int frameH: 0
    function measureFrame() { frameH = 0 }   // no system title bar any more
    readonly property real barH: 40           // our own title bar
    // macOS: clicking the Dock icon while the window is hidden (closed to the menu bar) opens it again.
    // Qt passes the Dock's "reopen" on as the app becoming active. Not in the first seconds: a start at
    // login with "Start minimized on startup" makes the app active too.
    property bool reopenReady: false
    Timer { interval: 3000; running: true; onTriggered: win.reopenReady = true }
    Connections {
        target: Qt.application
        enabled: Qt.platform.os === "osx"
        function onStateChanged() {
            if (Qt.application.state === Qt.ApplicationActive && !win.visible && win.reopenReady && win.setupDone) {
                win.show(); win.raise(); win.requestActivate()
            }
        }
    }
    // Closed to the tray: after a few seconds the pages are taken down (only the sound editor stays, it may
    // hold unsaved work) and the window gives its graphics memory back; opening it builds them again.
    Timer {
        id: freeTimer
        interval: 4000
        running: !win.visible && win.setupDone
        onTriggered: {
            var v = {}
            if (win.visited.studio === true) v.studio = true
            win.visited = v
            board.suspended = true
            gcTimer.start()
        }
    }
    // (a moment later, when the pages are really gone)
    Timer {
        id: gcTimer
        interval: 800
        onTriggered: backend.releaseMemory()

    }
    onVisibleChanged: {
        if (visible && geometryReady) opened()
        Qt.callLater(applyBlur)
        Qt.callLater(applyShadow)
        if (visible) {
            board.suspended = false
            if (!visited[page]) { var vv = Object.assign({}, visited); vv[page] = true; visited = vv }
        }
        if (visible) { frameTimer.restart(); Qt.callLater(maybeShowNotes) }
        // macOS: a Dock icon only while the window is open (in the menu bar only, like other menu bar apps)
        if (Qt.platform.os === "osx") backend.setDockIcon(visible)
    }
    // After an update the release notes pop up once, the first time the window is shown
    property bool notesChecked: false
    function maybeShowNotes() {
        if (notesChecked || !visible) return
        notesChecked = true
        if (backend.notesDue()) { updateNotes.show(backend.releaseNotes()); backend.notesShown() }
    }
    ReleaseNotesPopup { id: updateNotes }
    Timer { id: frameTimer; interval: 300; running: win.visible; onTriggered: win.measureFrame() }
    Component.onCompleted: {
        if (Qt.platform.os === "osx" && !visible) backend.setDockIcon(false)   // started in the menu bar
        sidebarExpanded = JSON.parse(backend.settings()).sidebarExpanded === true
        loadTheme()
        restoreGeometry()
        backend.windowReady()
        Qt.callLater(maybeShowNotes)
    }

    // ---- the window's place, size and state are remembered between runs (the normal, not maximized, ones are what is
    // kept, so un-maximizing goes back to them). The very first run has no memory: the window then opens with room
    // for 5 columns of tiles.
    property bool geometryReady: false
    property bool autoSize: false
    property int normalX: 0
    property int normalY: 0
    property int normalW: 0
    property int normalH: 0
    function onSomeScreen(px, py) {
        var list = Qt.application.screens
        for (var i = 0; i < list.length; ++i) {
            var sc = list[i]
            if (px >= sc.virtualX && px < sc.virtualX + sc.width && py >= sc.virtualY && py < sc.virtualY + sc.height) return true
        }
        return false
    }
    function restoreGeometry() {
        var g = savedGeometry
        if (!g) {
            autoSize = true
            autoSizeTimer.start()
        } else {
            // (never bigger than the screen; where the system lets an app place its window, and only if its title bar
            // would still be on a screen)
            var availW = Screen.desktopAvailableWidth > 0 ? Screen.desktopAvailableWidth : 100000
            var availH = Screen.desktopAvailableHeight > 0 ? Screen.desktopAvailableHeight : 100000
            if (width > availW) width = availW
            if (height > availH) height = availH
            if (onSomeScreen(g.x + 80, g.y + 20)) { x = g.x; y = g.y }
        }
        normalX = x; normalY = y; normalW = width; normalH = height
        geometryReady = true
        if (visible) opened()
    }
    // Each time the window appears (at the start, and again every time it comes back from the tray) the window system may
    // pick a size of its own (Wayland compositors do, and so does a window rule such as KWin's "apply initially"). So for
    // a moment after it appears the remembered size and state are put back, and what the window system picked is never
    // taken for what the user chose.
    property bool settling: false
    // "", "maximized" or "fullscreen": the state to come back in. Applied after the window has appeared, since a window
    // mapped already maximized or full screen gets no proper position from the window system.
    property string wantState: savedGeometry && savedGeometry.state ? savedGeometry.state : ""
    property int prevVisibility: Window.Hidden
    function stateName(v) { return v === Window.FullScreen ? "fullscreen" : v === Window.Maximized ? "maximized" : "" }
    // Until then the content is hidden (`stateWait`), so no one sees a normal window first.
    property bool stateWait: false
    function opened() {
        settling = true
        settleTimer.restart()
        if (wantState !== "" && visibility !== Window.Maximized && visibility !== Window.FullScreen) {
            stateWait = true
            stateTimer.restart()
        }
    }
    function applyWantedState() {
        stateTimer.stop()
        stateKick.stop()
        if (visible && visibility === Window.Windowed) {
            if (wantState === "fullscreen") visibility = Window.FullScreen
            else if (wantState === "maximized") visibility = Window.Maximized
        }
        if (visibility === Window.Windowed) stateWait = false
    }
    Timer { id: stateTimer; interval: 700; onTriggered: win.applyWantedState() }
    Timer { id: stateKick; interval: 40; onTriggered: win.applyWantedState() }
    Connections {
        target: win
        enabled: win.stateWait
        function onFrameSwapped() { if (!stateKick.running) stateKick.start() }
    }
    Binding { target: win.contentItem; property: "opacity"; value: win.stateWait ? 0 : 1 }
    onStateWaitChanged: if (!stateWait) Qt.callLater(applyShadow)
    Timer { id: settleTimer; interval: 1500; onTriggered: win.settling = false }
    Timer {
        interval: 25
        repeat: true
        running: win.settling && win.geometryReady && !win.autoSize
        onTriggered: {
            if (win.visibility !== Window.Windowed) return
            if (win.normalW > 0 && win.width !== win.normalW) win.width = win.normalW
            if (win.normalH > 0 && win.height !== win.normalH) win.height = win.normalH
        }
    }
    function geometryChanged() { if (geometryReady) geoSave.restart() }
    onXChanged: geometryChanged()
    onYChanged: geometryChanged()
    onWidthChanged: geometryChanged()
    onHeightChanged: geometryChanged()
    onVisibilityChanged: function () {
        geometryChanged()
        Qt.callLater(applyShadow)
        var v = visibility
        if (v !== Window.Windowed && stateWait) stateWait = false
        if (v === Window.Hidden) {
            if (prevVisibility === Window.Windowed || prevVisibility === Window.Maximized || prevVisibility === Window.FullScreen)
                wantState = stateName(prevVisibility)
        } else if (prevVisibility !== Window.Hidden && (v === Window.Windowed || v === Window.Maximized || v === Window.FullScreen)) {
            wantState = stateName(v)
        }
        prevVisibility = v
    }
    Timer {
        id: geoSave
        interval: 600
        onTriggered: {
            if (win.settling) { geoSave.restart(); return }        // (not what the window system picked a moment ago)
            var v = win.visibility
            if (v !== Window.Windowed && v !== Window.Maximized && v !== Window.FullScreen) return   // (minimized, hidden)
            if (v === Window.Windowed) { win.normalX = win.x; win.normalY = win.y; win.normalW = win.width; win.normalH = win.height }
            backend.setWindowGeometry(win.normalX, win.normalY, win.normalW, win.normalH,
                                      v === Window.FullScreen ? "fullscreen" : v === Window.Maximized ? "maximized" : "")
        }
    }
    // first run: widen or narrow the window until 5 columns of tiles fit (waits for the board to be laid out)
    Timer {
        id: autoSizeTimer
        interval: 40
        repeat: true
        property int tries: 0
        onTriggered: {
            tries++
            if (win.visibility !== Window.Windowed || !board.visible || board.gridWidth < 100) {
                if (tries > 300) stop()
                return
            }
            stop()
            var availW = Screen.desktopAvailableWidth > 0 ? Screen.desktopAvailableWidth : 100000
            win.width = Math.max(win.minimumWidth, Math.min(availW, Math.round(win.width + board.widthNeeded(5))))
            win.normalW = win.width
            win.normalH = win.height
            win.autoSize = false
        }
    }
    // background picture (Settings > Appearance). mode: "board" = only in the Soundboard's box,
    // "behind" = behind the UI elements, "all" = also behind buttons, the sidebar and the side panel
    property var userWallpaper: ({ url: "", mode: "board", blur: 0, opacity: 1, brightness: 1 })
    property string lastWallpaper: ""
    readonly property var wallpaper: themed ? theme.background : userWallpaper
    readonly property bool wallpaperBoard: wallpaper.url !== "" && wallpaper.mode === "board"
    readonly property bool wallpaperBehind: (wallpaper.url !== "" || themeElements("background").length > 0) && wallpaper.mode !== "board"
    readonly property bool wallpaperAll: (wallpaper.url !== "" || themeElements("background").length > 0) && wallpaper.mode === "all"
    // "In the background": controls (buttons, fields, switches, sliders, file boxes, the waveform) stay
    // solid; only "Behind UI elements" lets the picture show through them, and through menus and pop-ups
    // (also with the picture only in the Soundboard: switching between those two modes changes nothing else)
    readonly property bool wallpaperOn: wallpaper.url !== "" || themeElements("background").length > 0
    readonly property bool solidControls: wallpaperOn && wallpaper.mode !== "all"
    // "Add shadows to text": a dark edge and a soft shadow around all text (light ones around dark text), for reading on a picture
    readonly property bool textShadow: themed ? theme.background.textShadow === true : (wallpaperOn && userWallpaper.textShadow === true)
    readonly property color textShadowColor: palette.windowText.hslLightness > 0.5 ? Qt.rgba(0, 0, 0, 0.8) : Qt.rgba(1, 1, 1, 0.8)
    readonly property color opaqueWindow: Qt.rgba(palette.window.r, palette.window.g, palette.window.b, 1)
    // a surface color that lets the picture show through ("all" only)
    function seeThrough(c, a) { return wallpaperAll ? Qt.rgba(c.r, c.g, c.b, a) : c }
    // a see-through control color, made solid while controls must not show the picture
    function solid(c) { return solidControls ? Qt.tint(opaqueWindow, c) : c }
    // The one fill for every button-like control (buttons, drop-downs, the Colors button, small square
    // buttons), so they all match. state: 0 normal, 1 hovered, 2 pressed. translucent = never made solid.
    function controlFill(state, translucent) {
        var tc = themed ? theme.colors.control : undefined
        var c = tc ? (state === 2 ? Qt.darker(tc, 1.15) : state === 1 ? Qt.lighter(tc, 1.08) : tc)
              : tintOn ? tintFill(state)
              : ink([0.08, 0.13, 0.20][state])
        return translucent ? c : solid(c)
    }
    // menus and pop-ups: see-through in "Behind UI elements" mode
    function popupFill(c) { return wallpaperAll ? Qt.rgba(c.r, c.g, c.b, 0.8) : c }
    // ---- a theme's surfaces (<replace part="surface">): drawn under every big surface by ThemeSurface. When a
    // theme has one, the window's background is drawn into one texture per frame, slightly larger than the
    // window (`backdrop`, with `backdropMargin` extra on every side), for the theme's part to cut its piece out
    // of. Not for sandboxed themes: they can't see the backdrop.
    readonly property bool surfaceOn: themed && !sandboxedParts && part("surface") !== ""
    // <frost>: EasyBoard's own frosted surface (blurred background, tinted) instead of a part: needs no code, so it works
    // in the sandbox too. (Not with a `surface` part of its own, and the dock's moving lens needs a part.)
    readonly property bool frostOn: themed && theme.frost.on === true && part("surface") === ""
    // the background is kept as a picture while either one wants it
    readonly property bool backdropOn: surfaceOn || frostOn
    // <controls surface="true"> / <tiles surface="true">: buttons, drop-downs and fields / tiles get it too
    readonly property bool surfaceControls: backdropOn && theme.controls.surface === true
    readonly property bool surfaceTiles: backdropOn && theme.tiles.surface === true
    readonly property real backdropMargin: 48
    property Item backdrop: null
    background: Rectangle {
        color: win.windowBlurActive ? "transparent" : win.themeColor("background", palette.window)
        radius: win.windowRadius
        clip: true
        // what a theme or a picture draws behind the app is cut to the rounded corners
        layer.enabled: win.windowRadius > 0 && (win.themed || (win.wallpaperBehind && win.wallpaper.url !== ""))
        layer.smooth: true
        layer.effect: MultiEffect { maskEnabled: true; maskSource: cornerMask }
        Item {
            id: cornerMask
            visible: false
            width: parent.width
            height: parent.height
            layer.enabled: true
            Rectangle { anchors.fill: parent; radius: win.windowRadius }
        }
        ShaderEffectSource {
            id: backdropTex
            x: -win.backdropMargin
            y: -win.backdropMargin
            width: parent.width + 2 * win.backdropMargin
            height: parent.height + 2 * win.backdropMargin
            visible: false
            // Not redrawn on every frame (180 times a second on a fast screen): a background moves slowly, so 30
            // updates a second look the same and cost far less.
            live: false
            sourceItem: win.backdropOn ? bgContent : null
            Timer {
                interval: 33
                repeat: true
                running: win.backdropOn && win.animate
                onTriggered: backdropTex.scheduleUpdate()
            }
            onSourceItemChanged: scheduleUpdate()
            textureSize: Qt.size(Math.max(1, Math.round(width / 2)), Math.max(1, Math.round(height / 2)))
            Component.onCompleted: win.backdrop = backdropTex
        }
        Item {
            id: bgContent
            // larger than the window with a surface part, so surfaces near the edges still have background behind them
            x: win.backdropOn ? -win.backdropMargin : 0
            y: win.backdropOn ? -win.backdropMargin : 0
            width: parent.width - 2 * x
            height: parent.height - 2 * y
            Rectangle { anchors.fill: parent; radius: win.windowRadius; color: win.windowFill }
            Wallpaper { anchors.fill: parent; visible: win.wallpaperBehind && win.wallpaper.url !== ""; settings: win.wallpaper }
            // theme elements behind everything (animated skies, patterns, ...)
            Repeater {
                model: win.themeElements("background")
                ThemeSlot { required property string modelData; anchors.fill: parent; active: win.animate; source: modelData }
            }
        }
    }

    // the picture itself: the background, with the page (everything below the title bar) over it
    Item {
        id: sceneComp
        parent: Overlay.overlay
        width: win.contentItem.width
        height: win.contentItem.height
        visible: false
        ShaderEffectSource {
            x: 0
            y: -win.sceneTop
            width: win.width
            height: win.height
            live: true
            sourceItem: win.sceneOn && win.backdropOn ? bgContent : null
            sourceRect: Qt.rect(win.backdropMargin, win.backdropMargin, win.width, win.height)
        }
        ShaderEffectSource {
            anchors.fill: parent
            live: true
            sourceItem: win.sceneOn && win.backdropOn ? win.contentItem : null
        }
    }
    ShaderEffectSource {
        id: sceneTex
        parent: Overlay.overlay
        width: sceneComp.width
        height: sceneComp.height
        visible: false
        live: false
        sourceItem: win.sceneOn && win.backdropOn ? sceneComp : null
        // (full size: a flyout shows the page sharp along its edge)
        onSourceItemChanged: scheduleUpdate()
        Timer { interval: 33; repeat: true; running: win.sceneOn && win.backdropOn; onTriggered: sceneTex.scheduleUpdate() }
        Component.onCompleted: win.scene = sceneTex
    }

    // left sidebar: icons only, or icons with the page names (the arrow at the top switches)
    property bool sidebarExpanded: false        // the saved setting (kept for themes that allow it)
    // What is actually shown: page names only when the theme allows them (<sidebar labels>) and shows
    // the expand button. A theme without that button is always collapsed, whatever was saved before.
    readonly property bool canExpand: shown("sidebar.toggle") && (!themed || (theme.sidebar.labels && !theme.sidebar.labelsBelow))
    readonly property bool sidebarOpen: sidebarExpanded && canExpand
    function toggleSidebar() { sidebarExpanded = !sidebarExpanded; backend.setSidebarExpanded(sidebarExpanded) }

    property bool setupDone: backend.setupDone()
    property var sounds: []
    property var playing: []
    property bool loopAll: false
    property bool hearSelf: false
    property bool canHearSelf: false
    property string sortMode: "manual"
    property var progress: ({})
    property var levels: ({})           // sound id -> how loud it plays right now (0..1)
    property string lastLevels: ""
    property string lastMuted: ""
    // for theme QML (THEMES.md): is any sound playing, and how loud is the loudest one
    readonly property bool soundPlaying: playing.length > 0
    readonly property real soundLevel: {
        if (accurateLevels) return fastLevel
        var m = 0
        for (var k in levels) m = Math.max(m, levels[k])
        return m
    }
    // <audio levels="accurate">: the level is read every ~16 ms instead of with the 10 a second poll (only while the
    // window shows, and only a theme that asks makes it do this)
    readonly property bool accurateLevels: themed && theme.audio.levels === "accurate"
    property real fastLevel: 0
    Timer {
        interval: 16
        repeat: true
        running: win.accurateLevels && win.animate
        onTriggered: {
            var l = Math.round(backend.soundLevel() * 200) / 200
            if (l !== win.fastLevel) win.fastLevel = l
        }
    }
    property bool closeToTray: true
    property string lastPlaying: ""
    property string lastProgress: ""
    property int lastRev: -1
    property int lastShow: 0
    // A theme file opened with EasyBoard (double click in the file manager, or `easyboard file.ebtheme`): the Themes page
    // offers to install it. Held until the first-run setup is done and the page is there.
    property string pendingThemeFile: ""
    function openThemeFile(path) {
        pendingThemeFile = path
        if (!setupDone) return
        page = "themes"
        if (pendingThemeFile === "") return     // the page was made just now and took it (onLoaded came back here)
        if (!themesLoader.item) return
        pendingThemeFile = ""
        themesLoader.item.installZip(path)
    }
    onSetupDoneChanged: if (setupDone && pendingThemeFile !== "") openThemeFile(pendingThemeFile)
    property string previousPage: ""
    property string page: "board"   // "board" | "studio" | "library" | "routing" | "themes" | "settings"
    onPageChanged: {
        if (page !== "board" && editor.open) editor.closeNow()
        if (previousPage !== "") { var l = Object.assign({}, leftAt); l[previousPage] = Date.now(); leftAt = l }
        previousPage = page
        if (!visited[page]) { var v = Object.assign({}, visited); v[page] = true; visited = v }
    }
    // Pages are built one at a time in the background shortly after the app has started, and then kept, so
    // switching is instant.
    // Pages are built the first time they are opened. To keep the memory low, the ones that hold nothing you
    // would miss (everything but the sound editor, which may hold unsaved work) are thrown away again a minute
    // after you leave them.
    property var visited: ({ board: true })
    readonly property var pageNames: ["board", "studio", "library", "routing", "themes", "settings"]
    property var leftAt: ({})
    readonly property var disposable: ["library", "routing", "themes", "settings"]
    Timer {
        interval: 20000
        repeat: true
        running: win.setupDone
        onTriggered: {
            var now = Date.now(), v = null
            for (var i = 0; i < win.disposable.length; i++) {
                var n = win.disposable[i]
                if (win.visited[n] === true && n !== win.page && win.leftAt[n] && now - win.leftAt[n] > 60000) {
                    if (v === null) v = Object.assign({}, win.visited)
                    v[n] = false
                }
            }
            if (v !== null) win.visited = v
        }
    }

    // Theme names of the tile colors, in the same order as tileColors (see THEMES.md, <tilecolor>)
    readonly property var tileColorNames: ["default", "red", "orange", "yellow", "green", "teal", "blue",
                                           "purple", "magenta", "pink", "lightgreen", "lightblue"]
    // How a sound tile with color `hex` ("" = default) looks: {primary, secondary, text, progress}.
    // A theme can replace any of these per color; the sound itself keeps its color.
    function tileStyle(hex) {
        // <tiles uniform="true">: every tile looks like a tile without a color
        var h = themed && theme.tiles.uniform ? "" : (hex || "").toLowerCase()
        var plain = h === ""
        var name = tileColorNames[tileColors.indexOf(h)] || ""
        var t = themed && name !== "" ? theme.tiles.colors[name] : undefined
        var primary = t && t.primary ? t.primary : (plain ? ink(0.08) : h)
        // (label: the pill behind the name; chip: the small ID / loop / hotkey pills)
        var text = t && t.text ? t.text : (plain ? palette.windowText : "#ffffff")
        return {
            primary: primary,
            secondary: t && t.secondary ? t.secondary : (plain ? ink(0.07) : Qt.rgba(0, 0, 0, 0.16)),
            text: text,
            progress: t && t.progress ? t.progress : (plain ? palette.highlight : text),
            label: t && t.label ? t.label : Qt.rgba(0, 0, 0, 0.2),
            chip: t && t.chip ? t.chip : Qt.rgba(0, 0, 0, 0.6),
            border: themeColor("border", ink(0.14))
        }
    }
    // the swatch color shown for a tile color in menus (the editor, the Colors filter)
    function tileSwatch(hex) { return hex === "" && !(themed && theme.tiles.colors["default"]) ? "" : tileStyle(hex).primary }

    // ---- reorganizing (<order area="..." items="..."/>): position of `name` in `area`.
    // Names the theme leaves out keep their usual order after the ones it lists.
    function orderOf(area, defaults) {
        var list = themed && theme.order[area] ? theme.order[area].slice() : defaults.slice()
        for (var i = 0; i < defaults.length; i++) if (list.indexOf(defaults[i]) < 0) list.push(defaults[i])
        return list
    }
    function orderIndex(area, name, defaults) { return orderOf(area, defaults).indexOf(name) }

    // Tile colors offered in the editor ("" = default)
    readonly property var tileColors: ["", "#e5484d", "#f76b15", "#f5d90a", "#30a46c",
                                       "#12a594", "#0b74d1", "#8e4ec6", "#d63cc4", "#e93d82",
                                       "#5fd08a", "#4cb8ff"]

    // Hotkeys are stored as "Ctrl+Alt+Shift+Super+Key"; on macOS they are shown with the usual symbols.
    function prettyHotkey(v) {
        if (Qt.platform.os !== "osx" || !v) return v
        var sym = { Ctrl: "⌃", Alt: "⌥", Shift: "⇧", Super: "⌘" }
        var keys = { Backspace: "⌫", Delete: "⌦", Enter: "↩", Tab: "⇥", ArrowUp: "↑", ArrowDown: "↓", ArrowLeft: "←",
                     ArrowRight: "→", Minus: "-", Equal: "=", Comma: ",", Period: ".", Slash: "/", Semicolon: ";",
                     PageUp: "Page Up", PageDown: "Page Down" }
        var out = "", key = ""
        v.split("+").forEach(function (p) { if (sym[p]) out += sym[p]; else key = keys[p] || p })
        return out + key
    }
    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    // The picture in something dropped on EasyBoard: a picture file, a link to a picture, or the
    // <img> inside dragged web content (image search results like DuckDuckGo's drag a link to the
    // page the picture is from; the picture itself is only in the HTML). "" when there is none.
    function droppedPicture(drop) {
        var isWeb = function (u) { return /^https?:\/\//i.test(u) }
        var isPic = function (p) { return /\.(png|jpe?g|webp|avif|heic|heif|bmp|gif|svg)$/i.test(p) }
        var link = ""
        if (drop.hasUrls)
            for (var i = 0; i < drop.urls.length; i++) {
                var u = drop.urls[i].toString()
                if (isWeb(u)) { if (link === "") link = u; continue }
                var f = backend.urlToPath(u)
                if (isPic(f)) return f
            }
        if (link === "" && drop.hasText && isWeb(drop.text.trim())) link = drop.text.trim()
        // a link straight to a picture file is usually the full-size one
        if (link !== "" && isPic(link.replace(/[?#].*$/, ""))) return link
        if (drop.hasHtml) {
            var m = /<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["']/i.exec(drop.html)
            if (m) {
                var src = m[1].replace(/&amp;/g, "&")
                if (isWeb(src)) return src
            }
        }
        // macOS: no <img> to go by, so take the picture's own data from the drag, if it has any
        var dragged = backend.draggedPicture()
        if (dragged !== "") return dragged
        return link
    }

    // Recolored copy of an SVG from assets/icons (currentColor -> the given color)
    // (icons asked for in the text color use the theme's <colors glyph> instead, when it has one)
    function iconFor(name, c) {
        themeRev
        var col = themed && theme.colors.glyph && Qt.colorEqual(c, palette.windowText) ? theme.colors.glyph : String(c)
        return backend.iconUrl(name, col)
    }
    function glyphColor(fallback) { return themeColor("glyph", fallback) }

    // The sound list, only when it really changed: assigning it rebuilds every tile on the board, and
    // the revision also changes for things that aren't sounds (volumes, hotkeys, ...).
    property string lastSounds: ""
    function reload() {
        var raw = backend.sounds()
        if (raw === lastSounds) return
        lastSounds = raw
        sounds = JSON.parse(raw)
    }

    // (stays 3 seconds, or `ms` when given)
    function toast(text, ms) {
        toastLabel.text = text
        toastBox.opacity = 1
        toastTimer.interval = ms || 3000
        toastTimer.restart()
    }

    // Poll the Rust core: hotkeys, IPC "show", playing state, messages.
    Timer {
        interval: 100
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            var st = JSON.parse(backend.poll())
            if (st.quit) { backend.quit(); return }
            if (st.rev !== win.lastRev) { win.lastRev = st.rev; win.reload(); if (settingsLoader.item && settingsLoader.item.visible) settingsLoader.item.refreshVolumes() }
            if (st.show !== win.lastShow) {
                win.lastShow = st.show
                if (win.setupWin) { win.setupWin.raise(); win.setupWin.requestActivate() }
                else { win.show(); win.raise(); win.requestActivate() }
            }
            if (st.themeFile) win.openThemeFile(st.themeFile)
            var pl = JSON.stringify(st.playing)
            if (pl !== win.lastPlaying) { win.lastPlaying = pl; win.playing = st.playing }
            var pg = JSON.stringify(st.progress)
            if (pg !== win.lastProgress) { win.lastProgress = pg; win.progress = st.progress }
            var lv = JSON.stringify(st.levels)
            if (lv !== win.lastLevels) { win.lastLevels = lv; win.levels = st.levels || {} }
            win.loopAll = st.loopAll
            win.hearSelf = st.hearSelf
            win.canHearSelf = st.canHearSelf
            win.sortMode = st.sort
            win.closeToTray = st.closeToTray
            win.tintSetting = st.tint
            var sa = backend.systemAccent()
            if (sa !== "" && sa !== win.systemAccent) win.systemAccent = sa
            win.trayFollow = st.trayFollow
            // (a new array always counts as a change: only when it differs)
            var mu = JSON.stringify(st.muted)
            if (mu !== win.lastMuted) { win.lastMuted = mu; win.muted = st.muted }
            win.trayThemeDark = st.trayDark
            win.sysDark = st.sysDark
            win.themeFollow = st.themeFollow
            win.themeDark = st.themeDark
            win.showIds = st.showIds
            var wp = JSON.stringify(st.wallpaper)
            if (wp !== win.lastWallpaper) { win.lastWallpaper = wp; win.userWallpaper = st.wallpaper }
            if (st.msg !== "") win.toast(st.msg)
        }
    }

    onClosing: function (close) {
        if (geoSave.running) { geoSave.stop(); geoSave.triggered() }       // (what was just moved is kept)
        backend.libStopPreview()
        backend.editorStopPreview()
        if (trayIcon.available && setupDone && closeToTray) {
            close.accepted = false
            hide()
        } else {
            backend.quit()
        }
    }

    // ------------------------------------------------------------ tray -----
    // SVG tray icon (recolored for the theme); the PNGs are the fallback when Qt can't load SVGs.
    Image {
        id: trayProbe
        visible: false
        width: 64; height: 64
        sourceSize: Qt.size(64, 64)
        source: win.iconFor("tray", win.trayDark ? "#ededed" : "#222222")
    }
    Platform.SystemTrayIcon {
        id: trayIcon
        visible: win.setupDone   // (not while the setup window is open)
        icon.source: trayProbe.status === Image.Ready
                     ? trayProbe.source
                     : backend.trayIconUrl(!win.trayDark)
        tooltip: "EasyBoard"
        onActivated: function (reason) {
            if (reason === Platform.SystemTrayIcon.Context && Qt.platform.os === "windows") {
                trayMenu.mainVisible = win.visible
                trayMenu.loopAll = win.loopAll
                trayMenu.hearSelf = win.hearSelf
                trayMenu.canHearSelf = win.canHearSelf
                var cp = backend.cursorPos().split(",")
                trayMenu.openAt(parseInt(cp[0]), parseInt(cp[1]))
            } else if (reason === Platform.SystemTrayIcon.Context && Qt.platform.os === "osx") {
                nativeMenu.open()
            } else if (reason === Platform.SystemTrayIcon.Trigger) {
                if (win.visible) win.hide()
                else { win.show(); win.raise(); win.requestActivate() }
            }
        }
        // Linux: the desktop opens the menu on right-click itself. Windows and macOS get no menu here and
        // open it themselves on a right-click (macOS would open a menu handed to it on every click), so
        // a left click shows or hides the window everywhere.
        menu: Qt.platform.os === "linux" ? nativeMenu : null
    }
    TrayMenu { id: trayMenu; mainWin: win; backend: win.backendRef }
    Platform.Menu {
        id: nativeMenu
        Platform.MenuItem {
                text: win.visible ? qsTr("Hide EasyBoard") : qsTr("Show EasyBoard")
                onTriggered: {
                    if (win.visible) win.hide()
                    else { win.show(); win.raise(); win.requestActivate() }
                }
            }
            Platform.MenuItem { text: qsTr("Stop All Sounds"); onTriggered: backend.stopAll() }
            Platform.MenuItem {
                text: qsTr("Loop Sounds")
                checkable: true
                checked: win.loopAll
                onTriggered: backend.toggleLoopAll()
            }
            Platform.MenuItem {
                visible: win.canHearSelf
                text: qsTr("Hear Yourself")
                checkable: true
                checked: win.hearSelf
                onTriggered: backend.toggleHearSelf()
            }
            Platform.MenuSeparator {}
            Platform.MenuItem { text: qsTr("Quit"); onTriggered: backend.quit() }
    }

    // the sidebar's look comes partly from the theme (<sidebar .../>)
    readonly property bool sidebarRight: themed && theme.sidebar.position === "right"
    // "bottom": no sidebar; a floating dock of round buttons along the bottom instead
    readonly property bool sidebarDock: themed && theme.sidebar.position === "bottom"
    // <sidebar labels="below">: the dock's buttons have their page's name under the icon, so the dock is a bit taller
    readonly property bool dockLabels: sidebarDock && themed && theme.sidebar.labelsBelow
    readonly property real dockHeight: dockLabels ? 62 : 56
    // <layout boardButtons="dock">: Loop / Stop sit in the bottom-left corner, next to the dock
    // <layout editorButtons="dock">: the Sound editor's action buttons sit on both sides of the dock, not in the
    // scrolling page (StudioPage puts them into `dockLane`)
    readonly property bool editorButtonsInDock: sidebarDock && themed && theme.layout.editorButtons === "dock"
    // a picture of the whole window (page included), kept up to date while something above the page asks for it
    // (the add / edit flyout), so its surface can show the page through it
    // (the overlays that show it count themselves in, see EbPopupBackground)
    property int sceneUsers: 0
    readonly property bool sceneOn: sceneUsers > 0
    // the theme's <layout radius>, or -1
    readonly property real layoutRadius: themed && theme.layout.radius >= 0 ? theme.layout.radius : -1
    property Item scene: null
    // how far the scene picture starts below the window's top (the title bar), for surfaces that use it
    readonly property real sceneTop: contentItem.y
    property alias dockLane: dockLaneItem
    readonly property bool boardButtonsInDock: sidebarDock && themed && theme.layout.boardButtons === "dock"
    // (a color of "system" is the user's own accent color, e.g. <sidebar activeIconColor="system">)
    function sideColor(key, fallback) { return themed && theme.sidebar[key] ? (theme.sidebar[key] === "system" ? systemAccent : theme.sidebar[key]) : fallback }
    readonly property var sidebarDefaultOrder: ["@top", "toggle", "board", "studio", "library", "routing", "themes", "|", "@bottom", "settings"]
    // what each sidebar entry is: icon, text fallback, tooltip / label, the page it opens, its <hide> name
    function navInfo(name) {
        var n = {
            toggle:   { icon: "chevron",  glyph: "›", tip: sidebarOpen ? qsTr("Collapse sidebar") : qsTr("Expand sidebar"), page: "", iconSize: 18 },
            // (`short`: the name under the dock's icons)
            board:    { icon: "home",     glyph: "⌂", tip: qsTr("Soundboard"),    page: "board",    short: qsTr("Home") },
            studio:   { icon: "studio",   glyph: "♫", tip: qsTr("Sound editor"),  page: "studio",   short: qsTr("Editor") },
            library:  { icon: "library",  glyph: "☰", tip: qsTr("Sound library"), page: "library",  short: qsTr("Library") },
            routing:  { icon: "routing",  glyph: "⇉", tip: qsTr("App routing"),   page: "routing",  short: qsTr("Routing") },
            themes:   { icon: "themes",   glyph: "◐", tip: qsTr("Themes"),        page: "themes",   short: qsTr("Themes") },
            settings: { icon: "settings", glyph: "⚙", tip: qsTr("Settings"),      page: "settings", short: qsTr("Settings") }
        }[name]
        if (!n) return null
        n.hide = "sidebar." + (name === "toggle" ? "toggle" : n.page)
        return n
    }
    readonly property real sidebarWidth: themed && !newLayout ? theme.sidebar.width : 50
    readonly property real sidebarExpandedWidth: themed && !newLayout ? theme.sidebar.expandedWidth : 205
    // The sidebar floats a little away from the window's edges, with rounded corners (not in a theme).
    // the new look uses one spacing everywhere: window edge, between panels, around the filter row, the box and the buttons
    readonly property real pad: 16
    // the space left and right of a page's content (the new look: the same as everywhere else)
    readonly property real pageLeft: !newLayout ? 32 : 0       // (the sidebar's gap already leaves one `pad`)
    readonly property real pageRight: !newLayout ? 32 : pad
    readonly property real sidebarGap: !newLayout ? 0 : pad
    readonly property real sidebarLeft: !newLayout ? 0 : 14      // from the window edge to the sidebar
    // the room the sidebar takes (it pushes the pages aside when it opens): one animated number that the
    // sidebar, the pages and the title bar all follow
    readonly property real sidebarTarget: (sidebarOpen ? sidebarExpandedWidth : sidebarWidth) + sidebarLeft + sidebarGap
    property real sidebarSpace: sidebarTarget
    Behavior on sidebarSpace { enabled: !win.themeSwitching; NumberAnimation { duration: win.dur(160); easing.type: Easing.OutCubic } }
    Component {
        id: sidebarComponent
        Item {
            id: sbBox
            height: parent ? parent.height : 0
            width: win.sidebarSpace
        Rectangle {
            id: sbRect
            x: win.sidebarLeft
            y: win.sidebarGap
            height: sbBox.height - 2 * win.sidebarGap
            width: sbBox.width - win.sidebarLeft - win.sidebarGap
            radius: win.newLayout ? 14 : 0
            border.width: win.newLayout ? 1 : 0
            border.color: win.ink(0.06)
            color: win.themeColor("sidebar", win.seeThrough(win.surface(Qt.tint(palette.window, win.ink(0.06)), 0.14), 0.55))
            clip: true
            ThemeSurface { anchors.fill: parent; z: -1 }

            ColumnLayout {
                anchors.fill: parent
                anchors.topMargin: 10
                anchors.bottomMargin: 10
                anchors.leftMargin: 0
                anchors.rightMargin: 0
                spacing: 8

                // The sidebar's contents in order: a theme can reorder them with <order area="sidebar">.
                // "|" is the stretchy gap; "@top" / "@bottom" are the theme's sidebarTop / sidebarBottom elements.
                Repeater {
                    model: win.orderOf("sidebar", win.sidebarDefaultOrder)
                    Item {
                        id: slot
                        required property string modelData
                        readonly property bool gap: modelData === "|"
                        readonly property bool elements: modelData === "@top" || modelData === "@bottom"
                        readonly property var info: win.navInfo(modelData)
                        visible: gap || (elements ? extra.count > 0 : (info !== null && win.shown(info.hide)))
                        Layout.fillWidth: true
                        Layout.fillHeight: gap
                        Layout.preferredHeight: gap ? 0 : elements ? extraCol.implicitHeight : 40

                        Column {
                            id: extraCol
                            width: parent.width
                            visible: slot.elements
                            Repeater {
                                id: extra
                                model: slot.elements ? win.themeElements(slot.modelData === "@top" ? "sidebarTop" : "sidebarBottom") : []
                                ThemeSlot { required property string modelData; width: extraCol.width; fit: true; source: modelData }
                            }
                        }
                        SidebarButton {
                            visible: slot.info !== null
                            x: Math.round((win.sidebarWidth - 40) / 2)
                            width: wide ? slot.width - 2 * x : 40
                            height: 40
                            iconName: slot.info ? slot.info.icon : ""
                            glyph: slot.info ? slot.info.glyph : ""
                            iconSize: slot.info && slot.info.iconSize ? slot.info.iconSize : (win.themed ? win.theme.sidebar.iconSize : 26)
                            iconRotation: slot.modelData === "toggle" && win.sidebarOpen ? 180 : 0
                            tip: slot.info ? slot.info.tip : ""
                            showTip: slot.modelData !== "toggle"
                            label: slot.modelData === "toggle" ? "" : tip
                            active: slot.info !== null && slot.info.page !== "" && win.page === slot.info.page
                            onClicked: { if (slot.modelData === "toggle") win.toggleSidebar(); else win.page = slot.info.page }
                        }
                    }
                }
            }
        }
        }
    }

    // ---------------------------------------------------------- content ----
    // The first start: the setup wizard is a small window of its own; this one opens when it is done.
    Component { id: setupWindow; SetupWizard {} }
    property var setupWin: null
    Timer {
        interval: 0
        running: !win.setupDone
        onTriggered: {
            win.setupWin = setupWindow.createObject(null, { mainWindow: win })
            // the wizard goes first, then this window opens (where the system puts a new window)
            win.setupWin.finished.connect(function () {
                win.setupWin.hide()
                setupFinish.start()
            })
        }
    }
    Timer {
        id: setupFinish
        interval: 150
        onTriggered: {
            var w = win.setupWin
            win.setupWin = null
            win.setupDone = true
            win.reload()
            w.destroy(300)
        }
    }

    RowLayout {
        anchors.fill: parent
        anchors.topMargin: win.barH
        spacing: 0
        visible: win.setupDone

        // ---- sidebar (left, or right when the theme says so)
        Loader {
            id: leftSidebar
            Layout.fillHeight: true
            Layout.preferredWidth: active ? win.sidebarSpace : 0
            active: !win.sidebarRight && !win.sidebarDock
            visible: active
            sourceComponent: sidebarComponent
        }

        // ---- center: page + bottom-left action buttons
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            // the dock floats below the pages: keep that strip free
            Layout.bottomMargin: win.sidebarDock ? win.dockHeight + 22 : 0
            spacing: 0

            StackLayout {
                id: pageStack
                Layout.fillWidth: true
                Layout.fillHeight: true
                currentIndex: win.pageNames.indexOf(win.page)

                BoardPage {
                    id: board
                    backend: win.backendRef
                    sounds: win.sounds
                    playing: win.playing
                    sortMode: win.sortMode
                    showIds: win.showIds
                    tileColors: win.tileColors
                    progressMap: win.progress
                    levelMap: win.levels
                    onAddRequested: { win.page = "board"; editor.openNew() }
                    onDeleteRequested: function (ids) { win.askDelete(ids) }
                    onEditRequested: function (sound) { editor.openEdit(sound) }
                    onFilesAdded: function (n) { win.toast(n === 1 ? qsTr("Added 1 sound") : qsTr("Added %1 sounds").arg(n)) }
                    onAddFailed: function (m) { win.toast(m) }
                }
                // The other pages are made the first time they are opened (and then kept, so whatever you were
                // doing there is still there): nothing is built for pages you never visit.
                Loader {
                    active: win.visited.studio === true
                    sourceComponent: StudioPage {
                        backend: win.backendRef
                        progressMap: win.progress
                    }
                }
                Loader {
                    active: win.visited.library === true
                    sourceComponent: LibraryPage {
                        backend: win.backendRef
                        onDeleteRequested: function (path, name) { win.askDeleteFile(path, name) }
                        onRevertRequested: function (path, name) { win.pendingRevert = { path: path, name: name }; revertDialog.open() }
                    }
                }
                Loader {
                    active: win.visited.routing === true
                    sourceComponent: AppRoutingPage { backend: win.backendRef }
                }
                Loader {
                    id: themesLoader
                    active: win.visited.themes === true
                    onLoaded: if (win.pendingThemeFile !== "") win.openThemeFile(win.pendingThemeFile)
                    sourceComponent: ThemesPage {
                        backend: win.backendRef
                        onThemeChanged: win.loadTheme()
                    }
                }
                Loader {
                    id: settingsLoader
                    active: win.visited.settings === true
                    sourceComponent: SettingsPage {
                        backend: win.backendRef
                        onVisibleChanged: if (visible) refresh()
                    }
                }
            }

            // Loop / Stop under the board; a theme can reorder them (and the "|" gap) with <order area="boardButtons">
            GridLayout {
                visible: win.page === "board" && !win.boardButtonsInDock
                Layout.leftMargin: win.newLayout ? 0 : 20
                Layout.rightMargin: win.newLayout ? win.pad : 20   // in line with the tile box
                Layout.topMargin: win.newLayout ? win.pad : 10
                Layout.bottomMargin: win.newLayout ? win.pad : 18
                rows: 1
                columnSpacing: 10

                EbButton {
                    id: loopBtn
                    Layout.column: win.orderIndex("boardButtons", "loop", win.boardButtonOrder)
                    visible: win.shown("board.loop")
                    text: win.glyphBoardButtons ? "" : qsTr("Loop Sounds")
                    accent: win.loopAll && !win.glyphBoardButtons     // a glyph button changes its glyph color instead
                    implicitWidth: win.glyphBoardButtons ? 40 : 140
                    ToolTip.visible: win.glyphBoardButtons && hovered
                    ToolTip.delay: 500
                    ToolTip.text: win.loopAll ? qsTr("Stop looping sounds") : qsTr("Loop sounds")
                    Image {
                        visible: win.glyphBoardButtons
                        anchors.centerIn: parent
                        width: 22; height: 22
                        sourceSize: Qt.size(44, 44)
                        source: win.iconFor("loop", win.loopAll ? palette.highlight : palette.windowText)
                    }
                    // switches at once (the next poll confirms it), so it never shows the old state first
                    onClicked: { win.loopAll = !win.loopAll; backend.toggleLoopAll() }
                }
                EbButton {
                    id: stopBtn
                    Layout.column: win.orderIndex("boardButtons", "stop", win.boardButtonOrder)
                    visible: win.shown("board.stop")
                    text: win.glyphBoardButtons ? "" : qsTr("Stop All Sounds")
                    implicitWidth: win.glyphBoardButtons ? 40 : 160
                    ToolTip.visible: win.glyphBoardButtons && hovered
                    ToolTip.delay: 500
                    ToolTip.text: qsTr("Stop all sounds")
                    Image {
                        visible: win.glyphBoardButtons
                        anchors.centerIn: parent
                        width: 22; height: 22
                        sourceSize: Qt.size(44, 44)
                        source: win.iconFor("stop", palette.windowText)
                    }
                    onClicked: backend.stopAll()
                }
                EbButton {
                    id: hearBtn
                    Layout.column: win.orderIndex("boardButtons", "hear", win.boardButtonOrder)
                    visible: win.shown("board.hear")
                    enabled: win.canHearSelf
                    text: win.glyphBoardButtons ? "" : qsTr("Hear Yourself")
                    accent: win.hearSelf && !win.glyphBoardButtons
                    implicitWidth: win.glyphBoardButtons ? 40 : 140
                    // the text style says it on the button; the tooltip stays to explain why it is switched off
                    ToolTip.visible: hovered && (win.glyphBoardButtons || !win.canHearSelf)
                    ToolTip.delay: 500
                    ToolTip.text: !win.canHearSelf ? qsTr("Choose a microphone in Settings to hear yourself")
                                  : win.hearSelf ? qsTr("Stop hearing yourself") : qsTr("Hear yourself")
                    Image {
                        visible: win.glyphBoardButtons
                        anchors.centerIn: parent
                        width: 22; height: 22
                        sourceSize: Qt.size(44, 44)
                        opacity: hearBtn.enabled ? 1 : 0.4
                        source: win.iconFor("headphones", win.hearSelf ? palette.highlight : palette.windowText)
                    }
                    onClicked: { win.hearSelf = !win.hearSelf; backend.toggleHearSelf() }
                }
                Item { Layout.column: win.orderIndex("boardButtons", "|", win.boardButtonOrder); Layout.fillWidth: true }
            }
        }

        Loader {
            id: rightSidebar
            Layout.fillHeight: true
            Layout.preferredWidth: active ? win.sidebarSpace : 0
            active: win.sidebarRight
            visible: active
            sourceComponent: sidebarComponent
        }

        // ---- add / edit sound panel
        EditorPanel {
            id: editor
            boundRight: win.sidebarSpace + board.gridRight + 4
            backend: win.backendRef
            colors: win.tileColors
            onDeleteRequested: function (id) { win.askDelete([id]) }
        }
    }

    // The title bar runs across the whole window, above the sidebar and the pages.
    EbTitleBar {
        id: titleBar
        z: 60
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: win.barH
    }
    EbResizeEdges { z: 100 }

    // Soundboard scroll bar: full window height, at the right edge of the content area
    // (just left of the key editor when that is open).
    EbScrollBar {
        id: boardBar
        visible: win.setupDone && win.page === "board"
        orientation: Qt.Vertical
        x: win.width - width
        y: win.barH
        width: 9
        height: parent.height - win.barH - win.windowRadius
        z: 50
        // (Bindings, not plain bindings: dragging the bar writes its own position, which would end a plain
        // binding for good, and the bar would stop following the board afterwards). RestoreNone: when the
        // Binding lets go (you grab the bar), the bar must stay where the board is, not go back to the value
        // it had before the Binding first ran, which made it jump after any scrolling.
        Binding { target: boardBar; property: "size"; value: board.flick.visibleArea.heightRatio; restoreMode: Binding.RestoreNone }
        Binding { target: boardBar; property: "position"; value: board.flick.visibleArea.yPosition; when: !boardBar.pressed; restoreMode: Binding.RestoreNone }
        onPositionChanged: {
            if (pressed) board.flick.contentY = board.flick.originY + position * board.flick.contentHeight
        }
    }

    // ------------------------------------------------- delete confirmation ----
    property var pendingDelete: []
    property var pendingFile: ({ path: "", name: "" })      // a downloaded sound (Sound library)
    readonly property bool deletingFile: pendingFile.path !== ""
    function askDelete(ids) {
        pendingFile = { path: "", name: "" }
        pendingDelete = ids
        deleteDialog.open()
    }
    function askDeleteFile(path, name) {
        pendingDelete = []
        pendingFile = { path: path, name: name }
        deleteDialog.open()
    }
    function confirmDelete() {
        if (deletingFile) {
            var err = backend.libDelete(pendingFile.path)
            if (err !== "") toast(err)
            pendingFile = { path: "", name: "" }
            deleteDialog.close()
            return
        }
        for (var i = 0; i < pendingDelete.length; i++)
            backend.removeSound(pendingDelete[i])
        if (pendingDelete.indexOf(editor.editId) >= 0) editor.open = false
        board.clearSelection()
        pendingDelete = []
        deleteDialog.close()
    }
    Popup {
        id: deleteDialog
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        focus: true
        width: 380
        padding: 24
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onClosed: { win.pendingDelete = []; win.pendingFile = { path: "", name: "" } }
        Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, 0.5); radius: win.windowRadius }
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 120 } }
        background: EbPopupBackground { kind: "dialog" }
        contentItem: ColumnLayout {
            spacing: 14
            EbLabel { 
                Layout.fillWidth: true
                text: win.deletingFile ? qsTr("Delete downloaded sound?")
                      : win.pendingDelete.length > 1
                      ? qsTr("Delete %1 sounds?").arg(win.pendingDelete.length)
                      : qsTr("Delete sound?")
                font.pixelSize: 20
                font.weight: Font.DemiBold
            }
            EbLabel { 
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                opacity: 0.7
                text: win.deletingFile
                      ? qsTr("“%1” will be deleted from your computer. Sounds on your board that use it will stop working.").arg(win.pendingFile.name)
                      : win.pendingDelete.length > 1
                      ? qsTr("They will be removed from the board. The audio files themselves are not touched.")
                      : qsTr("It will be removed from the board. The audio file itself is not touched.")
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 6
                spacing: 8
                Item { Layout.fillWidth: true }
                EbButton { text: qsTr("Cancel"); onClicked: deleteDialog.close() }
                EbButton { text: qsTr("Delete"); danger: true; accent: false; onClicked: win.confirmDelete() }
            }
        }
    }

    // ------------------------------------- settings file could not be read ----
    Popup {
        id: configDialog
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        focus: true
        width: 420
        padding: 24
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, 0.5); radius: win.windowRadius }
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 120 } }
        background: EbPopupBackground { kind: "dialog" }
        contentItem: ColumnLayout {
            spacing: 14
            EbLabel {
                Layout.fillWidth: true
                text: qsTr("Your settings could not be loaded")
                font.pixelSize: 20
                font.weight: Font.DemiBold
                wrapMode: Text.Wrap
            }
            EbLabel {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                opacity: 0.7
                text: qsTr("EasyBoard could not read its settings file, so it started with fresh settings. The old file was kept in the config folder.")
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 6
                spacing: 8
                Item { Layout.fillWidth: true }
                EbButton { text: qsTr("Dismiss"); onClicked: configDialog.close() }
                EbButton {
                    text: qsTr("Open Config Folder")
                    accent: true
                    onClicked: { backend.openConfigFolder(); configDialog.close() }
                }
            }
        }
    }

    // ----------------------------------------------- revert confirmation ----
    property var pendingRevert: ({ path: "", name: "" })
    Popup {
        id: revertDialog
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        focus: true
        width: 400
        padding: 24
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, 0.5); radius: win.windowRadius }
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 120 } }
        background: EbPopupBackground { kind: "dialog" }
        contentItem: ColumnLayout {
            spacing: 14
            EbLabel { 
                Layout.fillWidth: true
                text: qsTr("Revert sound?")
                font.pixelSize: 20
                font.weight: Font.DemiBold
            }
            EbLabel { 
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                opacity: 0.7
                text: qsTr("“%1” will be downloaded again and replace your edited version. Your edits will be lost.").arg(win.pendingRevert.name)
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 6
                spacing: 8
                Item { Layout.fillWidth: true }
                EbButton { text: qsTr("Cancel"); onClicked: revertDialog.close() }
                EbButton {
                    text: qsTr("Revert")
                    accent: true
                    onClicked: {
                        backend.libRevert(win.pendingRevert.path)
                        revertDialog.close()
                    }
                }
            }
        }
    }

    // ------------------------------------------------------------ toast ----
    Item {
        id: toastBox
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: win.sidebarDock ? 84 : 24      // (above the dock, not behind it)
        z: 70
        opacity: 0
        width: Math.min(parent.width - 40, toastLabel.implicitWidth + 32)
        height: toastLabel.implicitHeight + 22
        Behavior on opacity { NumberAnimation { duration: 200 } }
        EbPopupBackground { anchors.fill: parent; kind: "toast"; active: toastBox.opacity > 0 }
        EbLabel { 
            id: toastLabel
            anchors.centerIn: parent
            width: parent.width - 32
            wrapMode: Text.Wrap
            horizontalAlignment: Text.AlignHCenter
            color: win.surfaceOn ? palette.windowText : palette.toolTipText
        }
        Timer { id: toastTimer; interval: 3000; onTriggered: toastBox.opacity = 0 }
    }

    // ---- the dock (<sidebar position="bottom">): the pages in one round pill, the expand button
    // as its own round button beside it, floating at the bottom in the middle of the window
    // the strip the dock floats in: pages can put their own buttons on both sides of the dock (the left group
    // ends before the dock, the right group starts after it)
    Item {
        id: dockLaneItem
        visible: win.setupDone && win.editorButtonsInDock && win.page === "studio"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 14
        height: win.dockHeight
        z: 40
        readonly property real dockLeft: dock.x
        readonly property real dockRight: dock.x + dock.width
    }
    Row {
        id: dock
        visible: win.setupDone && win.sidebarDock
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 14
        anchors.horizontalCenter: parent.horizontalCenter
        // in a narrow window the dock moves right rather than covering Loop / Stop
        anchors.horizontalCenterOffset: dockButtons.visible ? Math.max(0, dockButtons.x + dockButtons.width + 16 - (parent.width - width) / 2) : 0
        spacing: 10
        z: 40
        readonly property var pages: win.orderOf("sidebar", win.sidebarDefaultOrder).filter(function (n) {
            var i = win.navInfo(n)
            return i !== null && n !== "toggle" && win.shown(i.hide)
        })

        Rectangle {
            id: pill
            height: win.dockHeight
            // (the circle is wider than its button, see `bubblePad`: the dock leaves room for it at both ends)
            width: pageRow.width + (win.dockLabels ? 28 : 16)
            radius: height / 2
            color: win.themeColor("sidebar", Qt.rgba(1, 1, 1, 0.2))
            border.width: 1
            border.color: win.themeColor("controlBorder", win.ink(0.14))
            ThemeSurface { anchors.fill: parent; z: -1; radius: pill.radius }
            Shadow { z: -2 }
            Sheen { anchors.fill: parent; radius: pill.radius }
            // while the circle is lifted the whole dock brightens a little (a theme with surfaces)
            Rectangle {
                anchors.fill: parent
                radius: pill.radius
                color: "white"
                opacity: win.surfaceOn ? (win.isDark ? 0.035 : 0.07) * blob.lift : 0
                visible: opacity > 0.001
            }
            Behavior on width { enabled: !win.themeSwitching; NumberAnimation { duration: win.dur(160); easing.type: Easing.OutCubic } }
            scale: 1 + 0.03 * blob.lift
            // <sidebar slide="true">: one circle marks the open page and slides (and stretches, like a
            // drop of liquid) over to the next page when you click it
            Rectangle {
                id: blob
                readonly property bool on: win.themed && win.theme.sidebar.slide
                readonly property int index: dock.pages.findIndex(function (n) { var i = win.navInfo(n); return i && i.page === win.page })
                // (looked up again whenever the dock's buttons are made or the page changes: the buttons appear a
                // moment after the page list, and a binding on itemAt alone wouldn't notice, so the circle stayed
                // hidden until the first page change)
                property Item target: null
                function refresh() { target = index >= 0 ? pageRepeater.itemAt(index) : null }
                onIndexChanged: refresh()
                // With names under the icons the circle is wider than its button, reaching over the space between the buttons
                // (like iOS's tab bar: the buttons sit close together, the selection around one is roomy).
                readonly property real bubblePad: win.dockLabels ? 16 : 0
                readonly property real targetX: target ? pageRow.x + target.x - bubblePad / 2 : 0
                visible: on && target !== null
                y: pageRow.y
                width: target ? target.width + bubblePad : 40
                height: target ? target.height : 40
                radius: height / 2
                // Lifted, it is a clear drop (the theme's surface draws its edge, see the ThemeSurface below), and its fill is gone.
                // Without a surface the fill only gets lighter and a thin neutral ring appears.
                color: {
                    var c = Qt.color(win.sideColor("activeColor", palette.highlight))
                    return Qt.rgba(c.r, c.g, c.b, c.a * (1 - (win.surfaceOn ? 1 : 0.4) * Math.min(1, blob.lift)))
                }
                border.width: lift > 0.02 && !win.surfaceOn ? 1 : 0
                border.color: Qt.alpha(palette.windowText, 0.28 * Math.min(1, lift))
                // Slides to the open page in about the same time however far it is, so a page next door is
                // reached a little more slowly than a far one (that trip takes just slightly longer).
                Component.onCompleted: { refresh(); x = targetX; slidPage = win.page }
                // It only slides when you open another page. Anything else that moves it (applying a theme,
                // the dock or window changing size) puts it straight in its place.
                property string slidPage: ""
                function snap() { slide.stop(); x = targetX; slidPage = win.page }
                onVisibleChanged: snap()
                onOnChanged: snap()
                // Dragging it (see `grip` below): it follows the pointer, and settles on the nearest page when let go.
                property bool dragging: false
                property real dragStartX: 0
                // While you hold it or it travels to another page, the circle lifts into a lens: taller (a little past the dock) and
                // wider, clear, the dock around it a touch bigger and the icons under it magnified (like iOS's tab bar).
                // 0 = at rest, 1 = lifted.
                // (it lands as it arrives: lifted only until the last few pixels of the trip, and quick both ways)
                readonly property bool lifted: dragging || grip.held || (slide.running && Math.abs(targetX - x) > 14)
                property real lift: lifted ? 1 : 0
                Behavior on lift { NumberAnimation { duration: win.dur(blob.lifted ? 130 : 170); easing.type: blob.lifted ? Easing.OutBack : Easing.OutCubic; easing.overshoot: 1.2 } }
                function beginDrag() { slide.stop(); dragging = true; dragStartX = x; goalX = x; vel = 0 }
                // where the pointer holds it; it follows a little behind, like something with weight
                property real goalX: 0
                function dragTo(nx) {
                    var n = pageRepeater.count
                    if (n < 1) return
                    var first = pageRepeater.itemAt(0), last = pageRepeater.itemAt(n - 1)
                    if (!first || !last) return
                    // (a few pixels past the first and last page are allowed: the lens may reach over the dock's end)
                    var g = Math.max(pageRow.x + first.x - bubblePad / 2 - 6, Math.min(pageRow.x + last.x + last.width + bubblePad / 2 - width + 6, nx))
                    goalX = g
                }
                // It follows the pointer on a spring (a little give: it trails the pointer a few pixels, overshoots a hair, and
                // stretches toward where it is going while it is moving), like something with weight.
                property real vel: 0        // px per second
                FrameAnimation {
                    running: blob.dragging
                    onTriggered: {
                        var dt = Math.min(frameTime, 0.033)
                        var k = 1400, c = 2 * Math.sqrt(k) * 0.65
                        blob.vel += (k * (blob.goalX - blob.x) - c * blob.vel) * dt
                        blob.x += blob.vel * dt
                    }
                }
                function endDrag() {
                    dragging = false
                    var c = goalX + width / 2, best = -1, bestD = 1e9
                    for (var i = 0; i < pageRepeater.count; ++i) {
                        var it = pageRepeater.itemAt(i)
                        if (!it) continue
                        var d = Math.abs(pageRow.x + it.x + it.width / 2 - c)
                        if (d < bestD) { bestD = d; best = i }
                    }
                    var info = best >= 0 ? win.navInfo(dock.pages[best]) : null
                    if (info && info.page !== win.page) { win.page = info.page; return }    // slides on from here
                    slide.from = x                                                          // back to where it was
                    slide.to = targetX
                    slide.duration = win.dur(220)
                    slide.restart()
                }
                onTargetXChanged: {
                    if (dragging) return
                    if (!on || !visible || win.page === slidPage) { slide.stop(); x = targetX; slidPage = win.page; return }
                    slidPage = win.page
                    var near = 1 - Math.min(1, Math.abs(targetX - x) / Math.max(1, pageRow.width - 40))
                    slide.from = x
                    slide.to = targetX
                    slide.duration = win.dur(340 * (1 + 0.12 * near))
                    slide.restart()
                }
                NumberAnimation { id: slide; target: blob; property: "x"; easing.type: Easing.InOutCubic }
                Behavior on width { enabled: blob.on && !win.themeSwitching; NumberAnimation { duration: win.dur(220); easing.type: Easing.OutCubic } }
                // stretched while it travels, round again when it arrives; grows with the button under it
                // (gentle: next door it barely stretches, a long jump stretches more)
                property real stretch: dragging ? Math.min(0.3, 0.04 + Math.abs(vel) / 3000) : Math.min(0.32, Math.abs(targetX - x) / 320)
                // A theme with surfaces (the lens): it reacts to how fast it moves the way iOS's does: held still or slow it is wide and
                // round, and the faster it goes the narrower and taller it gets (squeezed along the way it moves). 0 = still, 1 = fast.
                property real speed: 0          // px per second, smoothed
                property real lastX: 0
                FrameAnimation {
                    running: blob.dragging || slide.running || Math.abs(blob.speed) > 5
                    onTriggered: {
                        var dt = Math.max(0.001, frameTime)
                        var v = (blob.x - blob.lastX) / dt
                        blob.lastX = blob.x
                        blob.speed += (v - blob.speed) * Math.min(1, dt * 14)
                    }
                }
                readonly property real squash: win.surfaceOn ? Math.min(1, Math.abs(speed) / 1100) : 0
                // (it follows smoothly: the pointer's speed jumps from one event to the next, and the circle shook with it)
                Behavior on stretch { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                // how wide it looks right now, and where its edges are (in the dock's coordinates): the open page's color
                // shows on the icons and names only inside these (see SidebarButton `litFrom` / `litTo`)
                readonly property real xScaleNow: (win.surfaceOn ? 1 - 0.32 * squash : 1 + stretch) * (1 + 0.18 * lift) * (target ? target.scale : 1)
                readonly property real lensLeft: x + width / 2 - width * xScaleNow / 2
                readonly property real lensRight: x + width / 2 + width * xScaleNow / 2
                readonly property real yScaleNow: (win.surfaceOn ? 1 + 0.2 * squash : 1 - stretch * 0.3) * (1 + lift * ((win.dockHeight + 10) / Math.max(1, height) - 1)) * (target ? target.scale : 1)
                transform: Scale {
                    origin.x: blob.width / 2
                    origin.y: blob.height / 2
                    xScale: blob.xScaleNow
                    yScale: blob.yScaleNow
                }
            }
            // The lifted circle as a clear drop: the theme's surface draws its edge. (Its own item at the circle's size, not
            // scaled with it, so the edge stays sharp.)
            Item {
                id: lensBox
                visible: blob.visible
                // above the icons: it shows them itself, bent (drawn under them, each icon would be there twice)
                z: 1
                width: blob.width * blob.xScaleNow
                height: blob.height * blob.yScaleNow
                x: blob.x + (blob.width - width) / 2
                y: blob.y + (blob.height - height) / 2
                ThemeSurface { anchors.fill: parent; lens: true; source: dockArt; radius: height / 2; shown: blob.lift > 0.01; opacity: Math.min(1, blob.lift * 1.5) }
            }
            // What the lifted circle bends: the dock itself (its fill and its edge) with the page buttons on it, so the dock
            // stays visible through the circle. (Not the dock item itself: the circle is inside it.)
            Item {
                id: dockArt
                width: pill.width
                height: pill.height
                visible: false
                Rectangle {
                    anchors.fill: parent
                    radius: pill.radius
                    // (about what the dock's glass looks like: a little lighter than what is behind it, with a soft light edge)
                    color: win.isDark ? Qt.rgba(1, 1, 1, 0.06) : Qt.rgba(1, 1, 1, 0.2)
                    border.width: 1.5
                    border.color: win.isDark ? Qt.rgba(1, 1, 1, 0.1) : Qt.rgba(1, 1, 1, 0.22)
                }
                ShaderEffectSource {
                    x: pageRow.x
                    y: pageRow.y
                    width: pageRow.width
                    height: pageRow.height
                    sourceItem: pageRow
                    live: true
                }
            }
            Row {
                id: pageRow
                anchors.centerIn: parent
                spacing: win.dockLabels ? 2 : 6
                Repeater {
                    id: pageRepeater
                    model: dock.pages
                    onItemAdded: Qt.callLater(blob.refresh)
                    onItemRemoved: Qt.callLater(blob.refresh)
                    SidebarButton {
                        required property string modelData
                        readonly property var info: win.navInfo(modelData)
                        width: win.dockLabels ? Math.max(60, labelWidth + 30) : wide ? 40 + labelWidth + 14 : 40
                        height: win.dockLabels ? win.dockHeight - 8 : 40
                        readonly property real labelWidth: labelMetrics.advanceWidth
                        TextMetrics { id: labelMetrics; font: win.dockLabels ? win.dockFont : win.sidebarFont; text: win.dockLabels ? info.short : info.tip }
                        label: win.dockLabels ? info.short : tip
                        iconName: info.icon
                        glyph: info.glyph
                        iconSize: win.dockLabels ? 26 : 22
                        tip: info.tip
                        active: win.page === info.page
                        drawActive: !blob.on            // the sliding circle shows the open page instead
                        // the open page's color shows on this button where the sliding circle is over it (like iOS's tab bar)
                        lit: blob.on && blob.visible
                        litFrom: Math.max(0, Math.min(width, blob.lensLeft - (pageRow.x + x)))
                        litTo: Math.max(0, Math.min(width, blob.lensRight - (pageRow.x + x)))
                        magnify: lit && !win.surfaceOn ? blob.lift * 0.16 * (litTo - litFrom) / Math.max(1, width) : 0
                        // no hover circle while the circle is lifted (it would be a second bubble)
                        hoverEnabled: !(blob.on && blob.lift > 0.02)
                        onClicked: win.page = info.page
                    }
                }
            }
            // The handle for dragging the circle with the left mouse button: over the circle, above the buttons. It
            // only watches: a plain click still reaches the button underneath, and a drag takes over from it.
            Item {
                id: grip
                visible: blob.on && blob.visible
                x: blob.x
                y: blob.y
                width: blob.width
                height: blob.height
                // the circle lifts the moment it is pressed, before it is moved at all
                readonly property bool held: gripTap.pressed || gripDrag.active
                TapHandler { id: gripTap; acceptedButtons: Qt.LeftButton }
                DragHandler {
                    id: gripDrag
                    target: null
                    dragThreshold: 3
                    acceptedButtons: Qt.LeftButton
                    onActiveChanged: if (active) blob.beginDrag(); else blob.endDrag()
                    onActiveTranslationChanged: if (active) blob.dragTo(blob.dragStartX + activeTranslation.x)
                }
            }
        }
        // expand: separate, round
        Rectangle {
            visible: win.shown("sidebar.toggle")
            width: win.dockHeight
            height: win.dockHeight
            radius: height / 2
            color: win.themeColor("sidebar", Qt.rgba(1, 1, 1, 0.2))
            border.width: 1
            border.color: win.themeColor("controlBorder", win.ink(0.14))
            ThemeSurface { anchors.fill: parent; z: -1; radius: parent.radius }
            Shadow { z: -2 }
            Sheen { anchors.fill: parent; radius: parent.radius }
            SidebarButton {
                anchors.centerIn: parent
                width: 40
                height: 40
                iconName: "chevron"
                glyph: "›"
                iconSize: 18
                iconRotation: win.sidebarOpen ? 180 : 0
                tip: win.sidebarOpen ? qsTr("Hide page names") : qsTr("Show page names")
                showTip: false
                label: ""
                onClicked: win.toggleSidebar()
            }
        }
    }

    // Loop / Hear yourself / Stop next to the dock (<layout boardButtons="dock">): separate round buttons with a glyph each
    // (DockRound.qml, which the Sound editor's buttons use as well)
    Row {
        id: dockButtons
        visible: win.setupDone && win.boardButtonsInDock && win.page === "board"
        anchors.left: parent.left
        anchors.leftMargin: 20
        anchors.verticalCenter: dock.verticalCenter
        // (each button's slot is as tall as the dock; the visible circle is 46 px, so subtract the empty rim)
        spacing: (win.themed ? win.theme.layout.dockButtonGap : 24) - (win.dockHeight - 46)
        z: 40
        DockRound {
            visible: win.shown("board.loop")
            icon: "loop"
            tip: win.loopAll ? qsTr("Stop looping sounds") : qsTr("Loop sounds")
            active: win.loopAll
            onClicked: { win.loopAll = !win.loopAll; backend.toggleLoopAll() }
        }
        DockRound {
            visible: win.shown("board.hear") && win.canHearSelf
            icon: "headphones"
            tip: win.hearSelf ? qsTr("Stop hearing yourself") : qsTr("Hear yourself")
            active: win.hearSelf
            onClicked: { win.hearSelf = !win.hearSelf; backend.toggleHearSelf() }
        }
        DockRound {
            visible: win.shown("board.stop")
            icon: "stop"
            tip: qsTr("Stop all sounds")
            onClicked: backend.stopAll()
        }
    }

    // theme decorations above everything; they can't be clicked, so the app stays usable
    Item {
        anchors.fill: parent
        z: 50
        enabled: false
        visible: win.setupDone
        Repeater {
            model: win.themeElements("overlay")
            ThemeSlot { required property string modelData; anchors.fill: parent; active: win.animate; source: modelData }
        }
    }

    component SidebarButton: AbstractButton {
        id: sb
        property string iconName        // name of an SVG in assets/icons
        property string glyph           // text fallback if the SVG can't be shown
        property int iconSize: 26
        property real iconRotation: 0
        property string tip
        property bool showTip: true     // false: `tip` is only for screen readers (the expand arrow)
        property string label: tip      // shown next to the icon when the sidebar is expanded
        property bool active: false
        property bool drawActive: true  // false: the open page's fill is drawn by someone else (the dock's sliding circle)
        // The dock's sliding circle sets these: `lit` while it is in use, and between `litFrom` and `litTo` (x, in this
        // button) the icon and name show the open page's color, so it changes only where the circle is, not all at once.
        property bool lit: false
        property real litFrom: 0
        property real litTo: 0
        readonly property bool fullyLit: lit && litFrom <= 0.5 && litTo >= width - 0.5
        property real magnify: 0        // the icon and label grow by this much (under the dock's lifted circle)
        // the theme can set the icon color and the active / hover fills (<sidebar iconColor activeColor
        // hoverColor>), and the open page's icon and label color (<sidebar activeIconColor>)
        // (the new look: the open page is shown by its glyph and label in the accent color, with no fill)
        readonly property color restInk: win.sideColor("iconColor", palette.windowText)
        readonly property color activeInk: win.themed && win.theme.sidebar.activeIconColor !== "" ? win.sideColor("activeIconColor", palette.highlight)
                                           : win.newLayout && drawActive ? palette.highlight
                                           : restInk
        readonly property color inkColor: !lit && active ? activeInk : restInk
        // under the mouse the icon gets a little brighter (more of the text color), so it's clear which one you're on
        readonly property color glyphInk: hovered && inkColor === restInk ? Qt.tint(restInk, Qt.alpha(palette.windowText, 0.4)) : inkColor
        readonly property bool wide: win.sidebarOpen && label !== "" && !win.dockLabels
        padding: 0
        hoverEnabled: true
        // grows a little under the mouse when the theme asks for it (<sidebar hoverScale="1.15">)
        scale: hovered ? (win.themed ? win.theme.sidebar.hoverScale : 1) : 1
        // no overshoot: what you see while it grows is what it looks like when it's grown
        Behavior on scale { NumberAnimation { duration: win.dur(160); easing.type: Easing.OutCubic } }
        // Buttons that grow are drawn as one picture (at twice the size, so it stays sharp). Otherwise Qt
        // draws a moving item a little differently from a still one, and the icon visibly jumps when the
        // growing stops.
        layer.enabled: win.themed && win.theme.sidebar.hoverScale > 1
        layer.smooth: true
        layer.mipmap: true
        layer.textureSize: Qt.size(width * 2, height * 2)
        ToolTip.visible: showTip && hovered && !wide && !(win.themed && !win.theme.sidebar.tooltips)
        ToolTip.text: tip
        ToolTip.delay: 400
        Accessible.name: tip
        background: Rectangle {
            radius: win.sidebarDock ? height / 2 : (win.themed ? win.theme.sidebar.radius : 12)
            color: sb.active ? (sb.drawActive ? (win.newLayout ? win.sideColor("activeColor", win.ink(0.12)) : win.sideColor("activeColor", palette.highlight)) : "transparent")
                 : sb.hovered ? win.sideColor("hoverColor", win.ink(0.12))
                 : "transparent"
        }
        contentItem: Item {
            scale: 1 + sb.magnify
            SideFace { width: parent.width; height: parent.height; button: sb; ink: sb.inkColor; glyphInk: sb.glyphInk; visible: !sb.fullyLit }
            // the same again in the open page's color, cut to the part the dock's circle is over
            Item {
                id: litClip
                visible: sb.lit && width > 0.5
                clip: true
                x: sb.litFrom
                width: Math.max(0, sb.litTo - sb.litFrom)
                height: parent.height
                SideFace { x: -litClip.x; width: sb.width; height: sb.height; button: sb; ink: sb.activeInk; shown: litClip.visible }
            }
        }
    }

    // an icon and a name, in one color (a SidebarButton draws it twice while the dock's circle is moving)
    component SideFace: Item {
        id: face
        required property var button
        property color ink
        property color glyphInk: ink      // the icon, and the name under it in the dock (a little brighter under the mouse)
        property bool shown: true
        // (the dock with names under the icons: the icon on top, centered, and the name below it)
        readonly property bool below: win.dockLabels && button.label !== ""
        // the icon keeps its place in the 40 px column, so it doesn't move when the sidebar opens
        Item {
            id: iconBox
            width: 40
            height: 40
            x: face.below ? (face.width - width) / 2 : 0
            y: face.below ? -1 : (face.height - height) / 2
            Image {
                id: svg
                anchors.centerIn: parent
                width: face.button.iconSize
                height: face.button.iconSize
                sourceSize: Qt.size(face.button.iconSize * 2, face.button.iconSize * 2)
                source: face.shown && face.button.iconName !== "" ? win.iconFor(face.button.iconName, face.glyphInk) : ""
                fillMode: Image.PreserveAspectFit
                smooth: true
                rotation: face.button.iconRotation
                Behavior on rotation { NumberAnimation { duration: 140 } }
            }
            EbText { 
                anchors.centerIn: parent
                visible: svg.status !== Image.Ready
                text: face.button.glyph
                font.pixelSize: face.button.iconSize
                color: face.glyphInk
            }
        }
        EbText {
            visible: face.below
            anchors.horizontalCenter: parent.horizontalCenter
            y: iconBox.y + 34
            text: face.button.label
            font: win.dockFont
            color: face.glyphInk
        }
        EbText { 
            anchors.left: iconBox.right
            anchors.leftMargin: 2
            anchors.right: parent.right
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            // the label types itself out as the sidebar opens (and back in as it closes)
            readonly property real reveal: Math.max(0, Math.min(1, (win.sidebarSpace - win.sidebarWidth - win.sidebarLeft - win.sidebarGap)
                                                                   / Math.max(1, win.sidebarExpandedWidth - win.sidebarWidth)))
            visible: face.button.label !== "" && reveal > 0 && !face.below
            // the newest letter fades in as it appears
            readonly property real typed: face.button.label.length * reveal
            readonly property int whole: Math.min(face.button.label.length, Math.floor(typed))
            textFormat: Text.RichText
            // A long name wraps to a second row. The whole name is always laid out (the letters that are not typed yet are
            // see-through), so the words don't jump between the rows while it types itself out.
            wrapMode: Text.WordWrap
            // (decided from the name's width at the normal size, not from the rows drawn, so the size can't flip back and forth)
            readonly property bool twoRows: fullName.width > width
            TextMetrics { id: fullName; font: win.sidebarFont; text: face.button.label }
            lineHeight: twoRows ? 0.92 : 1
            text: {
                var label = face.button.label
                var c = String(face.ink).replace("#", "")
                if (c.length === 8) c = c.substring(2)
                if (whole >= label.length) return label
                var a = Math.round((typed - whole) * 255)
                var hex = ("0" + a.toString(16)).slice(-2)
                return label.substring(0, whole) + '<font color="#' + hex + c + '">' + label.charAt(whole) + '</font><font color="#00' + c + '">' + label.substring(whole + 1) + '</font>'
            }
            elide: Text.ElideNone
            font: twoRows ? Qt.font({ family: win.sidebarFont.family, pixelSize: win.sidebarFont.pixelSize - 1, weight: win.sidebarFont.weight }) : win.sidebarFont
            color: face.ink
        }
    }
}
