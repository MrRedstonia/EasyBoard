import QtQuick
import QtQuick.Effects
import QtQuick.Shapes

// Picture cropped to fill the item, with rounded corners (needs Qt 6.5+ for MultiEffect).
Item {
    id: root
    property url source
    property real radius: 12
    // 1 = the whole picture is shown; below 1 it fades out from that fraction of its height down to nothing
    property real fadeFrom: 1
    // Plain mode (set both): no effects at all. The picture is drawn as it is, a gradient over its lower part
    // fades it into `fadeColor`, and the corners are covered with `cutColor` (the color behind the picture).
    // Effects keep their pictures in textures that are dropped while a page is hidden and drawn again when it
    // comes back, which shows as a flicker; this has nothing to redraw.
    property color cutColor: "transparent"
    property color fadeColor: "transparent"
    readonly property bool plain: cutColor.a > 0
    // a GIF is drawn by an animated picture; it plays while `animate` is true and rests on its first frame
    readonly property bool isGif: String(source).toLowerCase().endsWith(".gif")
    property bool animate: false
    readonly property bool ready: isGif ? gif.status === Image.Ready : img.status === Image.Ready

    Item {
        id: pictureBox
        anchors.fill: parent
        // not plain: the effect below cuts the picture to the rounded shape (the picture itself stays
        // "visible": an effect that reads a picture switched off at run time shows nothing)
        opacity: root.plain || root.ready ? 1 : 0
        Behavior on opacity { enabled: !root.plain; NumberAnimation { duration: 160 } }
        layer.enabled: !root.plain
        layer.smooth: true
        layer.effect: MultiEffect {
            maskEnabled: true
            maskSource: maskItem
            // without a spread the mask is a hard on/off cut; with it, a half-transparent mask fades
            maskThresholdMin: root.fadeFrom < 1 ? 0.5 : 0.0
            maskSpreadAtMin: root.fadeFrom < 1 ? 0.5 : 0.0
        }
        Image {
            id: img
            anchors.fill: parent
            visible: !root.isGif
            source: root.isGif ? "" : root.source
            asynchronous: true
            fillMode: Image.PreserveAspectCrop
            // A fixed size, large enough for any tile: a size that followed the tile would reload the picture
            // (a flicker) every time the board is laid out again, e.g. while the window or sidebar changes.
            // (a box the picture is scaled to fit in: big enough that a wide picture still fills a tile's height)
            sourceSize.width: Math.ceil(400 * Screen.devicePixelRatio)
            sourceSize.height: Math.ceil(400 * Screen.devicePixelRatio)
            mipmap: true
        }
        AnimatedImage {
            id: gif
            anchors.fill: parent
            visible: root.isGif
            source: root.isGif ? root.source : ""
            asynchronous: true
            cache: false
            fillMode: Image.PreserveAspectCrop
            playing: root.animate
            // not playing: back to the first frame, so every tile shows the same picture while it rests
            onPlayingChanged: if (!playing) currentFrame = 0
        }
    }

    // plain mode: the fade into the backdrop
    Rectangle {
        visible: root.plain && root.fadeFrom < 1 && root.ready
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0; color: Qt.rgba(root.fadeColor.r, root.fadeColor.g, root.fadeColor.b, 0) }
            GradientStop { position: Math.min(root.fadeFrom, 0.999); color: Qt.rgba(root.fadeColor.r, root.fadeColor.g, root.fadeColor.b, 0) }
            GradientStop { position: 1; color: root.fadeColor }
        }
    }
    // plain mode: rounded corners, by covering what lies outside them (`roundBottom: false`: only the top ones)
    property bool roundBottom: true
    Item {
        visible: root.plain
        anchors.fill: parent
        anchors.margins: -1
        clip: true
        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillRule: ShapePath.OddEvenFill
                fillColor: root.cutColor
                strokeColor: "transparent"
                strokeWidth: 0
                PathRectangle { x: 0; y: 0; width: root.width + 2; height: root.height + 2 + (root.roundBottom ? 0 : 2 * root.radius) }
                PathRectangle { x: 1; y: 1; width: root.width; height: root.height + (root.roundBottom ? 0 : 2 * root.radius); radius: root.radius }
            }
        }
    }

    Item {
        id: maskItem
        anchors.fill: parent
        visible: false
        layer.enabled: true
        Rectangle {
            anchors.fill: parent
            radius: root.radius
            gradient: Gradient {
                GradientStop { position: 0; color: "#ff000000" }
                GradientStop { position: Math.min(root.fadeFrom, 0.999); color: "#ff000000" }
                GradientStop { position: 1; color: root.fadeFrom < 1 ? "#00000000" : "#ff000000" }
            }
        }
    }
}
