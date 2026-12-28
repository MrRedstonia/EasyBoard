import QtQuick

// Liquid Glass: the name under a tile (<replace part="tileLabel">) is carved into the tile: a darker hollow
// with a dark edge along the top (in shadow) and a light edge along the bottom (catching the light).
// EasyBoard gives it `radius` and `dim` (dark colors).
Rectangle {
    id: root
    property bool dim: false
    color: "transparent"
    gradient: Gradient {
        GradientStop { position: 0.0; color: root.dim ? "#26000000" : "#12000000" }
        GradientStop { position: 0.55; color: root.dim ? "#12000000" : "#08000000" }
        GradientStop { position: 1.0; color: root.dim ? "#06000000" : "#03000000" }
    }
    border.width: 1
    border.color: dim ? "#0f000000" : "#14000000"
    Rim { anchors.fill: parent; rotation: 180; radius: root.radius; thickness: 1.2; strength: root.dim ? 0.4 : 0.9 }
}
