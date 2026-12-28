import QtQuick
import QtQuick.Effects

// Liquid Glass's glass (<replace part="surface">): drawn under the sidebar dock, the panels, the big boxes,
// menus, and under controls and tiles (<controls surface> and <tiles surface> in theme.xml).
//
// Clear glass: the background shows through sharp and un-tinted; only along the edge it is bent like light
// through the rim of a lens, a little brighter and more colorful, with a thin bright rim that is brightest
// where the edge faces the light (glass.frag does the bending, see its comments).
//
// A `kind` of "lens" is a clear drop of glass: no body, only the edge: a light rim on the side facing the light, a soft
// shade on the other, so whatever is under it (the dock's icons, a switch's track) shows through as it is. When EasyBoard
// also gives it a `source` (an item behind it, like the dock's row of buttons), it is a real lens: it shows the window's
// background with that item's picture over it, and bends both along its rim.
//
// EasyBoard gives this item `radius` (the corner radius of the surface it sits under) and `kind` ("surface",
// "control", "tile" or "lens"), and keeps a picture of the window's background up to date at
// `Window.window.backdrop` (it reaches `Window.window.backdropMargin` pixels past the window on every side);
// a surface above other content also gets its own `backdrop` and `backdropMargin`.
// This file cuts its own piece out of that picture, so it costs very little however many surfaces there are.
Item {
    id: root
    property real radius: 0
    property string kind: "surface"
    // the picture it cuts its piece out of, and how far that picture reaches past the window. The window's
    // background by default; for a surface above other content (a flyout) EasyBoard gives it a picture of that too.
    property Item backdrop: w ? w.backdrop : null
    property real backdropMargin: w ? w.backdropMargin : 0
    // true above other content (a flyout): what is behind is blurred, so you sense it without reading it
    property bool overContent: false
    readonly property var w: Window.window
    readonly property bool dark: !!(w && w.isDark === true)
    readonly property bool lens: kind === "lens"
    // a lens: the item whose picture it bends (given by EasyBoard)
    property Item source: null
    // (over a see-through window there is no background picture to lay it on: the lens only draws its edge then)
    readonly property bool hasSource: lens && source !== null && !seeThrough
    // the system blurs what is behind the window (<window blur="true">): the window's background is see-through,
    // so this glass doesn't draw it again (that would make the window solid), it only adds its rim
    readonly property bool seeThrough: !!(w && w.windowBlurActive === true)

    // ---- the look (the dark style only differs in the rim)
    readonly property real refraction: 26        // the band along the edge that bends what's behind (px)
    readonly property real edgeScale: 0.6        // how far it bends (< 1 pulls in from outside)
    readonly property real edgeBrightness: 0.04
    readonly property real edgeSaturation: -0.35
    readonly property real specular: dark ? 0.4 : 0.3
    readonly property real aberration: 0.3       // how much the colors split along the edge
    readonly property real brightness: 0.02
    readonly property real saturation: 0
    readonly property real pad: 48               // extra background around the piece (for the bending)
    // the bending band; on small controls it stays a fraction of their size, or it would smear the middle too
    // (a lens that bends a picture reaches further in, and pulls in more from outside: the icons bend visibly)
    readonly property real band: hasSource ? Math.min(width, height) * 0.12 : Math.min(refraction, Math.min(width, height) * 0.3)
    readonly property real bendFactor: hasSource ? 0.5 : Math.max(0, 1 / Math.max(0.5, edgeScale) - 1) * 2

    // Where this item is in the window, and how big it is there (it may be scaled, e.g. a button growing
    // under the mouse). Followed every frame, so glass that moves or grows never lags behind.
    property rect at: Qt.rect(0, 0, 1, 1)
    function place() {
        var a = root.mapToItem(null, 0, 0)
        var b = root.mapToItem(null, root.width, root.height)
        var r = Qt.rect(a.x, a.y, Math.max(1, b.x - a.x), Math.max(1, b.y - a.y))
        if (r.x !== at.x || r.y !== at.y || r.width !== at.width || r.height !== at.height) at = r
    }
    Component.onCompleted: place()
    // Newly made glass (a tile after the board is rebuilt, a menu that opens) shows nothing until its
    // place in the window is known (the next frame): before that it would draw a wrong piece of the
    // background for a moment, which flickers.
    property bool placed: false
    visible: placed
    // (after that only while it can be seen: glass on a page that is not open does nothing)
    FrameAnimation { running: !root.placed || root.visible; onTriggered: { root.place(); root.placeSource(); root.placed = true } }
    // the scale between this item and the window (1 unless it is growing / shrinking)
    readonly property real sx: at.width / Math.max(1, root.width)
    readonly property real sy: at.height / Math.max(1, root.height)
    // a lens with a source: where this item is in the source's own coordinates (and the scale between them)
    property rect srcAt: Qt.rect(0, 0, 1, 1)
    function placeSource() {
        if (!root.source) return
        var a = root.mapToItem(root.source, 0, 0)
        var b = root.mapToItem(root.source, root.width, root.height)
        var r = Qt.rect(a.x, a.y, Math.max(1, b.x - a.x), Math.max(1, b.y - a.y))
        if (r.x !== srcAt.x || r.y !== srcAt.y || r.width !== srcAt.width || r.height !== srcAt.height) srcAt = r
    }
    readonly property real ssx: srcAt.width / Math.max(1, root.width)
    readonly property real ssy: srcAt.height / Math.max(1, root.height)
    // the piece of the window's background under this item, in the background picture's coordinates
    readonly property rect backdropRect: root.w ? Qt.rect(root.at.x + root.backdropMargin - root.pad * root.sx, root.at.y + root.backdropMargin - root.pad * root.sy,
                                                          (root.width + 2 * root.pad) * root.sx, (root.height + 2 * root.pad) * root.sy)
                                                : Qt.rect(0, 0, 1, 1)

    // a lens gives off a faint bright glow into what is around and behind it (the dock), like light gathered by the glass
    Item {
        visible: root.lens && root.hasSource
        x: -30
        y: -30
        width: root.width + 60
        height: root.height + 60
        z: -1
        layer.enabled: visible
        layer.effect: MultiEffect { blurEnabled: true; blur: 1.0; blurMax: 32 }
        Rectangle {
            x: 30 - 6
            y: 30 - 4
            width: root.width + 12
            height: root.height + 8
            radius: height / 2
            color: root.dark ? Qt.rgba(1, 1, 1, 0.04) : Qt.rgba(1, 1, 1, 0.08)
        }
    }
    Item {
        id: content
        anchors.fill: parent
        clip: true
        layer.enabled: root.radius > 0
        layer.effect: MultiEffect { maskEnabled: true; maskSource: mask }

        ShaderEffectSource {
            id: piece
            x: -root.pad
            y: -root.pad
            width: root.width + 2 * root.pad
            height: root.height + 2 * root.pad
            visible: false
            live: true
            sourceItem: root.lens ? null : root.backdrop
            // the backdrop is larger than the window by backdropMargin on every side
            sourceRect: root.backdropRect
            // (half size is plenty for the plain background; a flyout also shows this piece sharp along its edge)
            textureSize: root.overContent ? Qt.size(Math.max(1, Math.round(width)), Math.max(1, Math.round(height)))
                                          : Qt.size(Math.max(1, Math.round(width / 2)), Math.max(1, Math.round(height / 2)))
        }
        // a lens with a source bends this instead: the background with the source's picture over it
        Item {
            id: stage
            x: piece.x
            y: piece.y
            width: piece.width
            height: piece.height
            visible: false
            ShaderEffectSource {
                anchors.fill: parent
                live: true
                sourceItem: root.hasSource ? root.backdrop : null
                sourceRect: root.backdropRect
            }
            ShaderEffectSource {
                anchors.fill: parent
                live: true
                sourceItem: root.hasSource ? root.source : null
                // (twice the pixels: the lens magnifies it, and the icons would turn soft)
                textureSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
                sourceRect: Qt.rect(root.srcAt.x - root.pad * root.ssx, root.srcAt.y - root.pad * root.ssy,
                                    (root.width + 2 * root.pad) * root.ssx, (root.height + 2 * root.pad) * root.ssy)
            }
        }
        ShaderEffectSource {
            id: stageTex
            x: piece.x
            y: piece.y
            width: piece.width
            height: piece.height
            visible: false
            live: true
            sourceItem: root.hasSource ? stage : null
            textureSize: root.hasSource ? Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2))) : Qt.size(0, 0)
        }
        MultiEffect {
            id: soften
            x: piece.x
            y: piece.y
            width: piece.width
            height: piece.height
            source: piece
            // (drawn, under the glass shader that covers it: an item that is not drawn is not rendered either)
            visible: root.overContent
            autoPaddingEnabled: false
            blurEnabled: root.overContent
            blur: 1.0
            blurMax: 40
        }
        ShaderEffectSource {
            id: softTex
            x: piece.x
            y: piece.y
            width: piece.width
            height: piece.height
            visible: false
            live: true
            sourceItem: root.overContent ? soften : null
        }
        ShaderEffect {
            x: piece.x
            y: piece.y
            width: piece.width
            height: piece.height
            property variant src: root.hasSource ? stageTex : root.overContent ? softTex : piece
            // a flyout over the page: the blurred picture is what you see in the middle, the sharp one (the same piece) along the edge
            property variant srcSharp: piece
            property real bulge: root.hasSource ? 0.12 : 0
            property real sharpEdge: root.overContent && !root.hasSource ? 1 : 0
            property size size: Qt.size(root.width, root.height)
            property size pieceSize: Qt.size(piece.width, piece.height)
            property real pad: root.pad
            property real radius: root.radius
            property real band: root.band
            // (a lens over a row of buttons bends the other way: the rim reads from further in, so what is there grows toward the edge, like iOS's)
            property real bend: root.hasSource ? Math.min(width, height) * 0.04 : root.band * root.bendFactor
            property real aberration: root.aberration
            property real specular: root.specular
            property real edgeBrightness: root.edgeBrightness
            property real edgeSaturation: root.edgeSaturation
            property real brightness: root.brightness
            property real saturation: root.saturation
            property real rimOnly: root.lens && !root.hasSource ? 2 : root.seeThrough && !root.overContent ? 1 : 0
            property real minAlpha: root.seeThrough && root.overContent ? 0.9 : 0
            property color baseColor: root.dark ? "#1d2027" : "#eceef2"
            fragmentShader: "glass.frag.qsb"
        }
        // a faint light from above
        Rectangle {
            visible: !root.lens
            anchors.fill: parent
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#12ffffff" }
                GradientStop { position: 0.45; color: "transparent" }
                GradientStop { position: 1.0; color: "#00000000" }
            }
        }
    }

    Item {
        id: mask
        anchors.fill: parent
        visible: false
        layer.enabled: true
        Rectangle { anchors.fill: parent; radius: root.radius; color: "black" }
    }
}
