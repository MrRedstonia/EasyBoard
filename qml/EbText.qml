import QtQuick
import QtQuick.Effects

// Plain text that wears the theme's text shadow (see EbLabel).
Text {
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
