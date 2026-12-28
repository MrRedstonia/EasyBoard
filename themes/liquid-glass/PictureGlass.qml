import QtQuick

// Liquid Glass's sound pictures (<replace part="pictureFrame">): the picture of a tile is a piece of glass
// too: its edge bends the picture, a lit rim runs round it and a soft gloss lies over the top.
// EasyBoard gives this item `source` (the picture, cut to its rounded shape) and `radius`; it covers the
// picture and hides the original.
Item {
    id: root
    property Item source
    property real radius: 12

    ShaderEffectSource {
        id: picTex
        anchors.fill: parent
        visible: false
        live: true
        sourceItem: root.source
        hideSource: true
    }
    ShaderEffect {
        anchors.fill: parent
        property variant src: picTex
        property size size: Qt.size(width, height)
        property size pieceSize: Qt.size(width, height)
        property real pad: 0
        property real radius: root.radius
        property real band: 20
        property real bend: -12            // (read from inside: there is no picture outside it)
        property real aberration: 0.25
        property real specular: 0.55
        property real edgeBrightness: 0.06
        property real edgeSaturation: 0.15
        property real brightness: 0
        property real saturation: 0.05
        property real rimOnly: 0
        property real minAlpha: 0
        property color baseColor: "black"
        property real sharpEdge: 0
        fragmentShader: "glass.frag.qsb"
    }
    Rectangle {
        anchors.fill: parent
        radius: root.radius
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#38ffffff" }
            GradientStop { position: 0.42; color: "#00ffffff" }
            GradientStop { position: 1.0; color: "#14000000" }
        }
    }
}
