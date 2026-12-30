import QtQuick
import QtQuick.Shapes
import QtQuick.Effects
import QtQuick.Controls
import QtQuick.Layouts
import QtQml.Models

Item {
    id: root
    // menus fade in and out (<controls menuAnimation="true">); read here, Transitions can't see the window
    readonly property bool menuAnim: !!(Window.window && Window.window.menuAnimation)
    property var backend
    property var sounds: []
    property var playing: []
    property var progressMap: ({})
    property var levelMap: ({})   // sound id -> how loud it plays (0..1)
    property string sortMode: "manual"
    property bool showIds: true
    property var tileColors: []
    readonly property var colorNames: [qsTr("Default"), qsTr("Red"), qsTr("Orange"), qsTr("Yellow"),
                                       qsTr("Green"), qsTr("Teal"), qsTr("Blue"), qsTr("Purple"), qsTr("Magenta"),
                                       qsTr("Pink"), qsTr("Light green"), qsTr("Light blue")]
    property var hiddenColors: ({})      // lower-case color ("" = default) -> true while hidden
    property int hiddenCount: 0

    function toggleColor(c) {
        var key = (c || "").toLowerCase()
        var m = Object.assign({}, hiddenColors)
        if (m[key]) delete m[key]; else m[key] = true
        hiddenColors = m
        hiddenCount = Object.keys(m).length
        saveHidden()
        rebuild()
    }
    // stored in the config ("" -> "default") so the command line --list-full can report it
    function saveHidden() {
        if (!backend) return
        backend.setHiddenColors(Object.keys(hiddenColors).map(function (k) { return k === "" ? "default" : k }).join(","))
    }
    function loadHidden() {
        if (!backend) return
        var arr = JSON.parse(backend.settings()).hiddenColors || []
        var m = {}
        for (var i = 0; i < arr.length; i++) m[arr[i] === "default" ? "" : arr[i]] = true
        hiddenColors = m
        hiddenCount = Object.keys(m).length
    }
    function hideAllColors() {
        var m = {}
        for (var i = 0; i < tileColors.length; i++) m[tileColors[i].toLowerCase()] = true
        hiddenColors = m
        hiddenCount = tileColors.length
        saveHidden()
        rebuild()
    }
    function showAllColors() { hiddenColors = ({}); hiddenCount = 0; saveHidden(); rebuild() }
    property alias flick: grid          // the window-level scroll bar in Main.qml drives this

    signal addRequested()
    signal deleteRequested(var ids)
    signal editRequested(var sound)
    signal filesAdded(int count)
    signal addFailed(string message)

    // a theme can change the tiles: their width, no pictures, no IDs (<tiles width pictures ids>)
    readonly property var themeTiles: Window.window && Window.window.themed ? Window.window.theme.tiles : null
    // The new look spaces everything by one amount (Main.qml's `pad`): between the tiles and from them to the box.
    // Tiles keep their size; a row holds as many as fit, starting from the left.
    readonly property bool plainLook: !Window.window || Window.window.newLayout
    readonly property real cellGap: plainLook ? Window.window.pad : 24
    readonly property real cellEdge: plainLook ? Window.window.pad / 2 : 0     // a cell already leaves half a gap
    readonly property real gridInner: gridClip.width - 2 * cellEdge
    readonly property int tileW: themeTiles && themeTiles.width > 0 ? themeTiles.width : 175
    readonly property int fitCols: Math.max(1, Math.floor(gridInner / (tileW + cellGap)))
    readonly property real hGap: cellGap
    readonly property bool tilePictures: !themeTiles || themeTiles.pictures
    // Will the board need its scroll bar? Judged with the narrower (scroll bar) layout, so the answer
    // can't flip back and forth when the margin changes.
    readonly property bool scrollable: {
        var cols = Math.max(1, Math.floor((root.width - 14 - 26 - 8) / (tileW + cellGap)))
        var rows = Math.ceil(grid.count / cols)
        return rows * (tileH + cellGap) + (selCount > 0 ? 70 : 0) > gridBg.height
    }
    readonly property bool coverTiles: !Window.window || Window.window.coverPictures
    readonly property int tileH: tilePictures ? (coverTiles ? (plainLook ? Math.round(tileW * 1.3) : Math.round(tileW * 1.2)) : tileW + 68) : 92
    readonly property var sortKeys: ["manual", "az", "id", "len", "color", "added"]
    readonly property var sortLabels: [qsTr("Manual"), qsTr("A-Z"), qsTr("ID"), qsTr("Length"), qsTr("Color"), qsTr("Added")]
    FontMetrics { id: sortFm; font.pixelSize: 15 }
    readonly property int sortWidth: {
        var w = 0
        for (var i = 0; i < sortLabels.length; i++)
            w = Math.max(w, sortFm.advanceWidth(qsTr("Sort: %1").arg(sortLabels[i]) + " ↓"))
        return Math.max(150, Math.ceil(w) + 52)
    }
    readonly property bool canReorder: sortMode === "manual" && searchField.text.trim() === ""

    // ---- multi-select -------------------------------------------------
    property var selected: ({})          // sid -> true
    property int selCount: 0
    property string anchorId: ""

    function setSelected(map, anchor) {
        selected = map
        selCount = Object.keys(map).length
        if (anchor !== undefined) anchorId = anchor
    }
    function clearSelection() { setSelected({}, "") }
    function selectedIds() { return Object.keys(selected) }
    function visibleIds() {
        var out = []
        for (var i = 0; i < visualModel.items.count; i++) {
            var m = visualModel.items.get(i).model
            if (m.kind === "sound") out.push(m.sid)
        }
        return out
    }
    function selectAll() {
        var m = {}
        var ids = visibleIds()
        for (var i = 0; i < ids.length; i++) m[ids[i]] = true
        setSelected(m, anchorId)
    }
    function tileClicked(sid, mods) {
        var ctrl = (mods & Qt.ControlModifier) !== 0
        var shift = (mods & Qt.ShiftModifier) !== 0
        var m = Object.assign({}, selected)
        if (shift && anchorId !== "") {
            var ids = visibleIds()
            var a = ids.indexOf(anchorId), b = ids.indexOf(sid)
            if (a >= 0 && b >= 0) {
                if (!ctrl) m = {}
                for (var i = Math.min(a, b); i <= Math.max(a, b); i++) m[ids[i]] = true
                setSelected(m)
                return
            }
        }
        if (ctrl || shift || selCount > 0) {
            if (m[sid]) delete m[sid]; else m[sid] = true
            setSelected(m, sid)
            return
        }
        backend.trigger(sid)
    }
    function colorSelection(color) {
        var err = backend.setSoundColor(selectedIds().join("\n"), color)
        if (err !== "") root.addFailed(err)
    }
    // the color every selected sound has ("" = default), or null when they differ
    function selectionColor() {
        var found = null
        for (var i = 0; i < sounds.length; i++) {
            if (!selected[sounds[i].id]) continue
            var c = (sounds[i].color || "").toLowerCase()
            if (found === null) found = c
            else if (found !== c) return null
        }
        return found
    }
    function pruneSelection() {
        var m = {}
        var any = false
        for (var i = 0; i < sounds.length; i++)
            if (selected[sounds[i].id]) { m[sounds[i].id] = true; any = true }
        if (Object.keys(m).length !== selCount) setSelected(m)
    }

    Keys.onEscapePressed: clearSelection()
    focus: true

    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    // "az"/"za", "id_asc"/"id_desc", ... <-> dropdown choice + "Reverse" switch
    function parseMode(m) {
        switch (m) {
        case "za": return { base: "az", rev: true }
        case "id_asc": return { base: "id", rev: false }
        case "id_desc": return { base: "id", rev: true }
        case "len_asc": return { base: "len", rev: false }
        case "len_desc": return { base: "len", rev: true }
        case "color": return { base: "color", rev: false }
        case "color_desc": return { base: "color", rev: true }
        case "added_asc": return { base: "added", rev: false }
        case "added_desc": return { base: "added", rev: true }
        case "az": return { base: "az", rev: false }
        default: return { base: "manual", rev: false }
        }
    }
    function composeMode(base, rev) {
        switch (base) {
        case "az": return rev ? "za" : "az"
        case "id": return rev ? "id_desc" : "id_asc"
        case "len": return rev ? "len_desc" : "len_asc"
        case "color": return rev ? "color_desc" : "color"
        case "added": return rev ? "added_desc" : "added_asc"
        default: return "manual"
        }
    }
    function openSortMenu() { sortPopup.open() }     // (used by the screenshot tool)
    // how much wider (+) or narrower (-) this page has to get for `cols` columns of tiles to fit (with a little to spare)
    readonly property real gridWidth: gridClip.width
    function widthNeeded(cols) {
        var cell = tileW + hGap
        var inner = plainLook ? cols * cell + 2 * cellEdge : cols * cell + (grid.centered ? 0 : 8)
        return inner + 24 - gridClip.width
    }
    // Ctrl+F: the search field gets the keyboard (with what is in it selected, so typing starts a new search)
    function focusSearch() { searchField.forceActiveFocus(); searchField.selectAll() }
    property bool reverseOn: false          // the "Reverse" entry at the end of the sort menu
    function syncSortUi() {
        var p = parseMode(sortMode)
        sortBox.currentIndex = sortKeys.indexOf(p.base)
        if (p.base !== "manual") reverseOn = p.rev      // (Manual has no direction: the switch keeps its place for the next sort)
    }
    function applySort() {
        if (!backend) return
        backend.setSortMode(composeMode(sortKeys[sortBox.currentIndex], reverseOn))
    }

    onVisibleChanged: { if (!visible) colorPopup.close(); settled = false; if (visible) settleTimer.restart() }
    // true once the board has been in view for a moment: only then do layout changes glide
    property bool settled: false
    Timer { id: settleTimer; interval: 300; running: true; onTriggered: root.settled = true }
    onSortModeChanged: syncSortUi()
    onSoundsChanged: { rebuild(); pruneSelection() }
    Component.onCompleted: { syncSortUi(); loadHidden(); rebuild() }

    // true while the window is closed to the tray for a while: no tiles are kept then (less memory)
    property bool suspended: false
    onSuspendedChanged: rebuild()
    // Brings the tiles up to date without making them again: a tile that is still there keeps its picture,
    // a changed one is updated, a moved one is moved (making all of them again took long and reloaded every
    // picture each time a sound was saved or the order changed).
    function rebuild() {
        var q = searchField.text.trim().toLowerCase()
        var want = []
        if (!suspended) {
            // index 0 is always the "+" tile
            want.push({ kind: "add", sid: "", sname: "", path: "", image: "",
                        volume: 1, looping: false, hotkey: "", tcolor: "" })
            for (var i = 0; i < sounds.length; i++) {
                var s = sounds[i]
                if (q !== "" && s.name.toLowerCase().indexOf(q) < 0 && s.id.indexOf(q) < 0) continue
                if (hiddenColors[(s.color || "").toLowerCase()]) continue
                want.push({ kind: "sound", sid: s.id, sname: s.name, path: s.path,
                            image: s.image || "", volume: s.volume, looping: s["loop"] === true,
                            hotkey: s.hotkey || "", tcolor: s.color || "" })
            }
        }
        var keys = ["sname", "path", "image", "volume", "looping", "hotkey", "tcolor"]
        for (var n = 0; n < want.length; n++) {
            var w = want[n]
            if (n < soundsModel.count && soundsModel.get(n).sid === w.sid && soundsModel.get(n).kind === w.kind) {
                // (already in place)
            } else {
                var from = -1
                for (var j = n + 1; j < soundsModel.count; j++)
                    if (soundsModel.get(j).sid === w.sid && soundsModel.get(j).kind === w.kind) { from = j; break }
                if (from >= 0) soundsModel.move(from, n, 1)
                else { soundsModel.insert(n, w); continue }
            }
            var row = soundsModel.get(n)
            for (var k = 0; k < keys.length; k++)
                if (row[keys[k]] !== w[keys[k]]) soundsModel.setProperty(n, keys[k], w[keys[k]])
        }
        if (soundsModel.count > want.length) soundsModel.remove(want.length, soundsModel.count - want.length)
    }

    ListModel { id: soundsModel }

    // ----- header: title | search | colors | sort (a theme can reorder them: <order area="boardHeader">)
    readonly property var headerOrder: ["title", "search", "colors", "sort"]
    // <layout search="center">: the search field leaves the row and sits in the middle of the header
    readonly property bool searchCentered: !!(Window.window && Window.window.themed && Window.window.theme.layout.search === "center")
    Item {
        id: searchCenter
        anchors.horizontalCenter: header.horizontalCenter
        anchors.verticalCenter: header.verticalCenter
        // as wide as fits between the title and the controls on the right (kept centered), within 180..560
        readonly property real leftUsed: boardTitle.visible ? boardTitle.implicitWidth : 0
        readonly property real rightUsed: header.width - sortBox.x
        width: Math.round(Math.max(180, Math.min(560, header.width - 2 * Math.max(leftUsed, rightUsed) - 48)))
        height: 42
    }
    states: State {
        when: root.searchCentered
        ParentChange { target: searchField; parent: searchCenter }
        // small until you click into it (or it has text); then it grows to both sides
        PropertyChanges {
            target: searchField
            y: 0
            width: searchField.activeFocus || searchField.text !== "" ? searchCenter.width : Math.max(180, Math.round(searchCenter.width * 0.6))
            x: Math.round((searchCenter.width - searchField.width) / 2)
        }
    }
    GridLayout {
        id: header
        rows: 1
        columnSpacing: 12
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        readonly property bool themed: !!(Window.window && !Window.window.newLayout)
        anchors.leftMargin: themed ? 24 : 0
        anchors.rightMargin: themed ? 24 : Window.window.pad
        anchors.topMargin: themed ? 20 : Window.window.pad
        height: 46


        EbLabel { 
            id: boardTitle
            visible: !Window.window || Window.window.shown("board.title")
            Layout.column: Window.window && Window.window.orderIndex ? Window.window.orderIndex("boardHeader", "title", root.headerOrder) : root.headerOrder.indexOf("title")
            text: qsTr("Soundboard")
            font.pixelSize: Window.window && !Window.window.newLayout ? 30 : 34
            font.family: Window.window ? Window.window.titleFamily : Qt.application.font.family; font.weight: Window.window ? Window.window.titleWeight : Font.Medium
            elide: Text.ElideRight
            Layout.fillWidth: true
            Layout.minimumWidth: 0
        }

        EbField {
            id: searchField
            visible: !Window.window || Window.window.shown("board.search")
            Layout.column: Window.window && Window.window.orderIndex ? Window.window.orderIndex("boardHeader", "search", root.headerOrder) : root.headerOrder.indexOf("search")
            Layout.fillWidth: false
            Layout.maximumWidth: 320
            Layout.minimumWidth: 110
            // small until you use it: it grows while it has the keyboard focus (or text in it)
            Layout.preferredWidth: activeFocus || text !== "" ? 300 : 170
            Behavior on width { enabled: root.searchCentered; NumberAnimation { duration: Window.window && Window.window.dur ? Window.window.dur(160) : 160; easing.type: Easing.OutCubic } }
            Behavior on Layout.preferredWidth { NumberAnimation { duration: Window.window && Window.window.dur ? Window.window.dur(160) : 160; easing.type: Easing.OutCubic } }
            implicitHeight: 42
            placeholderText: qsTr("Search sounds…")
            clearable: true
            onTextChanged: root.rebuild()
            Keys.onEscapePressed: function (e) { focus = false; root.forceActiveFocus(); e.accepted = true }
        }

        // show / hide sounds by color
        Rectangle {
            id: colorBtn
            scale: Window.window && Window.window.controlScale ? Window.window.controlScale(colorMouse.containsMouse, colorMouse.pressed, width) : 1
            Behavior on scale { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
            // The menu opens from this invisible, never-moving stand-in for the control at its normal size
            // (it undoes the control's own scale), so the control may grow and sink while the menu stays put.
            Item {
                id: colorAnchor
                anchors.fill: parent
                scale: colorBtn.scale > 0 ? 1 / colorBtn.scale : 1
            }
            ThemeSurface { anchors.fill: parent; z: -1; radius: parent.radius; control: true }
            visible: !Window.window || Window.window.shown("board.colors")
            Layout.column: Window.window && Window.window.orderIndex ? Window.window.orderIndex("boardHeader", "colors", root.headerOrder) : root.headerOrder.indexOf("colors")
            Layout.preferredHeight: 42
            Layout.preferredWidth: colorRow.implicitWidth + 28
            radius: Window.window && Window.window.controlRadius ? Window.window.controlRadius(height, 10) : 10
            Shadow { z: -2; lift: 3; opacity: strength * 0.6 }
            Sheen { anchors.fill: parent; radius: parent.radius }
            // same fill as the other buttons
            color: Window.window && Window.window.controlFill ? Window.window.controlFill(colorMouse.pressed ? 2 : colorMouse.containsMouse ? 1 : 0)
                 : (colorMouse.containsMouse ? root.ink(0.13) : root.ink(0.08))
            border.width: colorPopup.opened && root.hiddenCount === 0 ? (Window.window && Window.window.focusEdge ? Window.window.focusEdge(2) : 2) : (Window.window && Window.window.edge ? Window.window.edge(1) : 1)
            border.color: colorPopup.opened && root.hiddenCount === 0 ? palette.highlight
                        : Window.window && Window.window.themeColor ? Window.window.themeColor("controlBorder", root.ink(0.14)) : root.ink(0.14)

            Row {
                id: colorRow
                anchors.centerIn: parent
                spacing: 7
                EbText { 
                    text: qsTr("Colors")
                    color: palette.windowText
                    font.pixelSize: 15
                    anchors.verticalCenter: parent.verticalCenter
                }
                // one filled dot per hidden color (themes that don't use the colored outline)
                Grid {
                    visible: Window.window && !Window.window.borderHiddenColors
                    rows: root.hiddenCount > 1 ? 2 : 1
                    flow: Grid.TopToBottom
                    spacing: 3
                    y: Math.round((parent.height - height) / 2)
                    Repeater {
                        model: root.tileColors
                        Rectangle {
                            required property string modelData
                            visible: !!root.hiddenColors[modelData.toLowerCase()]
                            width: 12; height: 12; radius: 6
                            readonly property string shown: Window.window && Window.window.tileSwatch ? Window.window.tileSwatch(modelData) : modelData
                            color: shown === "" ? root.ink(0.5) : shown
                        }
                    }
                }
                EbText { 
                    text: "▾"
                    color: root.ink(0.6)
                    font.pixelSize: 16
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
            // The hidden colors run around the button's outline, one equal stretch of it for each.
            Canvas {
                id: hiddenRing
                anchors.fill: parent
                visible: root.hiddenCount > 0 && (!Window.window || Window.window.borderHiddenColors)
                // the hidden colors in the menu's order, as drawn colors
                readonly property var hues: {
                    var out = []
                    for (var i = 0; i < root.tileColors.length; i++) {
                        var c = root.tileColors[i]
                        if (!root.hiddenColors[c.toLowerCase()]) continue
                        var shown = Window.window && Window.window.tileSwatch ? Window.window.tileSwatch(c) : c
                        out.push(shown === "" ? String(root.ink(0.5)) : String(shown))
                    }
                    return spread(out)
                }
                onHuesChanged: requestPaint()
                // Puts the colors in an order that keeps similar ones apart (also from the last to the first),
                // since neighbors that look alike read as one stretch of the outline.
                function spread(list) {
                    var n = list.length
                    if (n < 3) return list
                    var rgb = list.map(function (c) { return Qt.color(c) })
                    function dist(a, b) {
                        var rm = (a.r + b.r) / 2 * 255, dr = (a.r - b.r) * 255, dg = (a.g - b.g) * 255, db = (a.b - b.b) * 255
                        return Math.sqrt((2 + rm / 256) * dr * dr + 4 * dg * dg + (2 + (255 - rm) / 256) * db * db)
                    }
                    function cost(o) {
                        var c = 0
                        for (var i = 0; i < n; i++) c += Math.exp(-dist(rgb[o[i]], rgb[o[(i + 1) % n]]) / 60)
                        return c
                    }
                    var seed = 7
                    function rnd(m) { seed = (seed * 1103515245 + 12345) % 2147483648; return seed % m }
                    var best = null, bestCost = 1e9
                    for (var t = 0; t < 24; t++) {
                        var o = []
                        for (var i = 0; i < n; i++) o.push(i)
                        if (t > 0) for (var k = n - 1; k > 0; k--) { var j = rnd(k + 1), x = o[k]; o[k] = o[j]; o[j] = x }
                        var cur = cost(o), improved = true
                        while (improved) {
                            improved = false
                            for (var a = 0; a < n; a++) for (var b = a + 1; b < n; b++) {
                                var y = o[a]; o[a] = o[b]; o[b] = y
                                var cc = cost(o)
                                if (cc < cur - 1e-9) { cur = cc; improved = true } else { y = o[a]; o[a] = o[b]; o[b] = y }
                            }
                        }
                        if (cur < bestCost - 1e-9) { bestCost = cur; best = o.slice() }
                    }
                    return best.map(function (i) { return list[i] })
                }
                onWidthChanged: requestPaint()
                onHeightChanged: requestPaint()
                onPaint: {
                    var ctx = getContext("2d")
                    ctx.reset()
                    var n = hues.length
                    if (n === 0) return
                    var lw = 2
                    var w = width - lw, h = height - lw
                    // the line's middle runs half its width inside the button's edge, so its outer side follows the button's corners
                    var r = Math.max(0, Math.min(colorBtn.radius - lw / 2, Math.min(w, h) / 2))
                    var straightX = w - 2 * r, straightY = h - 2 * r, arc = Math.PI * r / 2
                    var total = 2 * straightX + 2 * straightY + 4 * arc
                    // the point `d` along the outline, starting at the middle of the top edge, clockwise
                    function at(d) {
                        d = ((d % total) + total) % total
                        d += straightX / 2
                        var cx = lw / 2, cy = lw / 2
                        var segs = [straightX - straightX / 2 + straightX / 2, 0]
                        var steps = [
                            { len: straightX, f: function (t) { return [cx + r + t, cy] } },
                            { len: arc, f: function (t) { var a = -Math.PI / 2 + t / r; return [cx + w - r + r * Math.cos(a), cy + r + r * Math.sin(a)] } },
                            { len: straightY, f: function (t) { return [cx + w, cy + r + t] } },
                            { len: arc, f: function (t) { var a = t / r; return [cx + w - r + r * Math.cos(a), cy + h - r + r * Math.sin(a)] } },
                            { len: straightX, f: function (t) { return [cx + w - r - t, cy + h] } },
                            { len: arc, f: function (t) { var a = Math.PI / 2 + t / r; return [cx + r + r * Math.cos(a), cy + h - r + r * Math.sin(a)] } },
                            { len: straightY, f: function (t) { return [cx, cy + h - r - t] } },
                            { len: arc, f: function (t) { var a = Math.PI + t / r; return [cx + r + r * Math.cos(a), cy + r + r * Math.sin(a)] } }
                        ]
                        d = d % total
                        for (var i = 0; i < steps.length; i++) {
                            if (d <= steps[i].len) return steps[i].f(d)
                            d -= steps[i].len
                        }
                        return steps[0].f(0)
                    }
                    ctx.lineWidth = lw
                    ctx.lineCap = "butt"
                    ctx.lineJoin = "round"
                    // each hidden color gets an equal, plain stretch of the outline: no blending, so only colors that
                    // are really hidden show
                    if (n === 1) {
                        ctx.strokeStyle = hues[0]
                        ctx.beginPath()
                        var p0 = at(0)
                        ctx.moveTo(p0[0], p0[1])
                        for (var d = 1.5; d < total; d += 1.5) { var q = at(d); ctx.lineTo(q[0], q[1]) }
                        ctx.closePath()
                        ctx.stroke()
                        return
                    }
                    for (var k = 0; k < n; k++) {
                        var from = total * k / n, to = total * (k + 1) / n
                        ctx.strokeStyle = hues[k]
                        ctx.beginPath()
                        var s0 = at(from)
                        ctx.moveTo(s0[0], s0[1])
                        for (var e = from + 1.5; e < to; e += 1.5) { var t = at(e); ctx.lineTo(t[0], t[1]) }
                        var s1 = at(to)
                        ctx.lineTo(s1[0], s1[1])
                        ctx.stroke()
                    }
                }
            }
            ToolTip.visible: colorMouse.containsMouse && !colorPopup.opened
            ToolTip.delay: 500
            ToolTip.text: root.hiddenCount > 0 ? qsTr("Hide specific colors (%1 hidden)").arg(root.hiddenCount) : qsTr("Hide specific colors")
            MouseArea {
                id: colorMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: { if (colorPopup.opened) colorPopup.close(); else { sortBox.popup.close(); colorPopup.open() } }
            }

            LiquidPopup {
                id: colorPopup
                animated: root.menuAnim
                parent: colorAnchor
                y: colorBtn.height + 6
                x: 0
                width: 160
                padding: 4
                // pressing the button itself must not count as "outside", so its click can close the menu
                focus: true
                closePolicy: Popup.CloseOnEscape | Popup.CloseOnReleaseOutsideParent
                // the same background as the Sort menu
                background: EbPopupBackground { kind: "menu"; maxRadius: 20 }
                // only one of the two menus is ever open
                onAboutToShow: sortBox.popup.close()
                contentItem: ColumnLayout {
                    spacing: 6
                    Item {
                        Layout.fillWidth: true
                        Layout.rightMargin: -colorPopup.padding      // the scroll bar sits against the menu's edge
                        Layout.preferredHeight: 4.5 * 28
                        ListView {
                            id: colorList
                            anchors.fill: parent
                            clip: true
                            interactive: false
                            boundsBehavior: Flickable.StopAtBounds
                            model: root.tileColors
                            ScrollBar.vertical: EbScrollBar { expandOnScroll: false; rightPadding: 1; topPadding: 6; bottomPadding: 6 }
                            delegate: Rectangle {
                                id: row
                                required property int index
                                required property string modelData
                                readonly property bool shown: !root.hiddenColors[modelData.toLowerCase()]
                                width: colorList.width - 8
                                height: 28
                                radius: 7
                                color: rowMouse.containsMouse ? root.ink(0.10) : "transparent"
                                Rectangle {
                                    x: 5; y: Math.round((parent.height - height) / 2)
                                    width: 16; height: 16; radius: 8
                                    readonly property string shown: Window.window && Window.window.tileSwatch ? Window.window.tileSwatch(row.modelData) : row.modelData
                                    color: shown === "" ? root.ink(0.12) : shown
                                    border.width: 1; border.color: root.ink(0.25)
                                    opacity: row.shown ? 1 : 0.35
                                }
                                EbText { 
                                    x: 28; anchors.verticalCenter: parent.verticalCenter
                                    text: root.colorNames[row.index] || row.modelData
                                    color: palette.windowText
                                    font.pixelSize: 13
                                    opacity: row.shown ? 1 : 0.45
                                }
                                EbText { 
                                    anchors.right: parent.right; anchors.rightMargin: 8
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: row.shown ? "✓" : ""
                                    color: Window.window && Window.window.surfaceOn ? palette.windowText : palette.highlight   // (a glass theme's accent is white)
                                    font.pixelSize: 14
                                }
                                MouseArea {
                                    id: rowMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.toggleColor(row.modelData)
                                }
                            }
                        }
                        EbWheel { anchors.fill: parent; flick: colorList; rowHeight: 28; rowsPerNotch: 1 }
                    }
                    // stays at the bottom while the list scrolls
                    EbButton {
                        Layout.fillWidth: true
                        implicitHeight: 32
                        text: root.hiddenCount > 0 ? qsTr("Show all") : qsTr("Hide all")
                        onClicked: root.hiddenCount > 0 ? root.showAllColors() : root.hideAllColors()
                    }
                }
            }
        }

        // the sort menu: the direction on top (a switch), then the orders
        Rectangle {
            id: sortBox
            property int currentIndex: 0
            readonly property var popup: sortPopup
            readonly property bool sorted: root.sortKeys[currentIndex] !== "manual"
            scale: Window.window && Window.window.controlScale ? Window.window.controlScale(sortMouse.containsMouse, sortMouse.pressed, width) : 1
            Behavior on scale { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
            Item {
                id: sortAnchor
                anchors.fill: parent
                scale: sortBox.scale > 0 ? 1 / sortBox.scale : 1
            }
            ThemeSurface { anchors.fill: parent; z: -1; radius: parent.radius; control: true }
            visible: !Window.window || Window.window.shown("board.sort")
            Layout.column: Window.window && Window.window.orderIndex ? Window.window.orderIndex("boardHeader", "sort", root.headerOrder) : root.headerOrder.indexOf("sort")
            Layout.preferredHeight: 42
            Layout.preferredWidth: root.sortWidth
            radius: Window.window && Window.window.controlRadius ? Window.window.controlRadius(height, 10) : 10
            Shadow { z: -2; lift: 3; opacity: strength * 0.6 }
            Sheen { anchors.fill: parent; radius: parent.radius }
            color: Window.window && Window.window.controlFill ? Window.window.controlFill(sortMouse.pressed ? 2 : sortMouse.containsMouse ? 1 : 0)
                 : (sortMouse.containsMouse ? root.ink(0.13) : root.ink(0.08))
            border.width: sortPopup.opened ? (Window.window && Window.window.focusEdge ? Window.window.focusEdge(2) : 2) : (Window.window && Window.window.edge ? Window.window.edge(1) : 1)
            border.color: sortPopup.opened ? palette.highlight
                        : Window.window && Window.window.themeColor ? Window.window.themeColor("controlBorder", root.ink(0.14)) : root.ink(0.14)
            EbText {
                anchors.left: parent.left
                anchors.leftMargin: 14
                anchors.right: sortArrow.left
                anchors.rightMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("Sort: %1").arg(root.sortLabels[sortBox.currentIndex]) + (sortBox.sorted ? (root.reverseOn ? " ↓" : " ↑") : "")
                color: palette.windowText
                font.pixelSize: 15
                elide: Text.ElideRight
            }
            EbText {
                id: sortArrow
                anchors.right: parent.right
                anchors.rightMargin: 14
                anchors.verticalCenter: parent.verticalCenter
                text: "▾"
                color: root.ink(0.6)
                font.pixelSize: 16
            }
            ToolTip.visible: sortMouse.containsMouse && !sortPopup.opened
            ToolTip.delay: 500
            ToolTip.text: qsTr("Sort the board")
            MouseArea {
                id: sortMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: { if (sortPopup.opened) sortPopup.close(); else { colorPopup.close(); sortPopup.open() } }
            }

            LiquidPopup {
                id: sortPopup
                animated: root.menuAnim
                parent: sortAnchor
                y: sortBox.height + 6
                x: sortBox.width - width
                width: 176
                padding: 6
                focus: true
                closePolicy: Popup.CloseOnEscape | Popup.CloseOnReleaseOutsideParent
                background: EbPopupBackground { kind: "menu"; maxRadius: 20 }
                // only one of the two menus is ever open
                onAboutToShow: colorPopup.close()
                contentItem: ColumnLayout {
                    spacing: 4
                    // the direction
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 34
                        radius: 7
                        opacity: sortBox.sorted ? 1 : 0.4
                        color: revMouse.containsMouse && sortBox.sorted ? root.ink(0.10) : "transparent"
                        EbText {
                            id: revLabel
                            x: 10; anchors.verticalCenter: parent.verticalCenter
                            text: qsTr("Reverse order")
                            color: palette.windowText
                            font.pixelSize: 14
                        }
                        EbSwitch {
                            id: revSwitch
                            width: 44          // just the switch itself (no label beside it)
                            x: revLabel.x + revLabel.width + 12
                            anchors.verticalCenter: parent.verticalCenter
                            enabled: sortBox.sorted
                            checked: root.reverseOn
                            onToggled: { root.reverseOn = checked; root.applySort() }
                        }
                        MouseArea {
                            id: revMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            z: -1
                            enabled: sortBox.sorted
                            onClicked: { root.reverseOn = !root.reverseOn; root.applySort() }
                        }
                    }
                    // a divider that stops short of the menu's sides
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.leftMargin: 12
                        Layout.rightMargin: 12
                        Layout.preferredHeight: 1
                        color: root.ink(0.14)
                    }
                    Repeater {
                        model: [qsTr("Manually"), qsTr("Alphabetically"), qsTr("By ID"), qsTr("By Sound Length"), qsTr("By Color"), qsTr("By Date Added")]
                        Rectangle {
                            id: srow
                            required property int index
                            required property string modelData
                            Layout.fillWidth: true
                            Layout.preferredHeight: 30
                            radius: 7
                            color: smouse.containsMouse ? root.ink(0.10) : "transparent"
                            EbText {
                                x: 10; anchors.verticalCenter: parent.verticalCenter
                                text: srow.modelData
                                color: palette.windowText
                                font.pixelSize: 14
                            }
                            EbText {
                                anchors.right: parent.right; anchors.rightMargin: 10
                                anchors.verticalCenter: parent.verticalCenter
                                text: srow.index === sortBox.currentIndex ? "✓" : ""
                                color: Window.window && Window.window.surfaceOn ? palette.windowText : palette.highlight
                                font.pixelSize: 14
                            }
                            MouseArea {
                                id: smouse
                                anchors.fill: parent
                                hoverEnabled: true
                                onClicked: { sortBox.currentIndex = srow.index; root.applySort() }
                            }
                        }
                    }
                }
            }
        }
    }

    // ----- right-click menu of a tile: Edit, Rename, Delete, Cancel
    property var menuSound: null
    function openTileMenu(sound, x, y) {
        menuSound = sound
        tileMenu.x = Math.max(4, Math.min(x, root.width - tileMenu.width - 4))
        tileMenu.y = Math.max(4, Math.min(y, root.height - tileMenu.implicitHeight - 4))
        tileMenu.open()
    }
    function renameSound(sound, name) {
        name = name.trim()
        if (name === "" || name === sound.name) return
        // everything else stays as it is (an empty hotkey or color would clear them)
        var err = backend.updateSound(sound.id, name, sound.path, "", false, sound.volume, sound["loop"],
                                      sound.hotkey || "", sound.color || "")
        if (err !== "") root.addFailed(err)
    }
    // like the Colors and Sort menus: the theme's menu look, and a liquid drop opening (<controls menuAnimation>)
    LiquidPopup {
        id: tileMenu
        animated: root.menuAnim
        parent: root
        width: 150
        padding: 5
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        background: EbPopupBackground { kind: "menu"; maxRadius: 16 }
        component MenuEntry: Rectangle {
            id: entry
            property alias text: lbl.text
            property bool danger: false
            signal triggered()
            Layout.fillWidth: true
            implicitHeight: 28
            radius: 6
            color: entryMouse.containsMouse ? (entry.danger ? Qt.rgba(0.9, 0.28, 0.3, 0.22) : root.ink(0.12)) : "transparent"
            EbText { 
                id: lbl
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.leftMargin: 9
                font.pixelSize: 14
                color: entry.danger ? "#e5484d" : palette.windowText
            }
            MouseArea {
                id: entryMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: { tileMenu.close(); entry.triggered() }
            }
        }
        contentItem: ColumnLayout {
            spacing: 1
            MenuEntry { text: qsTr("Edit"); onTriggered: if (root.menuSound) root.editRequested(root.menuSound) }
            MenuEntry { text: qsTr("Rename"); onTriggered: if (root.menuSound) renamePopup.openFor(root.menuSound) }
            MenuEntry { text: qsTr("Delete"); danger: true; onTriggered: if (root.menuSound) root.deleteRequested([root.menuSound.id]) }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; Layout.topMargin: 2; Layout.bottomMargin: 2; color: root.ink(0.12) }
            MenuEntry { text: qsTr("Cancel") }
        }
    }

    // ----- "Rename": a small box with the name selected
    Popup {
        id: renamePopup
        property var sound: null
        function openFor(s) {
            sound = s
            renameField.text = s.name
            open()
            renameField.forceActiveFocus()
            renameField.selectAll()
        }
        function apply() {
            if (sound) root.renameSound(sound, renameField.text)
            close()
        }
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        focus: true
        width: 360
        padding: 20
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, 0.5) }
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 120 } }
        background: EbPopupBackground { kind: "dialog" }
        contentItem: ColumnLayout {
            spacing: 14
            EbLabel { text: qsTr("Rename sound"); font.pixelSize: 20; font.weight: Font.DemiBold }
            EbField {
                id: renameField
                Layout.fillWidth: true
                onAccepted: renamePopup.apply()
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Item { Layout.fillWidth: true }
                EbButton { text: qsTr("Cancel"); onClicked: renamePopup.close() }
                EbButton { text: qsTr("Rename"); accent: true; enabled: renameField.text.trim() !== ""; onClicked: renamePopup.apply() }
            }
        }
    }

    // ----- drop audio files anywhere on the board to add them (no picture)
    function isAudioFile(p) { return /\.(mp3|wav|flac|ogg|oga|opus|m4a|aac|aif|aiff|caf)$/i.test(p) }
    property int dropCount: 0
    DropArea {
        id: fileDrop
        anchors.fill: gridBg
        onEntered: function (drag) {
            var n = 0
            if (drag.hasUrls)
                for (var i = 0; i < drag.urls.length; i++)
                    if (root.isAudioFile(root.backend.urlToPath(drag.urls[i].toString()))) n++
            root.dropCount = n
            drag.accepted = n > 0
        }
        onDropped: function (drop) {
            if (!drop.hasUrls) return
            var added = 0, failed = ""
            for (var i = 0; i < drop.urls.length; i++) {
                var f = root.backend.urlToPath(drop.urls[i].toString())
                if (!root.isAudioFile(f)) continue
                var name = f.replace(/^.*[\\\/]/, "").replace(/\.[^.]+$/, "")
                var err = root.backend.addSound(name, f, "", 1.0, false, "", "")
                if (err === "") added++; else failed = err
            }
            if (added > 0) root.filesAdded(added)
            if (failed !== "") root.addFailed(failed)
        }
    }

    // ----- board
    EbWheel { anchors.fill: gridBg; flick: grid; rowHeight: grid.cellHeight }

    // the board is a little brighter than the window around it
    // where the tile box ends on the right (page coordinates): the sound flyout lines up with it
    readonly property real gridRight: gridBg.x + gridBg.width
    readonly property real gridTop: gridBg.y
    readonly property real gridHeight: gridBg.height
    readonly property color boardBase: Window.window && Window.window.themed ? Qt.darker(palette.window, 1.12)
        : Window.window && Window.window.isDark ? Qt.lighter(palette.window, 1.4) : Qt.lighter(palette.window, 1.04)
    Rectangle {
        id: gridBg
        anchors.top: header.bottom
        anchors.topMargin: Window.window && !Window.window.newLayout ? 14 : Window.window.pad
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        // the new look: the content area already starts one gap right of the sidebar, and the window edge is one gap away
        anchors.leftMargin: Window.window && !Window.window.newLayout ? 14 : 0
        anchors.rightMargin: Window.window && !Window.window.newLayout ? (root.scrollable ? 22 : 14) : Window.window.pad
        anchors.bottomMargin: Window.window && !Window.window.newLayout ? 6 : 0
        radius: Window.window && Window.window.themed && Window.window.theme.layout.radius >= 0 ? Window.window.theme.layout.radius : 16
        // a theme's "board" color; picture behind the app: a dark layer over it; picture only here: drawn inside this box
        color: Window.window && Window.window.themed && Window.window.theme.colors.board ? Window.window.theme.colors.board
             : Window.window && Window.window.wallpaperBehind ? Qt.rgba(0, 0, 0, 0.45)
             : (Window.window && Window.window.tintOn) ? Window.window.tinted(root.boardBase, 0.22) : root.boardBase
        border.width: Window.window && Window.window.newLayout ? 0 : (Window.window && Window.window.edge ? Window.window.edge(1) : 1)     // (none in the new look)
        border.color: Window.window && Window.window.themeColor ? Window.window.themeColor("border", Window.window.themed ? root.ink(0.06) : root.ink(0.12)) : root.ink(0.12)
        ThemeSurface { anchors.fill: parent; z: -1; radius: gridBg.radius }
        Shadow { z: -2 }
        Wallpaper {
            anchors.fill: parent
            anchors.margins: 1                   // inside the border
            radius: gridBg.radius - 1
            visible: Window.window ? Window.window.wallpaperBoard : false
            settings: Window.window ? Window.window.wallpaper : ({ url: "", blur: 0, opacity: 1, brightness: 1 })
        }
        // theme elements inside the box, behind the sounds
        Item {
            anchors.fill: parent
            anchors.margins: 1
            clip: true
            Repeater {
                model: Window.window && Window.window.themeElements ? Window.window.themeElements("boardBackground") : []
                // only while the Soundboard is the page on screen
                ThemeSlot { required property string modelData; anchors.fill: parent; active: root.visible && (!Window.window || Window.window.animate); source: modelData }
            }
        }
    }

    // The tiles. The clipping is done by this box-sized item, not by the grid, so the tiles' shadows are
    // only cut at the box's edges and the grid itself can sit anywhere inside it.
    Item {
        id: gridClip
        anchors.fill: gridBg
        clip: true
        // the tiles follow the box's rounded corners instead of being cut off square
        layer.enabled: true
        layer.effect: MultiEffect {
            maskEnabled: true
            maskSource: gridMask
            maskThresholdMin: 0.5
            maskSpreadAtMin: 0.5
        }
    }
    Item {
        id: gridMask
        anchors.fill: gridBg
        visible: false
        layer.enabled: true
        Rectangle { anchors.fill: parent; radius: gridBg.radius; color: "black" }
    }
    GridView {
        id: grid
        parent: gridClip
        // <tiles align="center">: the columns are centered in the box; otherwise they start on the left
        readonly property bool centered: !Window.window || !Window.window.themed || Window.window.theme.tiles.align === "center"
        readonly property int columns: root.plainLook ? root.fitCols : Math.max(1, Math.floor((centered ? gridClip.width : gridClip.width - 8) / cellWidth))
        x: root.plainLook ? root.cellEdge
           : centered ? Math.max(0, Math.floor((gridClip.width - columns * cellWidth) / 2)) : 8
        // centered columns glide to their new place (e.g. while the key editor slides open) instead of
        // jumping; not while the board comes back into view (a theme was changed on another page)
        Behavior on x { enabled: grid.centered && !root.plainLook && root.settled; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        y: root.cellEdge
        width: centered ? columns * cellWidth : gridClip.width - 8
        height: gridClip.height - root.cellEdge
        clip: false
        cellWidth: root.tileW + root.hGap
        cellHeight: root.tileH + root.cellGap
        model: visualModel
        boundsBehavior: Flickable.StopAtBounds
        boundsMovement: Flickable.StopAtBounds
        rebound: Transition { NumberAnimation { properties: "x,y"; duration: 0 } }
        flickDeceleration: 4000
        maximumFlickVelocity: 2500
        bottomMargin: root.cellEdge + (root.selCount > 0 ? 70 : 0)
        interactive: false          // no click-and-drag scrolling; wheel + scroll bar only
        // keep every tile alive: a tile that scrolls or reflows out of view and back would load its picture
        // again, which shows as a flash
        cacheBuffer: 100000
    }

    EbLabel { 
        anchors.centerIn: gridClip
        anchors.verticalCenterOffset: 60
        visible: searchField.text.trim() !== "" && soundsModel.count <= 1
        text: qsTr("No sounds match “%1”").arg(searchField.text.trim())
        opacity: 0.55
        font.pixelSize: 16
    }

    // ----- bulk actions (visible while something is selected)
    Rectangle {
        id: bulkBar
        visible: root.selCount > 0
        onVisibleChanged: if (!visible) bulkColorPopup.close()
        anchors.horizontalCenter: gridBg.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 12
        width: bulkRow.implicitWidth + 28
        height: 50
        radius: Window.window && Window.window.controlRadius ? Math.min(Window.window.controlRadius(50, 14), 25) : 14
        color: Window.window && Window.window.themeColor ? Window.window.themeColor("menu", palette.toolTipBase) : palette.toolTipBase
        border.width: Window.window && Window.window.edge ? Window.window.edge(1) : 1
        border.color: palette.mid
        ThemeSurface { anchors.fill: parent; z: -1; radius: parent.radius }
        Shadow { z: -2 }
        RowLayout {
            id: bulkRow
            anchors.centerIn: parent
            spacing: 8
            EbLabel { 
                text: qsTr("%1 selected").arg(root.selCount)
                color: palette.toolTipText
                Layout.rightMargin: 6
            }
            EbButton { text: qsTr("Select all"); onClicked: root.selectAll() }
            EbButton { text: qsTr("Clear"); onClicked: root.clearSelection() }
            EbButton {
                id: bulkColorBtn
                // like the editor's color choice, which a theme can leave out
                visible: !Window.window || Window.window.shown("editor.color")
                text: qsTr("Color") + "  \u25B4"
                onClicked: bulkColorPopup.opened ? bulkColorPopup.close() : bulkColorPopup.open()

                LiquidPopup {
                    id: bulkColorPopup
                    animated: root.menuAnim
                    parent: bulkColorBtn
                    y: -implicitHeight - 10                    // the bar is at the bottom: open upward
                    x: Math.round((bulkColorBtn.width - width) / 2)
                    width: 160
                    padding: 6
                    margins: 4
                    focus: true
                    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
                    background: EbPopupBackground { kind: "menu"; maxRadius: 20 }
                    contentItem: ColumnLayout {
                        spacing: 0
                        Repeater {
                            model: root.tileColors
                            Rectangle {
                                id: pick
                                required property int index
                                required property string modelData
                                Layout.fillWidth: true
                                implicitHeight: 28
                                radius: 7
                                color: pickMouse.containsMouse ? root.ink(0.10) : "transparent"
                                Accessible.role: Accessible.MenuItem
                                Accessible.name: root.colorNames[index] || modelData
                                Accessible.onPressAction: root.colorSelection(modelData)
                                Rectangle {
                                    x: 5; y: Math.round((parent.height - height) / 2)
                                    width: 16; height: 16; radius: 8
                                    readonly property string shown: Window.window && Window.window.tileSwatch ? Window.window.tileSwatch(pick.modelData) : pick.modelData
                                    color: shown === "" ? root.ink(0.12) : shown
                                    border.width: 1; border.color: root.ink(0.25)
                                }
                                EbText { 
                                    x: 28; anchors.verticalCenter: parent.verticalCenter
                                    text: root.colorNames[pick.index] || pick.modelData
                                    color: palette.windowText
                                    font.pixelSize: 13
                                }
                                EbText { 
                                    anchors.right: parent.right; anchors.rightMargin: 8
                                    anchors.verticalCenter: parent.verticalCenter
                                    visible: bulkColorPopup.visible && root.sounds && root.selCount > 0 && root.selectionColor() === pick.modelData.toLowerCase()
                                    text: "\u2713"
                                    color: palette.highlight
                                    font.pixelSize: 14
                                }
                                MouseArea {
                                    id: pickMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: { root.colorSelection(pick.modelData); bulkColorPopup.close() }
                                }
                            }
                        }
                    }
                }
            }
            EbButton { text: qsTr("Delete"); danger: true; onClicked: root.deleteRequested(root.selectedIds()) }
        }
    }

    DelegateModel {
        id: visualModel
        model: soundsModel

        delegate: DropArea {
            id: dropArea
            width: grid.cellWidth
            height: grid.cellHeight
            property int visualIndex: DelegateModel.itemsIndex

            onEntered: function (drag) {
                // files dragged in from outside are handled by the board-wide drop area
                if (!drag.source || drag.hasUrls) { drag.accepted = false; return }
                var from = drag.source.visualIndex
                var to = dropArea.visualIndex
                if (to < 1 || from < 1 || from === to) return   // "+" tile stays first
                visualModel.items.move(from, to)
            }

            // "+" tile
            Rectangle {
                id: add
                visible: model.kind === "add"
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.verticalCenter: parent.verticalCenter
                width: root.tileW
                height: root.tileH
                radius: Window.window && Window.window.themed && Window.window.theme.tiles.radius >= 0 ? Window.window.theme.tiles.radius : 12
                ThemeSurface { anchors.fill: parent; z: -1; radius: parent.radius; tile: true }
                Shadow { z: -2 }
                Sheen { anchors.fill: parent; radius: parent.radius }
                color: addArea.containsMouse ? root.ink(0.13) : root.ink(0.07)
                readonly property bool dashed: !Window.window || Window.window.dashedAdd
                border.width: dashed ? 0 : (Window.window && Window.window.edge ? Window.window.edge(1) : 1)
                border.color: addArea.containsMouse ? palette.highlight : root.ink(0.18)
                // a thick dashed outline (a Rectangle can't be dashed)
                Shape {
                    id: dash
                    // the dashes are fitted to the outline's length, so they are all the same and the last one
                    // meets the first without a short or long one
                    readonly property real sw: 2.5
                    readonly property real r: Math.max(0, add.radius - sw / 2)
                    readonly property real perimeter: 2 * (width - sw + height - sw) - 8 * r + 2 * Math.PI * r
                    readonly property real period: perimeter / Math.max(1, Math.round(perimeter / 17.5))   // pixels per dash + gap
                    visible: add.dashed
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath {
                        fillColor: "transparent"
                        strokeWidth: dash.sw
                        strokeColor: addArea.containsMouse ? palette.highlight : root.ink(0.35)
                        strokeStyle: ShapePath.DashLine
                        dashPattern: [dash.period * 4 / 7 / dash.sw, dash.period * 3 / 7 / dash.sw]
                        capStyle: ShapePath.FlatCap
                        PathRectangle {
                            x: 1.25; y: 1.25
                            width: dash.width - 2.5; height: dash.height - 2.5
                            radius: Math.max(0, add.radius - 1.25)
                        }
                    }
                }
                Behavior on color { ColorAnimation { duration: 100 } }

                Column {
                    anchors.centerIn: parent
                    spacing: 6
                    EbText { 
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "+"
                        font.pixelSize: 80
                        font.weight: Font.Thin
                        color: palette.windowText
                        opacity: 0.8
                    }
                    EbText { 
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: qsTr("Add sound")
                        font.pixelSize: 15
                        color: palette.windowText
                        opacity: 0.6
                    }
                }
                MouseArea {
                    id: addArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.addRequested()
                }
            }

            SoundTile {
                id: tile
                boardColor: gridBg.color
                visible: model.kind === "sound"
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.verticalCenter: parent.verticalCenter
                width: root.tileW
                height: root.tileH

                sid: model.sid
                name: model.sname
                image: model.image
                hotkey: model.hotkey
                showId: root.showIds && (!root.themeTiles || root.themeTiles.ids)
                color: model.tcolor
                looping: model.looping
                selected: !!root.selected[model.sid]
                selectionActive: root.selCount > 0
                isPlaying: root.playing.indexOf(model.sid) >= 0
                progress: root.progressMap[model.sid] || 0
                level: root.levelMap[model.sid] || 0
                draggable: root.canReorder && model.kind === "sound"
                dragParent: root

                onSelectRequested: function (mods) { root.tileClicked(model.sid, mods) }
                onEditRequested: root.editRequested(soundData())
                onMenuRequested: function (x, y) {
                    var p = tile.mapToItem(root, x, y)
                    root.openTileMenu(soundData(), p.x, p.y)
                }
                function soundData() {
                    return {
                        id: model.sid, name: model.sname, path: model.path, image: model.image,
                        volume: model.volume, "loop": model.looping, hotkey: model.hotkey,
                        color: model.tcolor
                    }
                }
                onDropped: {
                    // visualIndex counts the "+" tile, the saved order does not
                    if (dropArea.visualIndex >= 1)
                        root.backend.moveSound(model.sid, dropArea.visualIndex - 1)
                }
            }

            Binding { target: tile; property: "visualIndex"; value: dropArea.visualIndex }
        }
    }

    // highlight while audio files are dragged over the board
    Rectangle {
        anchors.fill: gridBg
        radius: gridBg.radius
        visible: fileDrop.containsDrag
        z: 20
        color: Qt.rgba(palette.highlight.r, palette.highlight.g, palette.highlight.b, 0.18)
        border.width: 3
        border.color: palette.highlight
        EbText { 
            anchors.centerIn: parent
            text: root.dropCount === 1 ? qsTr("Drop to import 1 sound") : qsTr("Drop to import %1 sounds").arg(root.dropCount)
            color: palette.windowText
            font.pixelSize: 20
        }
    }
}
