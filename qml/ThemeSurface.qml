import QtQuick

// The theme's surface part (<replace part="surface">) under a surface. Put it inside the surface with `z: -1`, under
// the surface's own (see-through) color.
//
// `control: true` is for buttons, drop-downs and fields: those only get it when the theme also asks
// for it (<controls surface="true">); `tile: true` likewise for sound tiles (<tiles surface="true">).
// `lens: true` is for a little lens that lifts out of a control (the dock's moving circle): the part is asked to draw a
// clear drop (no body, just its edge). With `source` (an item behind the lens) the lens bends that item's picture too: it is
// asked to show the window's background with the source's picture over it, bent along the lens's rim.
//
// Many controls carry one of these, so this is only a light wrapper: the theme's part is created only while
// a theme actually has one. It gets `radius` and `kind` ("surface", "control", "tile" or "lens").
Item {
    id: root
    property real radius: 0
    property bool control: false
    property bool tile: false
    property bool lens: false
    // for a lens: the item whose picture is bent (the dock's row of buttons); null = only the edge is drawn
    property Item source: null
    // false: nothing is drawn (and nothing is kept up to date), e.g. a lens that is not lifted
    property bool shown: true
    // above other content (a flyout): the part cuts its piece out of a picture of the whole window, page included
    property bool overContent: false
    readonly property var w: Window.window
    // (the dock's lens needs a theme's own part; <frost> draws no lens)
    readonly property bool on: !!(w && (lens ? w.surfaceOn : w.backdropOn))
        && (!control || w.surfaceControls)
        && (!tile || w.surfaceTiles)
    visible: on && shown
    Loader {
        id: part
        anchors.fill: parent
        active: root.on
        source: root.on ? (root.w.surfaceOn ? root.w.part("surface") : "FrostSurface.qml") : ""
    }
    Binding { target: part.item; property: "overContent"; value: true; when: root.overContent && part.status === Loader.Ready }
    Binding { target: part.item; property: "backdrop"; value: root.w ? root.w.scene : null; when: root.overContent && part.status === Loader.Ready && !!root.w && !!root.w.scene }
    Binding { target: part.item; property: "backdropMargin"; value: root.w ? -root.w.sceneTop : 0; when: root.overContent && part.status === Loader.Ready && !!root.w && !!root.w.scene }
    Binding { target: part.item; property: "source"; value: root.source; when: root.lens && part.status === Loader.Ready }
    Binding { target: part.item; property: "radius"; value: root.radius; when: part.status === Loader.Ready }
    Binding { target: part.item; property: "kind"; value: root.lens ? "lens" : root.tile ? "tile" : root.control ? "control" : "surface"; when: part.status === Loader.Ready }
}
