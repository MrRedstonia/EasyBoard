## EasyBoard 0.3.1

### New
- Right-click a sound for a menu: Edit, Rename and Delete.
- Save in the Sound editor asks before overwriting the original file.
- Theme cards show a short description, and built-in themes come first.
- Theme zips with JavaScript ask before installing and show the author's reason; installed ones are marked JS.
- The AppImage updates with tools like Gear Lever or AppImageUpdate, downloading only what changed.
- Themes can set `activeIconColor`, keeping the sidebar's open page readable on any highlight.
- Themes can set the sidebar font: `font`, `fontFile`, `fontSize` and `fontWeight`.
- Theme QML can see what's playing and how loud: `soundPlaying`, `playing` and `soundLevel`.
- Themes can add a `playingBadge`: an animation on a tile's picture while it plays, with its level.
- THEMES.md lists every icon name and its button.
- Windows: the installer can add EasyBoard to PATH, so `easyboard` works in a terminal.
- macOS: the first-run setup can install the `easyboard` command for Terminal.

### Changes
- macOS: no Dock icon while EasyBoard only runs in the menu bar.
- "Start minimized" is now "Start minimized on startup": opening EasyBoard yourself always shows the window.
- Fewer tooltips: the ones that repeated a button's label are gone.
- A theme's remove button (✕) is now in its preview's top-right corner.

### Fixes
- Linux: fixed drag & drop of pictures from certain websites and search engines.
- A dropped picture that can't be used shows why again.
- Windows and macOS: audio recovers after unplugging headphones, a headset or the microphone, and after
  sleep. EasyBoard follows output switches and finds VB-Cable installed while it runs.
- Linux: no more `pactl` running several times a second in the background.
- Volume and background picture sliders no longer save the settings on every movement.
- Changing a volume or hotkey no longer rebuilds every Soundboard tile.
- Switches and Soundboard tiles no longer visibly slide into place when a page opens or the theme changes.
- macOS: the app icon is the same size as other apps' icons.
- macOS: commands like `easyboard -p 01` reach EasyBoard again after it was restarted.
- EasyBoard closes more cleanly.
