import QtQuick
import QtQuick.Controls

// The window's own title bar (the system one is turned off): drag to move, double-click to maximize,
// minimize / maximize / close on the right.
Item {
    id: bar
    readonly property var win: Window.window
    readonly property bool maximized: win && win.visibility === Window.Maximized
    readonly property bool canMaximize: !win || win.canMaximize !== false
    height: 40

    // its own band: a shade brighter than the window
    Rectangle {
        id: band
        anchors.fill: parent
        radius: bar.win && bar.win.windowRadius !== undefined ? bar.win.windowRadius : 0
        // no band at all while the system blurs behind the window: a strip with an edge of its own, on a window you
        // can see through, shows up as an overlay (most on light backgrounds)
        color: bar.win && bar.win.windowBlurActive ? "transparent"
             : palette.window.hslLightness < 0.5 ? Qt.lighter(palette.window, 1.4) : Qt.lighter(palette.window, 1.06)
        // only the top corners are rounded
        Rectangle { anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom; height: parent.radius + 1; color: parent.color }
    }

    readonly property font titleFont: {
        var p = win ? win.backendRef.titleFont().split("|") : []
        if (p.length < 4 || p[0] === "") return Qt.font({ pixelSize: 14 })
        var f = { family: p[0], weight: parseInt(p[2]) }
        if (parseFloat(p[1]) > 0) f.pointSize = parseFloat(p[1])
        else f.pixelSize = parseInt(p[3])
        return Qt.font(f)
    }
    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }
    function toggleMaximize() { if (!canMaximize) return; if (maximized) win.showNormal(); else win.showMaximized() }

    // the empty part moves the window; a double-click maximizes it
    DragHandler {
        target: null
        acceptedButtons: Qt.LeftButton
        onActiveChanged: if (active && bar.win) bar.win.startSystemMove()
    }
    TapHandler {
        acceptedButtons: Qt.LeftButton
        gesturePolicy: TapHandler.ReleaseWithinBounds
        onDoubleTapped: bar.toggleMaximize()
    }
    // system window menu
    function openMenu(x, y) { if (win) win.backendRef.windowMenu(Math.round(x), Math.round(y)) }
    TapHandler {
        acceptedButtons: Qt.RightButton
        gesturePolicy: TapHandler.ReleaseWithinBounds
        onTapped: (point) => bar.openMenu(point.position.x, point.position.y)
    }

    Row {
        anchors.verticalCenter: parent.verticalCenter
        x: 16
        spacing: 9
        Image {
            width: 18; height: 18
            sourceSize: Qt.size(36, 36)
            anchors.verticalCenter: parent.verticalCenter
            smooth: true
            // the tray icon, in the shade that shows on this bar
            source: bar.win ? bar.win.backendRef.trayIconUrl(palette.window.hslLightness >= 0.5) : ""
            TapHandler {
                acceptedButtons: Qt.LeftButton
                gesturePolicy: TapHandler.ReleaseWithinBounds
                onTapped: { var p = parent.mapToItem(bar, 0, parent.height); bar.openMenu(p.x, p.y + 2) }
            }
        }
        EbText {
            anchors.verticalCenter: parent.verticalCenter
            text: bar.win ? bar.win.title : ""
            font: bar.titleFont
            color: palette.windowText
        }
    }

    component CaptionButton: Item {
        id: cb
        property bool danger: false
        property alias hovered: m.containsMouse
        default property alias glyph: glyphHolder.data
        signal clicked()
        width: 46
        height: bar.height
        Rectangle {
            anchors.fill: parent
            anchors.topMargin: 6
            anchors.bottomMargin: 6
            anchors.leftMargin: 3
            anchors.rightMargin: 3
            radius: 4
            color: cb.danger ? Qt.rgba(0.9, 0.25, 0.28, m.pressed ? 0.85 : 0.7)
                             : bar.ink(m.pressed ? 0.16 : 0.1)
            opacity: m.containsMouse ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 90 } }
        }
        Item { id: glyphHolder; anchors.centerIn: parent; width: 12; height: 12 }
        MouseArea { id: m; anchors.fill: parent; hoverEnabled: true; onClicked: cb.clicked() }
    }

    Row {
        anchors.right: parent.right
        anchors.rightMargin: 8
        anchors.top: parent.top
        CaptionButton {
            onClicked: bar.win.showMinimized()
            Rectangle { anchors.centerIn: parent; width: 11; height: 1.5; color: palette.windowText }
        }
        CaptionButton {
            visible: bar.canMaximize
            onClicked: bar.toggleMaximize()
            Rectangle {
                anchors.centerIn: parent
                width: 10; height: 10; radius: 0
                color: "transparent"; border.width: 1; border.color: palette.windowText
            }
        }
        CaptionButton {
            danger: true
            onClicked: bar.win.close()
            Rectangle { anchors.centerIn: parent; width: 14; height: 1.5; rotation: 45; color: palette.windowText }
            Rectangle { anchors.centerIn: parent; width: 14; height: 1.5; rotation: -45; color: palette.windowText }
        }
    }
}
