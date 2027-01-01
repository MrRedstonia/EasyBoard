## EasyBoard 0.4.0

### New
- New sound engine: the virtual EasyBoard Mic reacts in about 8 ms instead of 330 ms on Linux, and long sounds stream instead of being decoded up front. Windows and macOS use a smaller audio buffer.
- "Hear yourself": a headphones button (and tray menu item) plays your microphone through your speakers.
- Sounds from video files: open one in the Sound editor and its audio is used. The video is never overwritten, and the temporary audio is deleted when you close it or quit.
- GIFs as tile pictures.
- Ctrl+F jumps to the search field from any page.
- Volumes above 100% show in red.
- Theme sandboxing: themes run in a sandbox that keeps their code away from your files and the rest of EasyBoard.
- `.ebtheme` files: share a theme as one file and double click it to install.
- New theme options, like frosted surfaces and audio levels (see [THEMES.md](https://github.com/MrRedstonia/EasyBoard/blob/main/THEMES.md)).
- Theme Styles: Themes can now include multiple different "styles" bundled in one theme.
- `easyboard --check-theme <file or folder>` checks a theme for problems.
- A custom title bar that uses your system font.
- Auto-update: EasyBoard can download and install new versions by itself.
- Windows: the installer can install for all users.
- The release notes pop up once on the first start after an update.
- A new setup wizard with a welcome, audio device and finish step.
- Choose where you hear sounds: an Output option in Settings and the setup.
- Languages: EasyBoard is now available in 17 new languages. Pick one in Settings, or it follows your system. Themes can be translated too: a theme can give its name, description and style names in other languages (see [THEMES.md](https://github.com/MrRedstonia/EasyBoard/blob/main/THEMES.md)), and the built-in themes are translated. Every text can be changed, and you can add your own language, in the `lang` folder in EasyBoard's data folder (see [LANGUAGES.md](https://github.com/MrRedstonia/EasyBoard/blob/main/LANGUAGES.md)).
- Crash reports: if EasyBoard crashes or stops responding, it saves a report on your computer (`crash-reports` in its data folder), closes itself, and shows the report on the next start. If it happened in the window, EasyBoard goes back to the default theme (it stays installed). Nothing is sent anywhere.

### Changes
- A UI redesign: floating sidebar, picture covers on tiles, dashed Add tile, rounded window corners with a system shadow and a bundled font. The old look is still there as the "Legacy" theme.
- New Liquid Glass theme: A more realistic liquid glass theme with proper light bending and improved dock.
- The built-in glass options are removed from themes (`<glass>` and `glass="true"`). A theme now draws its own glass with code, or uses the new `<frost>` surfaces. Themes that used the old options need updating.
- The Sound editor uses the full window width, opens long files and videos in the background, uses less memory, and renders previews and pitch changes faster.
- The board updates faster, and uses less memory while hidden in the tray.
- The Colors button shows the hidden colors as a colored outline instead of dots.
- The window remembers scale and fullscreen (and position where the system allows it).
- Dropdown menus are now custom: shorter, and they no longer scroll while you hover over them.
- "Add shadows to text" gives a readable dark edge and soft shadow.
- "Use a picture as the background" no longer opens a file picker when switched on.
- Updated the look of the changelog popup.
- The Sound library shows "Powered by Myinstants".
- Linux: sounds, themes and images now live in `~/.local/share/easyboard`; only settings stay in `~/.config/easyboard`. Files are copied, checked, then removed from the old folder, with a migration screen on the first start.
- The About section in Settings sits a bit further down.
- Linux: temporary files (update downloads, dropped pictures, previews) are kept in your own cache folder instead of the shared `/tmp`.

### Fixes
- The Sound library works again, through a caching proxy.
- Windows and macOS: the microphone mix delay no longer creeps up.
- Update checks work on networks where GitHub limits requests.
- Volume sliders move in whole percents.
- The Sound editor no longer freezes on very long songs or videos.
- A settings file that can't be read is kept as a backup, and EasyBoard tells you, instead of silently starting over.
- Linux: "Launch on startup" works when EasyBoard runs as an AppImage.
- Linux: other users on the same computer can no longer send commands to your EasyBoard.
- Terminal volume commands refuse values that aren't numbers (`nan` used to wipe the settings).
- Windows: sounds from the library with names like Con or Nul can be downloaded.
- Hotkeys react the moment you press them, instead of up to a tenth of a second later.
- Windows: the mute watcher and app routing no longer stop working if EasyBoard starts within a minute of the computer booting.
- Sound library downloads over 25 MB are refused with a message, instead of being saved cut off.
