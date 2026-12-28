import QtQuick

// Thin strips around a window without a system frame: dragging one resizes the window.
Item {
    id: edges
    readonly property var win: Window.window
    anchors.fill: parent
    enabled: win && win.visibility === Window.Windowed

    component Grip: MouseArea {
        required property int sides
        id: g
        hoverEnabled: true
        onPressed: if (edges.win) edges.win.startSystemResize(sides)
    }
    readonly property int t: 5      // strip thickness
    readonly property int c: 12     // corner size
    Grip { sides: Qt.LeftEdge;   cursorShape: Qt.SizeHorCursor; x: 0; y: edges.c; width: edges.t; height: edges.height - 2 * edges.c }
    Grip { sides: Qt.RightEdge;  cursorShape: Qt.SizeHorCursor; x: edges.width - edges.t; y: edges.c; width: edges.t; height: edges.height - 2 * edges.c }
    Grip { sides: Qt.TopEdge;    cursorShape: Qt.SizeVerCursor; x: edges.c; y: 0; width: edges.width - 2 * edges.c; height: edges.t }
    Grip { sides: Qt.BottomEdge; cursorShape: Qt.SizeVerCursor; x: edges.c; y: edges.height - edges.t; width: edges.width - 2 * edges.c; height: edges.t }
    Grip { sides: Qt.LeftEdge | Qt.TopEdge;     cursorShape: Qt.SizeFDiagCursor; x: 0; y: 0; width: edges.c; height: edges.c }
    Grip { sides: Qt.RightEdge | Qt.BottomEdge; cursorShape: Qt.SizeFDiagCursor; x: edges.width - edges.c; y: edges.height - edges.c; width: edges.c; height: edges.c }
    Grip { sides: Qt.RightEdge | Qt.TopEdge;    cursorShape: Qt.SizeBDiagCursor; x: edges.width - edges.c; y: 0; width: edges.c; height: edges.c }
    Grip { sides: Qt.LeftEdge | Qt.BottomEdge;  cursorShape: Qt.SizeBDiagCursor; x: 0; y: edges.height - edges.c; width: edges.c; height: edges.c }
}
