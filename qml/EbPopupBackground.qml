import QtQuick

// The background of everything that pops up over the page: menus, dialogs, the flyout and the toast, so they all
// look like the rest of the theme. Over a theme with a surface part (<replace part="surface">) it is that glass,
// drawn over the page (the window keeps a picture of the page while one is up) and rounded like the theme's other
// boxes; without one it is the plain card EasyBoard has always had.
Rectangle {
    id: bg
    property string kind: "menu"            // "menu" (drop-downs, context menus), "dialog", "panel" (the flyout) or "toast"
    property real maxRadius: 20             // menus: the most the radius gets (without glass)
    property bool active: visible           // false: not on screen (the toast, between messages)
    // what a menu looks like where the theme sets no <colors menu> / <colors border>
    property color menuFallback: palette.base
    property var menuBorder: undefined
    // a color of the caller's own (a plain, solid menu): no glass, no theme color
    property var fill: undefined
    readonly property var w: Window.window
    readonly property bool glass: !!(w && w.surfaceOn) && fill === undefined
    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }
    readonly property color card: w && w.popupFill ? w.popupFill(Qt.tint(w.opaqueWindow, ink(kind === "panel" ? 0.06 : 0.05))) : Qt.tint(palette.window, ink(0.05))

    radius: glass && w.layoutRadius >= 0
            ? (kind === "toast" ? height / 2 : Math.min(w.layoutRadius, height / 2, kind === "menu" ? 22 : 1e6))
            : kind === "menu" ? (w && w.controlRadius ? Math.min(w.controlRadius(999, 12), maxRadius) : 12)
            : kind === "toast" ? 12 : kind === "panel" ? 16 : 18
    color: {
        if (fill !== undefined) return fill
        if (kind === "menu") return w && w.themeColor ? w.themeColor("menu", w.popupFill ? w.popupFill(menuFallback) : menuFallback) : menuFallback
        if (kind === "panel") return w && w.themeColor ? w.themeColor("panel", card) : palette.window
        if (glass) return Qt.alpha(w.opaqueWindow, 0.55)    // it carries text, so mostly solid; the window's own color (not a tint of gray) so a light theme's pop-up is light
        return kind === "toast" ? palette.toolTipBase : card
    }
    border.width: kind === "dialog" || kind === "toast" ? (glass ? (w.edge ? w.edge(1) : 1) : 1) : (w && w.edge ? w.edge(1) : 1)
    border.color: kind === "menu" ? (menuBorder !== undefined ? menuBorder : w && w.themeColor ? w.themeColor("border", ink(0.18)) : ink(0.18))
                : kind === "panel" ? (w && w.themeColor ? w.themeColor("border", ink(0.14)) : ink(0.14))
                : kind === "toast" ? palette.mid : ink(0.16)

    ThemeSurface { anchors.fill: parent; z: -1; radius: bg.radius; overContent: true; visible: bg.glass }
    // the glass's edge again, above the fill (a fill that is nearly solid would dim it)
    ThemeSurface { anchors.fill: parent; z: 1; radius: bg.radius; lens: true; shown: bg.glass }
    Shadow { z: -2; visible: strength > 0 && (bg.kind !== "dialog" || bg.glass) }
    Sheen { anchors.fill: parent; radius: parent.radius; amount: 0.3; visible: bg.kind === "menu" }

    // while one is up the window keeps a picture of the page for the glass to show
    property bool counted: false
    readonly property bool wantsScene: glass && active
    onWantsSceneChanged: {
        if (!w) return
        if (wantsScene && !counted) { w.sceneUsers++; counted = true }
        else if (!wantsScene && counted) { w.sceneUsers--; counted = false }
    }
    Component.onDestruction: if (counted && w) w.sceneUsers--
}
