import QtQuick
import QtQuick.Controls
import EasyBoard

// One sound on the board: square picture with margin, name + progress bar underneath.
// Click = play / stop. Right-click or the pencil = edit. Drag = rearrange (when allowed).
Item {
    id: tile

    property string sid: ""
    property bool showId: true
    property string name: ""
    property string image: ""
    property string hotkey: ""
    property string color: ""
    property bool looping: false
    property bool isPlaying: false
    property real progress: 0
    property real level: 0              // how loud it plays right now (0..1), for a theme's playingBadge
    property bool draggable: true
    property Item dragParent: null
    property int visualIndex: 0
    property bool moved: false
    property bool selected: false
    property bool selectionActive: false   // some tile on the board is selected

    // a tile that grows under the mouse stays on top of its neighbors
    z: hover.hovered ? 2 : 0
    signal playRequested()
    signal selectRequested(int modifiers)
    signal editRequested()
    signal menuRequested(real x, real y)   // right-click, at this point of the tile
    signal dropped()

    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    readonly property bool hasColor: color !== ""
    // colors (and the theme's tile settings) come from the window: a theme may restyle each tile color
    readonly property var style: Window.window && Window.window.tileStyle ? Window.window.tileStyle(color)
        : { primary: hasColor ? color : ink(0.08), secondary: hasColor ? Qt.rgba(0, 0, 0, 0.16) : ink(0.07),
            text: hasColor ? "#ffffff" : palette.windowText, progress: hasColor ? "#ffffff" : palette.highlight }
    readonly property var themeTiles: Window.window && Window.window.themed ? Window.window.theme.tiles : null
    // the new look: the picture covers the top and sides and fades out; a theme gets the square one with a margin
    // whether tiles have a picture area at all (a theme can switch it off). Not the item's own `visible`: that is
    // false while the whole page is hidden, which made the tiles switch layout for a moment when it came back.
    readonly property bool pageLive: !!(Window.window && Window.window.visible && Window.window.page === "board")
    readonly property string gifMode: themeTiles && themeTiles.gifs ? themeTiles.gifs : "playing"
    readonly property bool picturesOn: !themeTiles || themeTiles.pictures
    property color boardColor: "transparent"     // the color behind the tiles (the board box)
    readonly property bool cover: Window.window && Window.window.coverPictures !== undefined ? Window.window.coverPictures : true
    // a tile that looks like one without a color (also in a theme where every tile does): with a theme's default tile
    // color, the cover fades from that color; otherwise from gray
    readonly property bool plainLook: !hasColor || !!(themeTiles && themeTiles.uniform)
    readonly property bool themedPlain: plainLook && !!(themeTiles && themeTiles.colors && themeTiles.colors["default"] && themeTiles.colors["default"].primary)
    readonly property bool isDarkLook: Window.window ? Window.window.isDark : true
    readonly property color cardColor: style.primary
    readonly property color textColor: style.text

    Drag.active: area.drag.active
    Drag.source: tile
    Drag.hotSpot.x: width / 2
    Drag.hotSpot.y: height / 2
    Drag.onActiveChanged: if (Drag.active) moved = true

    states: State {
        when: tile.Drag.active
        ParentChange { target: tile; parent: tile.dragParent }
        AnchorChanges {
            target: tile
            anchors.horizontalCenter: undefined
            anchors.verticalCenter: undefined
        }
    }

    Rectangle {
        id: card
        anchors.fill: parent
        radius: tile.themeTiles && tile.themeTiles.radius >= 0 ? tile.themeTiles.radius : 12
        color: tile.cover && tile.picturesOn ? "transparent" : tile.cardColor
        border.width: tile.cover ? 0 : (tile.isPlaying || tile.selected) ? (Window.window && Window.window.focusEdge ? Window.window.focusEdge(3) : 3) : (Window.window && Window.window.edge ? Window.window.edge(1) : 1)
        border.color: tile.selected ? palette.highlight : (tile.isPlaying ? palette.highlight : (tile.style.border || tile.ink(0.14)))
        // a theme can make tiles grow a little under the mouse (<tiles hoverScale="1.04">)
        readonly property real hoverScale: tile.themeTiles ? tile.themeTiles.hoverScale : 1
        scale: (area.pressedButtons & Qt.LeftButton) && !tile.Drag.active ? 0.97
             : tile.Drag.active ? 1.04
             : (hover.hovered && hoverScale > 1 ? hoverScale : 1)
        opacity: tile.Drag.active ? 0.92 : 1
        Behavior on scale { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
        Behavior on color { enabled: !tile.cover; ColorAnimation { duration: 120 } }
        // the outline of the new look is drawn over the picture
        Rectangle {
            visible: tile.cover
            z: 10
            anchors.fill: parent
            radius: card.radius
            color: "transparent"
            border.width: (tile.isPlaying || tile.selected) ? 3 : 1
            border.color: tile.selected ? palette.highlight : (tile.isPlaying ? palette.highlight : (tile.themedPlain && tile.style.border ? tile.style.border : Qt.rgba(1, 1, 1, 0.16)))
        }
        // raised look (<depth shadow sheen>), and the theme's surface under the tile (<tiles surface="true">)
        ThemeSurface { anchors.fill: parent; z: -1; radius: card.radius; tile: true }
        Shadow { z: -2 }
        // tiles get a lighter sheen than controls: see-through, not white cards
        Sheen { anchors.fill: parent; radius: card.radius; amount: 0.5 }

            // The picture covers the top and the sides of the tile and fades out towards the name (a theme can leave it out: <tiles pictures="false">)
        Rectangle {
            id: pic
            visible: !tile.themeTiles || tile.themeTiles.pictures
            x: tile.cover ? 1 : 12
            y: tile.cover ? 1 : 12
            width: tile.cover ? card.width - 2 : card.width - 24
            height: visible ? (tile.cover ? card.height - 2 : width) : 0
            radius: tile.cover ? card.radius - 1 : Math.max(0, card.radius - 6)
            // the colored backdrop of a sound without a picture (fades like a picture does in the new look)
            color: "transparent"
            gradient: tile.cover ? null : insetBackdrop
            Gradient {
                id: insetBackdrop
                GradientStop { position: 0; color: tile.style.secondary }
                GradientStop { position: 1; color: tile.style.secondary }
            }

            RoundedImage {
                id: rimg
                // the new look: the picture stops above the name, and fades out before it ends
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: tile.cover ? parent.height - 52 : parent.height
                roundBottom: !tile.cover
                radius: pic.radius
                // the new look draws its pictures without effects (see RoundedImage)
                cutColor: (Window.window && (Window.window.surfaceOn || Window.window.wallpaperBehind || Window.window.wallpaperBoard)) ? "transparent"
                          : tile.cover ? tile.boardColor : (tile.cardColor.a >= 1 ? tile.cardColor : "transparent")
                fadeColor: coverBackdrop.colorAt((parent.height - 52) / parent.height)     // the backdrop where the picture ends
                fadeFrom: tile.cover ? 0.5 : 1
                // a GIF plays while the sound plays (<tiles gifs="playing|always|hover|never">)
                // (never while the window is closed to the tray or another page is open: nothing to see, so nothing to spend)
                animate: tile.pageLive && (tile.gifMode === "always" ? true
                       : tile.gifMode === "hover" ? hover.hovered
                       : tile.gifMode === "never" ? false : tile.isPlaying)
                source: tile.image !== ""
                        ? "file://" + (tile.image.charAt(0) === "/" ? tile.image : "/" + tile.image)
                        : ""
            }
            // a theme's frame for the picture (<replace part="pictureFrame">): it gets the picture as `source`, and
            // draws it itself
            readonly property string framePart: Window.window && Window.window.part ? Window.window.part("pictureFrame") : ""
            readonly property bool framed: !tile.cover && rimg.ready && framePart !== "" && !(Window.window && Window.window.sandboxedParts)
            Loader {
                id: frameLoader
                anchors.fill: parent
                active: pic.framed
                source: pic.framed ? pic.framePart : ""
                Binding { target: frameLoader.item; property: "source"; value: rimg; when: frameLoader.status === Loader.Ready }
                Binding { target: frameLoader.item; property: "radius"; value: pic.radius; when: frameLoader.status === Loader.Ready }
            }
            // the glyph of a sound without a picture: the theme's text glyph or picture, else ♪
            readonly property real glyphOpacity: tile.themeTiles && tile.themeTiles.glyphOpacity >= 0 ? tile.themeTiles.glyphOpacity : 0.35
            // centered above the 52 px name strip
            readonly property real glyphShift: tile.cover ? -26 : 0
            readonly property real glyphSize: tile.themeTiles && tile.themeTiles.glyphSize > 0 ? tile.themeTiles.glyphSize : 64
            // a theme's own (maybe animated) glyph: <replace part="tileGlyph">
            readonly property bool sbx: !!(Window.window && Window.window.sandboxedParts)
            readonly property string glyphPart: Window.window && Window.window.part ? Window.window.part("tileGlyph") : ""
            Loader {
                id: glyphPartLoader
                anchors.centerIn: parent
                anchors.verticalCenterOffset: pic.glyphShift
                width: pic.glyphSize
                height: pic.glyphSize
                active: !rimg.ready && pic.glyphPart !== "" && !pic.sbx
                source: pic.glyphPart
                Binding { target: glyphPartLoader.item; property: "color"; value: tile.textColor; when: glyphPartLoader.status === Loader.Ready }
                Binding { target: glyphPartLoader.item; property: "playing"; value: tile.isPlaying; when: glyphPartLoader.status === Loader.Ready }
            }
            SandboxPart {
                anchors.centerIn: parent
                anchors.verticalCenterOffset: pic.glyphShift
                width: pic.glyphSize
                height: pic.glyphSize
                active: !rimg.ready && pic.glyphPart !== "" && pic.sbx
                source: pic.glyphPart
                values: ({ color: tile.textColor, playing: tile.isPlaying })
            }
            EbText {
                anchors.centerIn: parent
                anchors.verticalCenterOffset: pic.glyphShift
                visible: !rimg.ready && pic.glyphPart === "" && !(tile.themeTiles && tile.themeTiles.glyphUrl !== "")
                text: tile.themeTiles && tile.themeTiles.glyph !== "" ? tile.themeTiles.glyph : "♪"
                font.pixelSize: pic.glyphSize
                color: tile.textColor
                opacity: pic.glyphOpacity
            }
            Image {
                anchors.centerIn: parent
                anchors.verticalCenterOffset: pic.glyphShift
                visible: !rimg.ready && pic.glyphPart === "" && tile.themeTiles !== null && tile.themeTiles.glyphUrl !== ""
                source: visible ? tile.themeTiles.glyphUrl : ""
                width: pic.glyphSize
                height: pic.glyphSize
                sourceSize: Qt.size(pic.glyphSize * 2, pic.glyphSize * 2)
                fillMode: Image.PreserveAspectFit
                opacity: pic.glyphOpacity
            }

            // a theme's animation over the picture while the sound plays: <replace part="playingBadge">
            readonly property string badgePart: Window.window && Window.window.part ? Window.window.part("playingBadge") : ""
            Loader {
                id: badgeLoader
                anchors.fill: parent
                active: tile.isPlaying && pic.badgePart !== "" && !pic.sbx
                source: pic.badgePart
                Binding { target: badgeLoader.item; property: "playing"; value: tile.isPlaying; when: badgeLoader.status === Loader.Ready && ("playing" in badgeLoader.item) }
                Binding { target: badgeLoader.item; property: "level"; value: tile.level; when: badgeLoader.status === Loader.Ready && ("level" in badgeLoader.item) }
                Binding { target: badgeLoader.item; property: "progress"; value: Math.max(0, Math.min(1, tile.progress)); when: badgeLoader.status === Loader.Ready && ("progress" in badgeLoader.item) }
                Binding { target: badgeLoader.item; property: "color"; value: tile.style.progress; when: badgeLoader.status === Loader.Ready && ("color" in badgeLoader.item) }
                Binding { target: badgeLoader.item; property: "hasPicture"; value: rimg.ready; when: badgeLoader.status === Loader.Ready && ("hasPicture" in badgeLoader.item) }
                Binding { target: badgeLoader.item; property: "radius"; value: pic.radius; when: badgeLoader.status === Loader.Ready && ("radius" in badgeLoader.item) }
            }

            SandboxPart {
                anchors.fill: parent
                active: tile.isPlaying && pic.badgePart !== "" && pic.sbx
                source: pic.badgePart
                values: ({ playing: tile.isPlaying, level: tile.level, progress: Math.max(0, Math.min(1, tile.progress)),
                           color: tile.style.progress, hasPicture: rimg.ready, radius: pic.radius })
            }

            // ID chip (top-left; a theme can draw its own: <replace part="soundId">)
            readonly property string idPart: Window.window && Window.window.part ? Window.window.part("soundId") : ""
            Loader {
                id: idPartLoader
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.margins: tile.cover ? 10 : 6
                active: tile.showId && pic.idPart !== "" && !pic.sbx
                source: pic.idPart
                Binding { target: idPartLoader.item; property: "text"; value: tile.sid; when: idPartLoader.status === Loader.Ready }
            }
            SandboxPart {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.margins: tile.cover ? 10 : 6
                active: tile.showId && pic.idPart !== "" && pic.sbx
                source: pic.idPart
                values: ({ text: tile.sid })
            }
            Rectangle {
                id: idChip
                visible: tile.showId && pic.idPart === ""
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.margins: tile.cover ? 10 : 6
                height: 20; radius: 10; width: idText.implicitWidth + 12
                color: tile.style.chip || Qt.rgba(0, 0, 0, 0.6)
                EbText { id: idText; anchors.centerIn: parent; text: tile.sid; color: "white"; font.pixelSize: 12 }
            }
            // Loop + hotkey chips (bottom-left; in the new look next to the ID, at the top)
            Row {
                anchors.left: parent.left
                anchors.margins: tile.cover ? 10 : 6
                anchors.leftMargin: tile.cover ? 10 + (idChip.visible ? idChip.width + 4 : 0) : 6
                anchors.top: tile.cover ? parent.top : undefined
                anchors.bottom: tile.cover ? undefined : parent.bottom
                spacing: 4
                Rectangle {
                    visible: tile.looping
                    height: 20; radius: 10; width: 24
                    color: tile.style.chip || Qt.rgba(0, 0, 0, 0.6)
                    EbText { anchors.centerIn: parent; text: "↻"; color: "white"; font.pixelSize: 12 }
                }
                Rectangle {
                    visible: tile.hotkey !== ""
                    height: 20; radius: 10; width: Math.min(hkText.implicitWidth + 12, pic.width - 44)
                    color: tile.style.chip || Qt.rgba(0, 0, 0, 0.6)
                    EbText { id: hkText; anchors.fill: parent; anchors.leftMargin: 6; anchors.rightMargin: 6
                           verticalAlignment: Text.AlignVCenter; text: Window.window ? Window.window.prettyHotkey(tile.hotkey) : tile.hotkey; color: "white"
                           font.pixelSize: 12; elide: Text.ElideRight }
                }
            }
        }

        // ---- the new look: the picture fades into the tile's own color, and the name sits on that
        Rectangle {
            id: coverBackdrop
            z: -0.5
            visible: tile.cover && tile.picturesOn
            anchors.fill: parent
            anchors.margins: 1
            radius: card.radius - 1
            // a color: bright at the top, a deep shade of the same hue at the bottom (more contrast than
            // simply darkening it, which turns yellow into mud)
            readonly property color topColor: !tile.plainLook ? Qt.lighter(tile.cardColor, 1.12)
                : tile.themedPlain ? tile.style.primary : (tile.isDarkLook ? "#3a3a3a" : "#d9d9de")
            // the backdrop's color a fraction `t` of the way down
            function colorAt(t) {
                var a = topColor, b = bottomColor
                return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1)
            }
            readonly property color bottomColor: !tile.plainLook ? coverBackdrop.deep
                : tile.themedPlain ? tile.style.secondary : (tile.isDarkLook ? "#181818" : "#9a9aa3")
            readonly property color deep: Qt.hsla(tile.cardColor.hslHue, Math.min(1, tile.cardColor.hslSaturation * 1.1), 0.17, 1)
            gradient: Gradient {
                GradientStop { position: 0; color: coverBackdrop.topColor }
                GradientStop { position: 1; color: coverBackdrop.bottomColor }
            }
        }
        EbText {
            id: coverTitle
            visible: tile.cover && tile.picturesOn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.leftMargin: 14
            anchors.rightMargin: 14
            anchors.bottomMargin: 22
            text: tile.name
            color: tile.themedPlain ? tile.textColor : "white"
            font.pixelSize: 16
            font.weight: Font.Bold
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
            lineHeight: 0.95
        }
        Rectangle {
            visible: tile.cover && tile.picturesOn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 14
            anchors.bottomMargin: 11
            height: 4
            radius: 2
            color: tile.themedPlain ? Qt.rgba(tile.textColor.r, tile.textColor.g, tile.textColor.b, 0.2) : Qt.rgba(1, 1, 1, 0.22)
            opacity: tile.isPlaying ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 150 } }
            Rectangle {
                height: parent.height
                radius: parent.radius
                width: Math.max(0, Math.min(1, tile.progress)) * parent.width
                color: tile.style.progress
                Behavior on width { NumberAnimation { duration: 100; easing.type: Easing.Linear } }
            }
        }

        Column {
            visible: !(tile.cover && tile.picturesOn)
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: 12
            // the name sits over the faded end of the picture
            anchors.topMargin: !tile.picturesOn ? 12 : tile.cover ? pic.height - 26 : pic.y + pic.height + 8
            anchors.top: parent.top
            spacing: 8

            // Up to two lines. (Never give the Text a fixed height shorter than two lines,
            // or Qt silently drops to one line and elides.)
            Item {
                width: parent.width
                height: titleMetrics.height * 2 + 2
                FontMetrics { id: titleMetrics; font: titleText.font }
                Rectangle {
                    id: labelPill
                    anchors.centerIn: parent
                    width: Math.min(parent.width, titleText.contentWidth + 22)
                    height: titleText.contentHeight + 8
                    radius: 14
                    // a theme can draw the pill itself (<replace part="tileLabel">: `radius`, `dim` = dark colors)
                    readonly property string labelPart: Window.window && Window.window.part ? Window.window.part("tileLabel") : ""
                    readonly property bool themedPill: labelPart !== "" && !(Window.window && Window.window.sandboxedParts)
                    color: themedPill ? "transparent" : (tile.style.label || Qt.rgba(0, 0, 0, 0.2))
                    readonly property bool dim: !!(Window.window && Window.window.isDark)
                    Loader {
                        id: labelLoader
                        anchors.fill: parent
                        active: labelPill.themedPill
                        source: labelPill.themedPill ? labelPill.labelPart : ""
                        Binding { target: labelLoader.item; property: "radius"; value: labelPill.radius; when: labelLoader.status === Loader.Ready }
                        Binding { target: labelLoader.item; property: "dim"; value: labelPill.dim; when: labelLoader.status === Loader.Ready }
                    }
                }
                EbText { 
                    id: titleText
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - 14
                    x: 7
                    text: tile.name
                    color: tile.textColor
                    font.pixelSize: 16
                    font.weight: Font.DemiBold
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
            }

            // Progress bar (only filled while the sound plays; space is always reserved).
            // A theme can draw its own: <replace part="tileProgress">
            Item {
                id: trackBox
                width: parent.width
                height: 5
                readonly property string partUrl: Window.window && Window.window.part ? Window.window.part("tileProgress") : ""
                Loader {
                    id: progPart
                    anchors.fill: parent
                    active: trackBox.partUrl !== "" && !pic.sbx
                    source: trackBox.partUrl
                    opacity: tile.isPlaying ? 1 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                    Binding { target: progPart.item; property: "progress"; value: Math.max(0, Math.min(1, tile.progress)); when: progPart.status === Loader.Ready }
                    Binding { target: progPart.item; property: "color"; value: tile.style.progress; when: progPart.status === Loader.Ready }
                }
                SandboxPart {
                    anchors.fill: parent
                    active: trackBox.partUrl !== "" && pic.sbx
                    source: trackBox.partUrl
                    opacity: tile.isPlaying ? 1 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                    values: ({ progress: Math.max(0, Math.min(1, tile.progress)), color: tile.style.progress })
                }
            Rectangle {
                id: track
                visible: trackBox.partUrl === ""
                width: parent.width
                height: 5
                radius: 2.5
                color: Qt.rgba(tile.textColor.r, tile.textColor.g, tile.textColor.b, 0.18)
                opacity: tile.isPlaying ? 1 : 0.0
                Behavior on opacity { NumberAnimation { duration: 150 } }

                Rectangle {
                    height: parent.height
                    radius: parent.radius
                    width: Math.max(0, Math.min(1, tile.progress)) * parent.width
                    color: tile.style.progress
                    Behavior on width { NumberAnimation { duration: 100; easing.type: Easing.Linear } }
                }
            }
            }

        }

        // Edit pencil (top-right of the picture, appears on hover)
        Rectangle {
            id: pencil
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.rightMargin: tile.cover ? 40 : 18
            anchors.topMargin: tile.cover ? 10 : 12 + (tile.width - 24) - 6 - 26
            width: 26; height: 26; radius: 13
            color: Qt.rgba(0, 0, 0, 0.62)
            // a theme can leave the pencil out (<tiles editButton="false">): right-click still edits
            visible: !tile.themeTiles || tile.themeTiles.editButton
            opacity: (hover.hovered || pencilArea.containsMouse) && !tile.Drag.active ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 110 } }
            EbText { anchors.centerIn: parent; text: "✎"; color: "white"; font.pixelSize: 13 }
            MouseArea {
                id: pencilArea
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: tile.editRequested()
            }
        }

        // Selection tick (top-right of the picture; inside the card, so it scales with it)
        Rectangle {
            id: tick
            x: tile.width - (tile.cover ? 10 : 18) - 26; y: tile.cover ? 10 : 18
            width: 26; height: 26; radius: 13
            visible: !tile.Drag.active
            // a theme can keep it off on plain hover (<tiles selectButton="false">): it still shows while selecting
            opacity: (tile.selected || tile.selectionActive || (hover.hovered && (!tile.themeTiles || tile.themeTiles.selectButton))) ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 110 } }
            color: tile.selected ? palette.highlight : Qt.rgba(0, 0, 0, 0.55)
            border.width: 2
            border.color: "white"
            EbText { 
                anchors.centerIn: parent
                visible: tile.selected
                text: "✓"
                color: palette.highlightedText
                font.pixelSize: 16
                font.bold: true
            }
            MouseArea {
                anchors.fill: parent
                anchors.margins: -4
                cursorShape: Qt.PointingHandCursor
                onClicked: tile.selectRequested(Qt.ControlModifier)
            }
        }
    }

    HoverHandler { id: hover }

    MouseArea {
        id: area
        anchors.fill: parent
        z: -1
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: Qt.PointingHandCursor
        drag.target: tile.draggable ? tile : null
        drag.threshold: 8
        onClicked: function (ev) {
            if (ev.button === Qt.RightButton) tile.menuRequested(ev.x, ev.y)
            else if (!tile.moved) tile.selectRequested(ev.modifiers)
        }
        onReleased: {
            if (tile.moved) tile.dropped()
            tile.moved = false
        }
    }
}
