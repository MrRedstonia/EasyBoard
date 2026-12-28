import QtQuick
import QtQuick.Controls

// Themed on/off switch with a text label.
Switch {
    id: control
    readonly property bool inUse: hovered || pressed || visualFocus
    // what the track looks like: on while the knob is on its on side (so while you drag it past the middle the color changes
    // at once, without waiting for you to let go)
    readonly property bool lookOn: down && position !== (checked ? 1 : 0) ? visualPosition > 0.5 : checked
    // true once the switch has been on screen for a moment (see EbButton)
    property bool settled: false
    readonly property bool shownIn: visible && !!Window.window
    onShownInChanged: { settled = false; if (shownIn) settleTimer.restart() }
    Timer { id: settleTimer; interval: 250; onTriggered: control.settled = true }

    function ink(a) { return Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, a) }

    implicitHeight: Math.max(34, trackH + 8)
    opacity: enabled ? 1 : 0.45
    spacing: 12
    font.pixelSize: 14

    // The track's size, and the knob's width at rest: EasyBoard's own (44 x 24, a round knob), or what the theme asks
    // for (<controls switchWidth switchHeight switchKnobWidth>).
    readonly property var themeControls: Window.window && Window.window.themed ? Window.window.theme.controls : null
    readonly property real trackW: themeControls && themeControls.switchWidth > 0 ? themeControls.switchWidth : 44
    readonly property real trackH: themeControls && themeControls.switchHeight > 0 ? themeControls.switchHeight : 24
    readonly property real knobW: themeControls && themeControls.switchKnobWidth > 0 ? themeControls.switchKnobWidth : trackH - 6
    // the track's color when the switch is on (<colors switchOn>); "" = the accent
    readonly property string onColor: Window.window && Window.window.themeColor ? Window.window.themeColor("switchOn", "") : ""

    indicator: Rectangle {
        id: track
        x: control.leftPadding
        y: (control.height - height) / 2
        implicitWidth: control.trackW
        implicitHeight: control.trackH
        radius: height / 2
        color: control.lookOn ? (control.onColor !== "" ? control.onColor : palette.highlight.hslLightness > 0.85 ? control.ink(0.38) : palette.highlight)
             : Window.window && Window.window.solid ? Window.window.solid(control.ink(0.20)) : control.ink(0.20)
        // the track fades between its off and on colors (about as long as the knob slides); not while the page
        // is still opening: a value the app sets then just appears
        Behavior on color { enabled: control.settled; ColorAnimation { duration: 420; easing.type: Easing.InOutQuad } }

        // The knob follows your finger / mouse while you drag it (the Switch itself turns the drag into
        // `position`), and slides to the end when you let go.
        Item {
            id: knob
            readonly property var w: Window.window
            readonly property string framePart: w && w.part ? w.part("switchKnob") : ""
            readonly property bool framed: framePart !== "" && !(w && w.sandboxedParts)
            // true while it is held or still sliding
            readonly property bool moving: control.down || slide.running
            x: 3 + control.visualPosition * (track.width - width - 6)
            y: 3
            width: control.knobW
            height: track.height - 6
            Behavior on x {
                enabled: control.inUse && !control.down
                NumberAnimation { id: slide; duration: 160; easing.type: Easing.OutCubic }
            }
            // the plain knob; a theme can draw its own (<replace part="switchKnob">: `moving`, `checked`, `track`)
            Rectangle {
                anchors.fill: parent
                visible: !knob.framed
                radius: height / 2
                color: "white"
                // on a very light accent (a white theme accent) the knob needs an edge to be seen
                border.width: palette.highlight.hslLightness > 0.85 ? 1 : 0
                border.color: control.ink(0.25)
            }
            Loader {
                id: knobLoader
                anchors.fill: parent
                active: knob.framed
                source: knob.framed ? knob.framePart : ""
                Binding { target: knobLoader.item; property: "moving"; value: knob.moving; when: knobLoader.status === Loader.Ready }
                Binding { target: knobLoader.item; property: "checked"; value: control.checked; when: knobLoader.status === Loader.Ready }
                Binding { target: knobLoader.item; property: "track"; value: track; when: knobLoader.status === Loader.Ready }
            }
        }
    }

    contentItem: EbText { 
        text: control.text
        font: control.font
        color: palette.windowText
        verticalAlignment: Text.AlignVCenter
        wrapMode: Text.Wrap
        leftPadding: control.indicator.width + control.spacing
    }
}
