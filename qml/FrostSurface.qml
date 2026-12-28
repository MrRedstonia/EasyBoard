import QtQuick
import QtQuick.Effects

// A theme's <frost> surface: what is behind (the window's background, or for a flyout the page too) blurred, then
// tinted, cut to the surface's rounded corners, with a thin rim. EasyBoard's own, so a theme gets it with no code.
// Used by ThemeSurface in place of a theme's `surface` part; it is given the same properties a part gets.
Item {
    id: root
    property real radius: 0
    property string kind: "surface"
    property bool overContent: false
    property Item backdrop: w ? w.backdrop : null
    property real backdropMargin: w ? w.backdropMargin : 0
    property Item source: null
    readonly property var w: Window.window
    readonly property var frost: w && w.themed ? w.theme.frost : null
    readonly property real blur: frost ? frost.blur : 0.5
    readonly property real pad: 32           // background around the piece, so the blur has something to blur at the edges

    // where this item is in the window (followed every frame, so frost that moves never lags behind)
    property rect at: Qt.rect(0, 0, 1, 1)
    function place() {
        var a = root.mapToItem(null, 0, 0)
        var b = root.mapToItem(null, root.width, root.height)
        var r = Qt.rect(a.x, a.y, Math.max(1, b.x - a.x), Math.max(1, b.y - a.y))
        if (r.x !== at.x || r.y !== at.y || r.width !== at.width || r.height !== at.height) at = r
    }
    Component.onCompleted: place()
    // (nothing shows until its place is known: before that it would show a wrong piece of the background)
    property bool placed: false
    visible: placed
    FrameAnimation { running: !root.placed || root.visible; onTriggered: { root.place(); root.placed = true } }
    readonly property real sx: at.width / Math.max(1, width)
    readonly property real sy: at.height / Math.max(1, height)

    Item {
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
            sourceItem: root.backdrop
            sourceRect: root.w ? Qt.rect(root.at.x + root.backdropMargin - root.pad * root.sx, root.at.y + root.backdropMargin - root.pad * root.sy,
                                         (root.width + 2 * root.pad) * root.sx, (root.height + 2 * root.pad) * root.sy)
                               : Qt.rect(0, 0, 1, 1)
            // a blur hides detail anyway: half size is plenty, and far cheaper
            textureSize: Qt.size(Math.max(1, Math.round(width / 2)), Math.max(1, Math.round(height / 2)))
        }
        MultiEffect {
            x: piece.x
            y: piece.y
            width: piece.width
            height: piece.height
            source: piece
            autoPaddingEnabled: false
            blurEnabled: root.blur > 0
            blur: root.blur
            blurMax: 48
            saturation: root.frost ? root.frost.saturation : 0
            brightness: root.frost ? root.frost.brightness : 0
        }
        Rectangle {
            anchors.fill: parent
            color: root.frost && root.frost.tint !== "" ? root.frost.tint : "transparent"
        }
    }
    // a thin rim
    Rectangle {
        anchors.fill: parent
        radius: root.radius
        color: "transparent"
        border.width: root.frost && root.frost.rim !== "" ? 1 : 0
        border.color: root.frost ? root.frost.rim : "transparent"
    }
    Item {
        id: mask
        anchors.fill: parent
        visible: false
        layer.enabled: true
        Rectangle { anchors.fill: parent; radius: root.radius; color: "black" }
    }
}
