import QtQuick

// Plain text that wears the theme's text shadow (see EbLabel).
Text {
    style: Window.window && Window.window.textShadow ? Text.Outline : Text.Normal
    styleColor: Window.window && Window.window.textShadowColor ? Window.window.textShadowColor : "transparent"
}
