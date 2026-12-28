import QtQuick
import QtQuick.Controls

// A label that wears the theme's text shadow (a thin outline in the shadow color) while a
// background picture is shown. Use it for text that sits directly on the page.
Label {
    style: Window.window && Window.window.textShadow ? Text.Outline : Text.Normal
    styleColor: Window.window && Window.window.textShadowColor ? Window.window.textShadowColor : "transparent"
}
