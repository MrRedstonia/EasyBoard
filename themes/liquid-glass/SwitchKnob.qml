import QtQuick

// Liquid Glass's switch knob (<replace part="switchKnob">): a white knob at rest. While you hold it or it slides it lifts
// into a clear drop of glass, wider and taller than the knob (taller than the track too), that bends the track (and what is
// behind it) along its rim, and when it stops it settles back into the white knob (like the switches in iOS 26).
// EasyBoard gives it `moving`, `checked` and `track` (the track it sits on); its size is the knob's.
Item {
    id: root
    property bool moving: false
    property bool checked: false
    property var track: null
    // 0 = the white knob, 1 = the drop
    property real t: moving ? 1 : 0
    Behavior on t { NumberAnimation { duration: root.moving ? 150 : 240; easing.type: root.moving ? Easing.OutCubic : Easing.OutBack; easing.overshoot: 0.8 } }

    // A copy of the track (without the knob) for the drop to bend: it sits in the track, invisible, and the drop reads it.
    Rectangle {
        id: trackCopy
        parent: root.track
        z: -1
        visible: false
        width: root.track ? root.track.width : 0
        height: root.track ? root.track.height : 0
        radius: root.track ? root.track.radius : 0
        color: root.track ? root.track.color : "transparent"
    }

    // the white knob grows a little as it turns into the drop, and is gone before the drop is fully there
    Rectangle {
        anchors.centerIn: parent
        width: parent.width * (1 + 0.55 * root.t)
        height: parent.height * (1 + 0.45 * root.t)
        radius: height / 2
        color: "white"
        opacity: 1 - Math.min(1, root.t * 1.4)
        visible: opacity > 0
    }
    Loader {
        anchors.centerIn: parent
        width: parent.width * (1 + 0.55 * root.t)
        height: parent.height * (1 + 0.45 * root.t)
        active: root.moving || root.t > 0.001
        sourceComponent: Item {
            // the drop's body: a hair brighter than what is under it
            Rectangle { anchors.fill: parent; radius: height / 2; color: "#0cffffff"; opacity: root.t }
            Glass { anchors.fill: parent; radius: height / 2; kind: "lens"; source: trackCopy; opacity: Math.min(1, root.t * 1.5) }
        }
    }
}
