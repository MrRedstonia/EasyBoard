import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// A label that wears the theme's text shadow while a background picture is shown: a dark edge around the letters and
// a soft shadow under them (light ones around dark text), so it stays readable on top of the picture. Use it for text
// that sits directly on the page.
Label {
    style: Window.window && Window.window.textShadow ? Text.Outline : Text.Normal
    styleColor: Window.window && Window.window.textShadowColor ? Window.window.textShadowColor : "transparent"
    layer.enabled: !!(Window.window && Window.window.textShadow)
    layer.effect: MultiEffect {
        shadowEnabled: true
        shadowColor: Window.window ? Qt.rgba(Window.window.textShadowColor.r, Window.window.textShadowColor.g, Window.window.textShadowColor.b, 1) : "black"
        shadowOpacity: 1
        shadowBlur: 0.4
        shadowVerticalOffset: 1
    }
}
