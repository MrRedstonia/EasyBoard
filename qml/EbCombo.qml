import QtQuick
import QtQuick.Controls

// Themed drop-down. Works with a JS array of strings or of objects (+ textRole).
ComboBox {
    id: control

    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    // a menu must not stay open when its page is switched away or hidden
    onVisibleChanged: if (!visible) popup.close()

    property int arrowSize: 16
    property int arrowMargin: 16        // between the arrow and the right edge
    property int textPadding: 14        // between the left edge and the text
    property bool grow: true            // false: no growing under the mouse / sinking when pressed (<controls hoverScale>)
    property bool solid: false          // true: a plain solid drop-down and menu, in every theme (not glass, not see-through)
    readonly property color solidBase: Window.window && Window.window.opaqueWindow ? Window.window.opaqueWindow : palette.window
    property real cornerRadius: -1      // >= 0: this radius instead of the theme's
    property real popupWidth: 0         // a menu wider than the drop-down itself (it ends at the drop-down's right edge)
    property string iconRole: ""        // a picture (a flag) in front of each entry: the role of its URL in the model's objects
    property string buttonIconRole: iconRole   // the same for the button itself, when it should differ
    property bool iconOnly: false       // the button shows only the picture (the menu still shows the names)
    property bool showArrow: true       // false: no arrow (with iconOnly the picture sits in the middle of the button)
    function buttonIconAt(i) { var m = model; return buttonIconRole !== "" && m && m[i] ? m[i][buttonIconRole] : "" }
    function iconAt(i) { var m = model; return iconRole !== "" && m && m[i] ? m[i][iconRole] : "" }
    readonly property font entryFont: shown.font     // the font the entries are drawn in (to measure them)
    // the row of the menu that is lit: under the mouse, or moved to with the keys
    property int hoverRow: -1
    readonly property bool scrollMenu: count * 38 > 228      // more rows than the menu shows (six)
    function choose(i) { currentIndex = i; activated(i); popup.close() }
    function showRow(i) {
        var top = i * 38, view = list
        if (top < view.contentY) view.contentY = top
        else if (top + 38 > view.contentY + view.height) view.contentY = top + 38 - view.height
        view.contentY = Math.max(0, Math.min(view.contentY, view.contentHeight - view.height))
    }
    Connections {
        target: control.popup
        function onOpened() { control.hoverRow = control.currentIndex; Qt.callLater(function () { if (control.currentIndex >= 0) control.showRow(control.currentIndex) }) }
    }
    Keys.onPressed: function (e) {
        if (!popup.visible) return
        if (e.key === Qt.Key_Down || e.key === Qt.Key_Up) {
            hoverRow = Math.max(0, Math.min(count - 1, hoverRow + (e.key === Qt.Key_Down ? 1 : -1)))
            showRow(hoverRow)
            e.accepted = true
        } else if (e.key === Qt.Key_Return || e.key === Qt.Key_Enter || e.key === Qt.Key_Space) {
            if (hoverRow >= 0) choose(hoverRow)
            e.accepted = true
        }
    }
    implicitHeight: 42
    font.pixelSize: 15
    hoverEnabled: true
    // menus fade in and out (<controls menuAnimation="true">); read here, Transitions can't see the window
    readonly property bool menuAnim: !!(Window.window && Window.window.menuAnimation)
    // While its menu is open the drop-down keeps its normal size and doesn't animate: the menu hangs
    // from it, and a drop-down that still grows or shrinks would drag the menu along (it "shifted").
    // a theme can make it grow under the mouse and sink when pressed, like the buttons
    scale: control.grow && Window.window && Window.window.controlScale ? Window.window.controlScale(control.hovered, control.pressed, control.width) : 1
    Behavior on scale { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
    // The menu opens from this invisible, never-moving stand-in for the control at its normal size
    // (it undoes the control's own scale), so the control may grow and sink while the menu stays put.
    Item {
        id: popupAnchor
        anchors.fill: parent
        scale: control.scale > 0 ? 1 / control.scale : 1
    }


    // a drawn triangle, so it is centered exactly (a text glyph sits off-center in its line box)
    indicator: Canvas {
        id: arrow
        visible: control.showArrow
        readonly property color ink: control.ink(0.6)
        width: Math.round(control.arrowSize * 0.75)
        height: Math.round(control.arrowSize * 0.42)
        x: control.width - width - control.arrowMargin
        y: Math.round((control.height - height) / 2)
        opacity: control.enabled ? 1 : 0.4
        onInkChanged: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            ctx.fillStyle = arrow.ink
            ctx.beginPath()
            ctx.moveTo(0, 0)
            ctx.lineTo(width, 0)
            ctx.lineTo(width / 2, height)
            ctx.closePath()
            ctx.fill()
        }
    }

    contentItem: Item {
        implicitWidth: shown.implicitWidth
        implicitHeight: shown.implicitHeight
        Image {
            id: shownIcon
            visible: control.currentIndex >= 0 && String(control.buttonIconAt(control.currentIndex)) !== ""
            x: control.iconOnly && !control.showArrow ? Math.round((control.width - width) / 2) : control.textPadding
            anchors.verticalCenter: parent.verticalCenter
            width: 24; height: 16
            sourceSize: Qt.size(96, 64)
            mipmap: true
            source: control.buttonIconAt(control.currentIndex)
            opacity: control.enabled ? 1 : 0.4
        }
        EbText {
            id: shown
            anchors.fill: parent
            leftPadding: control.textPadding + (shownIcon.visible ? 32 : 0)
            rightPadding: Math.round(control.arrowSize * 0.75) + control.arrowMargin + 6      // room for the arrow
            text: control.iconOnly ? "" : control.displayText
            font: control.font
            color: control.currentIndex < 0 ? control.ink(0.45) : palette.windowText
            opacity: control.enabled ? 1 : 0.4
            verticalAlignment: Text.AlignVCenter
            elide: control.iconRole !== "" ? Text.ElideNone : Text.ElideRight   // a language is always written in full
        }
    }

    background: Rectangle {
        ThemeSurface { anchors.fill: parent; z: -1; radius: parent.radius; control: true; visible: !control.solid }
        radius: control.cornerRadius >= 0 ? control.cornerRadius : Window.window && Window.window.controlRadius ? Window.window.controlRadius(height, 10) : 10
        // the same fill as every other button
        color: control.solid ? Qt.tint(control.solidBase, control.ink(control.pressed ? 0.26 : control.hovered ? 0.2 : 0.15))
             : !Window.window || !Window.window.controlFill ? control.ink(control.hovered ? 0.13 : 0.08)
             : !control.enabled ? Window.window.solid(control.ink(0.05))
             : Window.window.controlFill(control.pressed ? 2 : control.hovered ? 1 : 0)
        border.width: control.visualFocus || control.popup.visible ? (Window.window && Window.window.focusEdge ? Window.window.focusEdge(2) : 2) : (Window.window && Window.window.edge ? Window.window.edge(1) : 1)
        Shadow { z: -2; lift: 3; opacity: strength * 0.6 }
        Sheen { anchors.fill: parent; radius: parent.radius }
        border.color: control.visualFocus || control.popup.visible ? palette.highlight
                    : Window.window && Window.window.themeColor ? Window.window.themeColor("controlBorder", control.ink(0.14)) : control.ink(0.14)
    }

    popup: LiquidPopup {
        animated: control.menuAnim
        parent: popupAnchor
        y: control.height + 4
        width: Math.max(control.width, control.popupWidth)
        x: control.popupWidth > control.width ? control.width - width : 0
        implicitHeight: Math.min(contentItem.implicitHeight + 8, 236)    // six rows
        padding: 4
        rightPadding: control.scrollMenu ? 0 : 4        // the scroll bar sits against the menu's edge
        // The rows are drawn here and not by the ComboBox's own list: that list scrolls to whatever row is
        // under the mouse, which made half-hidden rows jump while hovering them.
        contentItem: Item {
            implicitHeight: list.implicitHeight
            Flickable {
                id: list
                anchors.fill: parent
                clip: true
                implicitHeight: rows.height
                contentHeight: rows.height
                boundsBehavior: Flickable.StopAtBounds
                // the same scroll bar as the Colors menu, so it is clear the list goes on
                ScrollBar.vertical: EbScrollBar { expandOnScroll: false; rightPadding: 1; topPadding: 6; bottomPadding: 6 }
                Column {
                    id: rows
                    // with a scroll bar the rows leave room for it, and sit a little in from the left to look centered
                    width: list.width - (control.scrollMenu ? 8 : 0)
                    Repeater {
                        model: control.popup.visible ? control.count : 0
                        delegate: Item {
                            id: row
                            required property int index
                            readonly property bool lit: control.hoverRow === index
                            width: rows.width
                            height: 38
                            // the row under the mouse: the theme's selection color (<colors selection>), or the same gray as the Colors and Sort menus
                            Rectangle {
                                anchors.fill: parent
                                radius: Window.window && Window.window.controlRadius ? Window.window.controlRadius(height, 8) : 8
                                color: row.lit ? (Window.window && Window.window.themeColor ? Window.window.themeColor("selection", control.ink(0.10)) : control.ink(0.10)) : "transparent"
                            }
                            Image {
                                visible: String(source) !== ""
                                x: 6
                                anchors.verticalCenter: parent.verticalCenter
                                width: 24; height: 16
                                sourceSize: Qt.size(96, 64)     // the picture brings its own rounded corners
                                mipmap: true
                                source: control.iconAt(row.index)
                            }
                            EbText {
                                anchors.fill: parent
                                text: control.textAt(row.index)
                                font: control.font
                                color: row.lit && Window.window && Window.window.themed && Window.window.theme.colors.selection ? palette.highlightedText : palette.windowText
                                elide: Text.ElideRight
                                verticalAlignment: Text.AlignVCenter
                                leftPadding: control.iconRole !== "" ? 40 : 6
                            }
                        }
                    }
                }
            }
            // The clicks are taken here, above the list and not inside it: a list that is still gliding after a wheel turn takes the next
            // click inside it to stop itself, so a row needed two clicks. (The scroll bar's strip is left to the list.)
            MouseArea {
                id: rowsMouse
                anchors.fill: parent
                anchors.rightMargin: control.scrollMenu ? 12 : 0
                hoverEnabled: true
                function rowAt(y) { return Math.max(0, Math.min(control.count - 1, Math.floor((y + list.contentY) / 38))) }
                onPositionChanged: function (m) { control.hoverRow = rowAt(m.y) }
                onClicked: function (m) { control.choose(rowAt(m.y)) }
                Connections {
                    target: list
                    function onContentYChanged() { if (rowsMouse.containsMouse) control.hoverRow = rowsMouse.rowAt(rowsMouse.mouseY) }
                }
            }
        }
        background: EbPopupBackground {
            kind: "menu"
            fill: control.solid ? Qt.tint(control.solidBase, control.ink(0.12)) : undefined
        }
    }
}
