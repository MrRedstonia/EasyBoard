# Making an EasyBoard theme

A theme is a folder with a `theme.xml` in it, plus any pictures, fonts, icons and QML files it uses.
Themes live in the `themes` folder inside EasyBoard's data folder:

| System  | Themes folder |
|---------|---------------|
| Linux   | `~/.local/share/easyboard/themes/` |
| Windows | `%LOCALAPPDATA%\EasyBoard\themes\` |
| macOS   | `~/Library/Application Support/com.MrRedstonia.EasyBoard/themes/` |

The Themes page links to the folder ("themes folder" in the text at the top).

**Installing a theme**
* Double-click an `.ebtheme` file (EasyBoard is set up to open them: the installer, the packages and the
  app bundle register the file type, and on Linux EasyBoard does it itself the first time it runs). EasyBoard
  opens on the Themes page and asks if you want to install it.
* Or click **+** on the Themes page (or drop the file onto the page) and choose an `.ebtheme` file. It holds
  `theme.xml` at the top or inside one folder. The theme is unpacked into the themes
  folder; an installed theme with the same `id` is replaced by the new version. A theme that unpacks to
  more than 200 MB is refused.
* Or copy the theme's folder into the themes folder yourself. It shows up the next time you open the
  Themes page.

> [!WARNING]
> **Installing a theme from someone else comes with security risks.** (The Themes page shows this warning in a red box at the top, and themes can't be installed until you tick "I understand the risks". After that you can close it with its X.) A theme is more than pictures and colors:
> it can contain code. By default that code runs in a sandbox (see below), which keeps it away from your files
> and the internet, but a theme can ask to run outside it. EasyBoard then shows a warning and only installs it if you
> agree, and such a theme can do anything you can. Only install themes from people you trust, and read
> that warning. If you
> still want it, make sure its code is safe first: a theme file is a zip archive, so open it and read its `.qml`
> and `.js` files (or ask someone you trust to) before you install it.

**While a theme is in use**, Settings > Appearance turns off "App follows system theme", "Tint the app
with the accent color" and "Use a picture as the background": the theme decides those. Pick **Default**
on the Themes page to go back to EasyBoard's own look.

**Built-in themes** (Kitty, Liquid Glass, OLED, Starry Night) carry a `.builtin` file. EasyBoard rewrites them
when it is updated. To change one, copy its folder under a new name and edit the copy (or delete the
`.builtin` file, so EasyBoard leaves that folder alone from then on).

> [!NOTE]
> A theme's QML and JavaScript run in a **sandbox** by default: they can draw and animate, and read what
> EasyBoard shows them (the playing sounds, the colors), but they can't read your files, use the network
> or reach EasyBoard itself. A theme that needs more can turn the sandbox off (see
> [`<sandbox>`](#sandbox--turn-the-sandbox-off)). Only those themes get a warning: EasyBoard asks before
> installing one from a theme file and marks it with an open padlock on the Themes page.

---

## theme.xml

```xml
<?xml version="1.0" encoding="UTF-8"?>
<theme name="Ocean" id="yourname.ocean" author="Your name" version="1.0" description="Calm blue waves, with a little foam."
       thumbnail="thumbnail.png">

  <!-- dark="true" for a dark theme (text, borders and shading follow it) -->
  <colors dark="true" accent="#3fb6ff" window="#0b1a2a" text="#e6f3ff" ... />

  <font family="Nunito" file="fonts/Nunito.ttf" size="14"/>

  <background color="#0b1a2a" image="waves.jpg" mode="behind" blur="0.2" opacity="1" brightness="0.8"/>

  <sidebar position="left" width="50" expandedWidth="190" radius="12" iconSize="26"/>
  <layout radius="18"/>
  <animations speed="1"/>

  <tiles radius="18" glyph="♥" glyphSize="56" glyphOpacity="0.35"/>
  <tilecolor name="red" primary="#FC3232" secondary="#F25959"/>

  <icon name="home" file="icons/home.svg"/>
  <hide element="board.stop"/>
  <order area="sidebar" items="toggle, board, library, studio, routing, |, themes, settings"/>
  <element slot="background" file="Waves.qml"/>
</theme>
```

Everything except `<theme name="...">` is optional (add an `id` too if you share the theme); what a theme leaves out keeps EasyBoard's normal look.
File paths are relative to the theme folder and can't point outside it.

### `<theme>`
| Attribute     | Meaning |
|---------------|---------|
| `name`        | Name on the Themes page. |
| `id`          | Recommended. A short name that belongs to your theme alone, like `liquidglass`, `mrredstonia.liquidglass` or `com.mrredstonia.liquidglass` (3 to 64 lowercase letters, digits, dots, dashes and underscores). EasyBoard goes by it when installing: if a theme with the same `id` is already installed, the new version **replaces** it (whatever its folder is called), and a different `id` is a different theme. Keep the same `id` for every version, and put your own name in it so it doesn't conflict with someone else's. |
| `author`      | Shown under the description: `author="EasyBoard"` shows as "by EasyBoard". Leave it out to show no author. |
| `version`     | Your own version number (`1.2`, `2.0.1`, anything). It shows next to the author on the theme's card as "v1.2". Built-in themes don't show one. |
| `description` | A short description, shown under the name. The card shows two lines at most and ends longer ones with "…", so keep it to about 60 characters. |
| `thumbnail`   | A picture for the theme's card on the Themes page (about 480×240, shown with rounded corners). Without it, a small sketch of the app is drawn from the theme's colors. `preview` works too. |

### `<translation>` – the theme's texts in other languages
The name, the description and the names of the theme styles are the only texts EasyBoard shows for a theme. Give them in
other languages with one `<translation>` per language; people who use EasyBoard in that language see them instead of the
plain `name`, `description` and `<style name>` (which stay as the fallback, for every other language):

```xml
<theme name="Ocean" id="yourname.ocean" description="Calm blue waves, with a little foam.">
  <styles>
    <style id="light" name="Light"/>
    <style id="dark"  name="Dark" file="dark.xml"/>
  </styles>
  <translation lang="de" name="Ozean" description="Ruhige blaue Wellen mit etwas Schaum.">
    <style id="light" name="Hell"/>
    <style id="dark"  name="Dunkel"/>
  </translation>
  <translation lang="ja" description="穏やかな青い波と、少しの泡。"/>
</theme>
```

* `lang` is a language of EasyBoard's Language setting: `bg`, `da`, `de`, `es`, `fr`, `it`, `ja`, `ko`, `nl`, `pl`,
  `pt_BR`, `ru`, `sv`, `tr`, `uk` or `zh_CN` (or the full locale: `de_DE`; `pt-BR` and capital letters work too). A
  translation for `pt` is used for any Portuguese; one for `pt_BR` wins for Brazilian Portuguese. English is the plain
  `name` and `description`.
* Every part is optional: a `<translation>` without a `name` keeps the plain name. A `<style>` in it is matched by `id`.
* Put the `<translation>` elements in `theme.xml` (not in a style's file).
* Code in your own QML files can read the language in use as `Window.window.language` (the locale, `"en_US"`,
  `"de_DE"`, `"pt_BR"`, ...), also inside the sandbox, to show its own texts in that language.
* `easyboard --check-theme` lists the languages a theme is translated into.

### `<styles>` – theme styles: a light and a dark version (or more)
A theme can offer **theme styles**: versions of itself that share most of their files, for example a light and a
dark one. On the Themes page a theme with more than one style gets a drop-down in the corner of its card;
the choice is remembered for each theme.

```xml
<theme name="Ocean" id="yourname.ocean" ...>
  <styles>
    <style id="light" name="Light"/>                      <!-- no file: theme.xml itself -->
    <style id="dark"  name="Dark" file="dark.xml"/>       <!-- theme.xml with dark.xml laid over it -->
  </styles>
  <colors dark="false" window="#eef4fa" text="#10202e" ... />
  ...
</theme>
```

`dark.xml` is a small theme file with only what is different:

```xml
<theme>
  <colors dark="true" window="#0b1a2a" text="#e6f3ff" base="#12263a"/>
  <tilecolor name="default" primary="#17324d" text="#e6f3ff"/>
</theme>
```

How a style is laid over `theme.xml`:
* Attributes of an element win over the same element's attributes in `theme.xml`; attributes the style
  leaves out stay as they are. So `<colors dark="true" window="#0b1a2a"/>` changes only those two colors.
* Elements that come in several (`<tilecolor name>`, `<icon name>`, `<replace part>`, `<order area>`,
  `<hide element>`) are matched by that name, so a style can change one tile color.
* If the style has any `<element>`, they **replace** the theme's own elements.
* Anything else the style mentions that `theme.xml` doesn't is added.
* The style's own `<styles>` is ignored. `file` is a path inside the theme folder.

The first `<style>` is the default. Your QML can read the dark / light state as `Window.window.isDark`
(the Liquid Glass background does, to draw itself in light or dark grays).

| Attribute (`<style>`) | Meaning |
|-------------------------|---------|
| `id`   | Short name used to remember the choice (letters and digits). |
| `name` | Shown in the drop-down. |
| `file` | The style's xml file in the theme folder; leave it out for `theme.xml` itself. |

### `<colors>`
Colors are `#rrggbb`, or `#aarrggbb` with transparency in front (`#80ffffff` = half-transparent white). In `<colors>` and
`<sidebar>`, the word `system` stands for the system's accent color.

| Attribute         | Used for |
|-------------------|----------|
| `dark`            | `true` / `false`: the theme is dark or light. |
| `accent`          | Selected things, highlighted buttons, sliders, links. |
| `highlightedText` | Text on the accent color. |
| `window`          | Base color of the window, cards and pop-ups. |
| `background`      | The window's own background (defaults to `window`). |
| `text`            | All text and icons. |
| `base`            | Text fields and lists. |
| `button`          | Qt's button color (used by a few built-in controls). |
| `control`         | Fill of EasyBoard's buttons and drop-downs (slightly lighter on hover, darker when pressed). |
| `controlBorder`   | Border of buttons, drop-downs and the Colors button. |
| `border`          | Other borders: tiles, the big boxes and the menus. |
| `selection`       | The row under the mouse in drop-down menus (default: the accent); with `<controls surface="true">` also the fill of highlighted buttons. |
| `menu`            | Background of drop-down menus and tooltips (give it some transparency over a `surface` part). |
| `switchOn`        | The track of an on / off switch that is on (default: the accent, or a gray when the accent is nearly white). |
| `scrollbar`       | The scroll bar handle (its alpha is the resting one; hovering and dragging make it stronger). Default: the text color. |
| `glyph`           | Color of icons and small glyphs that would otherwise use the text color (undo / redo, speaker, `+`, `✕`, the crop handles' ridges, …). |
| `sidebar`         | The sidebar. |
| `panel`           | The add / edit sound panel. |
| `board`           | The big boxes on the Soundboard, App routing and Themes pages. |
| `tooltip`         | Tooltips. |

### `<font>`
| Attribute | Meaning |
|-----------|---------|
| `file`    | A `.ttf` / `.otf` file in the theme, used for the whole app. |
| `family`  | A font installed on the computer (used when there is no `file`). `system` is the computer's normal text font, which is what EasyBoard 0.3 used (EasyBoard's own look uses the bundled Assistant). |
| `size`    | Base text size in pixels. Titles and some labels keep their own sizes. |
| `titleWeight` | Weight of the page titles, 100 to 900 (default: a light 300, as in EasyBoard 0.3; EasyBoard's own look uses 700). |
| `titleFamily` | Font of the page titles (default: the theme's text font). `Nunito` is the rounded font EasyBoard's own look uses for its titles; it comes with EasyBoard. |

Check a font's license before you share it in a theme.

### `<background>`
| Attribute    | Meaning |
|--------------|---------|
| `color`      | Background color (same as `background` in `<colors>`). |
| `image`      | A picture. |
| `mode`       | `board`: only inside the Soundboard's box ("In soundboard section only"). `behind` (default, "In the background"): behind the pages; the sidebar, panel and every control (buttons, fields, switches, sliders, …) stay solid. `all` ("Behind UI elements"): also behind the sidebar, panel, controls, menus and pop-ups (give them see-through colors in `<colors>`). |
| `blur`       | 0 to 1. |
| `opacity`    | 0 to 1. |
| `brightness` | 0 to 2 (1 = unchanged). |
| `textShadow` | `true`: a dark edge and a soft shadow around all text (light ones around dark text), for reading on top of a busy background. |

### `<window>` – see-through, with the system blurring behind it
```xml
<window blur="true" opacity="0.15"/>
```
| Attribute | Meaning |
|-----------|---------|
| `blur`    | `true`: the window becomes see-through, and the system blurs what is behind it (your desktop and the windows under EasyBoard), like frosted glass. |
| `opacity` | 0 to 1 (default 0.6): how solid the window's own background (`background` in `<colors>`, and the title bar) is while the blur is on. Your `<element slot="background">` is drawn on top of it as usual. |

EasyBoard can't read what is behind its own window; the system does the blur, and only where it can: **KDE Plasma** (Wayland and X11, with the *Blur* desktop effect on), **Windows 11** (22H2 or newer) and **macOS**. Everywhere else the window simply
stays solid, so a theme with this looks fine, just not see-through. A theme can tell which it is: **`Window.window.windowBlurActive`** is
`true` while the system blurs behind the window. Use it to draw differently: *Liquid Glass*'s **Translucent** style (`translucent.xml`, which sets `<window blur="true">`) stops drawing its drifting shapes (what is behind the window is its
background then), and its glass stops redrawing the background (that would make the window solid again),
adding only its rim of light. The window background and the title bar follow `opacity` by themselves, and the
editor panel's glass stays mostly solid, so text on it stays easy to read. Other glass (menus, buttons, tiles) is just
its rim over whatever fill you give it in `<colors>`: give `menu` and the like enough opacity to read on.

### `<frost>` – frosted surfaces, with no code
```xml
<frost blur="0.6" tint="#26ffffff" saturation="0.2" brightness="0" rim="#33ffffff"/>
```
EasyBoard draws what is behind a surface (the window's background, and for menus and dialogs the page too) blurred,
then tinted, cut to the surface's rounded corners. It needs **no code**, so it works with the sandbox on and
people install it without a warning. Give the surfaces see-through colors in `<colors>` (`sidebar`, `panel`, `board`)
and a background with some detail to show through (`<background mode="all"/>`); `surface="true"` on `<controls>` and
`<tiles>` puts it under buttons, drop-downs, fields and tiles too, as with a `surface` part.

| Attribute    | |
|--------------|---|
| `blur`       | 0 to 1 (default 0.5): how much it is blurred. |
| `tint`       | A color laid over the blurred picture (default none). Use alpha: `#26ffffff` is white at 15%. |
| `saturation` | -1 to 1 (default 0.15): more or less color in what is behind. |
| `brightness` | -1 to 1 (default 0). |
| `rim`        | A thin outline around the surface (default none). |

A theme's own `<replace part="surface">` wins over `<frost>`, and the dock's moving lens (see below) only exists with a
`surface` part of your own. A `surface` part is code that sees the window's background, which the sandbox
can't allow, so a theme with one has to turn the sandbox off; `<frost>` is the way to get frosted surfaces in the sandbox.

### Surfaces – draw your own, as code (glass, for example)
EasyBoard has no glass, blur or frost settings: a theme that wants a special surface draws it itself, with a QML
file and maybe a small shader, and EasyBoard only makes a few things available. *Liquid Glass* does exactly this: read its
`Glass.qml`, `PictureGlass.qml` and `glass.frag.qsb` (in the theme's folder) as the working example.

**`<replace part="surface" file="Glass.qml"/>`** puts your file under every big surface (the dock, the
panels, the boxes, the menus, the tooltips and the scroll bar handles). Give those surfaces see-through
colors in `<colors>` (`sidebar`, `panel`, `board`), and a background with some detail to show through
(`<background mode="all"/>`). Add `surface="true"` to `<controls>` and `<tiles>` to have it under every
button, drop-down and field, and under every tile too.

Everything that pops up over the page gets it as well: drop-down and context menus, dialogs, the Add / Edit sound
panel and the notification at the bottom. They are rounded like the theme's other boxes (`<layout radius>`), and
your part is told it sits above the page (`property bool overContent`, true: cut its piece out of
`Window.window.backdrop` plus the page, which EasyBoard keeps as a picture while one is up: `property Item backdrop`
and `property real backdropMargin` are set for you). Dialogs and the notification are mostly solid (about 60% opaque), as they carry
text; menus use `menu` from `<colors>`, the Add / Edit panel `panel`. A glass can blur the page in the middle and
still bend it sharply along the rim: give the shader both the blurred and the sharp picture (`glass.frag` has `srcSharp`
and `sharpEdge` for it).

EasyBoard gives your file:
* `property real radius` and `property string kind` (`"surface"`, `"control"`, `"tile"` or `"lens"`): the corner
  radius and the kind of surface it sits under. A `"lens"` is a small clear drop that lifts out of something (the dock's
  moving circle, a switch's knob) or the edge laid over a pop-up's fill: draw only its edge and nothing in the middle, so
  what is under it shows through. A lens may also get `property Item source`: an item behind it (the dock's row of buttons,
  a copy of a switch's track). Then draw a real lens: cut a piece of that item out with a second `ShaderEffectSource`,
  lay it over the backdrop's piece, and bend both along the rim (`Glass.qml` does, with `glass.frag`).
* `Window.window.backdrop`: a picture of the window's background, kept up to date (about 30 times a second),
  and `Window.window.backdropMargin`: how many pixels it reaches past the window on every side. Cut your own
  piece out of it with a `ShaderEffectSource` (`sourceItem: Window.window.backdrop`, a `sourceRect`) and draw
  it however you like: blurred, bent, tinted. Where your item is in the window, and how much it is scaled, is up
  to your file to follow (`mapToItem(null, ...)`, see `Glass.qml`).
* `Window.window.isDark`, for a dark style.

**`<replace part="pictureFrame" file="PictureGlass.qml"/>`** draws the picture of a tile (not with the
`cover` picture style) yourself: you get `property Item source` (the picture, already cut to its rounded
shape) and `property real radius`. Use a `ShaderEffectSource` with `hideSource: true` to draw it in your own way.

Shaders are `.qsb` files in your theme's folder (compile a Vulkan-style GLSL file with Qt's `qsb` tool:
`qsb --qt6 -o glass.frag.qsb glass.frag`), and a `ShaderEffect` finds them by their relative path.

The scroll bar handle, the tooltip, the name under a tile and the borders are yours to style too:
`<colors scrollbar>` (its alpha is the resting one), `<replace part="tooltip">`, `<replace part="tileLabel">`
(you get `radius` and `dim`) and `<controls borders="false">` (no borders on controls, boxes and menus, and
none for focus / selection). Liquid Glass sets all of them.

A `surface` part needs a theme that isn't sandboxed (built-in, or with the sandbox off): the sandbox can't see
the window's background.

Surfaces cost a little GPU time each; keep animated backgrounds simple.

### `<sidebar>`
| Attribute       | Meaning |
|-----------------|---------|
| `position`      | `left`, `right`, or `bottom`: no sidebar, but a floating dock along the bottom (the pages in one round pill, the expand button as its own round button beside it). |
| `width`         | Width when collapsed, 40 to 120 (default 50). |
| `expandedWidth` | Width when expanded, 120 to 400 (default 190). |
| `radius`        | Corner radius of the sidebar buttons, 0 to 20. |
| `iconSize`      | Icon size, 12 to 36 (default 26). |
| `iconColor`     | Color of the sidebar / dock icons and page names (default: the text color). |
| `activeColor`   | Fill behind the open page's button (default: the accent). |
| `activeIconColor` | Color of the open page's icon and name, so they stay readable on `activeColor` (default: `iconColor`). `system`: the user's own accent color (also used for switched-on round buttons next to the dock). |
| `font`          | Font of the page names: the name of an installed font, or of the one `fontFile` loads (default: the app's font). |
| `fontFile`      | A font file in the theme folder for the page names (`.ttf` / `.otf`). |
| `fontSize`      | Size of the page names in pixels (default 14). |
| `fontWeight`    | Weight of the page names, 100 (thin) to 900 (black); 400 is normal, 700 bold. |
| `hoverColor`    | Fill under the mouse. |
| `hoverScale`    | 1 to 1.5: buttons grow this much under the mouse (default 1). |
| `tooltips`      | `false`: no tooltips on the sidebar / dock buttons. |
| `labels`        | `false`: never show page names next to the icons; the sidebar / dock always stays collapsed. (Hiding `sidebar.toggle` does the same.) `below` (with `position="bottom"`): every dock button has its page's name under the icon, like iOS's tab bar (Home, Editor, Library, Routing, Themes, Settings); the dock is a bit taller, and `fontSize` / `fontWeight` / `font` style the names (default: 11 px, medium). |
| `slide`         | `true` (dock): one circle marks the open page and slides over, stretching like a drop of liquid, when you open another. |

### `<layout>`
| Attribute | Meaning |
|-----------|---------|
| `radius`  | Corner radius of the big boxes (Soundboard, App routing, Themes). |
| `windowRadius` | Corner radius of the window itself in pixels (0 = square). Without it the window has EasyBoard's own softly rounded corners, like the default look. Not applied while the window is maximized. |
| `search`  | `center`: the Soundboard's search field sits in the middle of the header. |
| `pageWidth` | Width of the Sound editor and App routing pages: `full`, or a maximum in pixels (default 920). |
| `dockButtonGap` | With `boardButtons="dock"`: the visible space between those round buttons, in pixels (0 to 60, default 24). |
| `pageAlign` | `left` (default) or `center`: where those pages sit when they're narrower than the window. |
| `boardButtons` | `dock`: with `<sidebar position="bottom">`, Loop / Stop / Hear yourself become round glyph buttons in the bottom-left corner, next to the dock. |
| `editorButtons` | `dock`: with `<sidebar position="bottom">`, the Sound editor's Preview / Reset / Loop buttons sit left of the dock, as round glyph buttons in the same size and places as the Soundboard's buttons there (`boardButtons="dock"`; `dockButtonGap` spaces them), and the format / Save as Copy / Save buttons right of it, fixed, instead of at the bottom of the scrolling page. |
| `design` | `classic` (default): EasyBoard 0.3's layout (sidebar against the window's edge, 32 px page margins); `modern`: the new look's layout: a rounded sidebar floating 16 px from the edges, one 16 px spacing everywhere, 34 px titles, cover tiles' fixed size. Needs `<sidebar position="left">` (the default); the sidebar's `width` / `expandedWidth` are then fixed. |
| `boardButtonStyle` | `text` (default): "Loop Sounds" and "Stop All Sounds" as text buttons; `glyph`: small square buttons with a loop, headphones and stop glyph (the new look) (the Sound editor's buttons are not affected: they keep their words, or with `editorButtons="dock"` become the round buttons next to the dock). |

### `<controls>`
| Attribute | Meaning |
|-----------|---------|
| `radius`  | Corner radius of buttons, drop-downs, text fields and the small square buttons; `999` makes them fully round. |
| `surface` | `true`: the theme's `surface` part under every button, drop-down and field too, not only the big surfaces. |
| `borders` | `false`: no borders on controls, boxes and menus, and no highlight border for focus, selection or open drop-downs. |
| `hoverScale` | 1 to 1.2: controls and text fields grow this much under the mouse (wide ones a little less). |
| `pressScale` | 0.8 to 1: controls sink to this size while pressed. |
| `hiddenColors` | How the Colors filter shows hidden colors: `dots` (default) a dot for each hidden color inside the button, or `border` (the new look) the hidden colors blended around the button's outline. |
| `switchWidth`, `switchHeight` | The on / off switches' track in pixels (default 44 × 24). |
| `switchKnobWidth` | The knob's width at rest (default: round, as tall as the track minus 6). A wider one is a pill, like a switch in iOS. |
| `menuAnimation` | `true`: menus open like a drop of liquid (they fall open from the top, stretch a touch past their size and spring back, while fading in) and fade out. |

### `<depth>` – a raised, 3D look
| Attribute | Meaning |
|-----------|---------|
| `shadow`  | 0 to 1: soft shadows under tiles, boxes, menus, buttons, fields and the dock. |
| `sheen`   | 0 to 1: light on top of them (bright at the top, fading down) with a thin bright inner edge. |
| `waveShadow` | 0 to 1: a drop shadow under the lines of the sound editor's waveform (for light backgrounds). |

### `<animations>`
| Attribute | Meaning |
|-----------|---------|
| `speed`   | 1 = normal, 2 = twice as fast, 0.5 = half as fast, 0 = no animation. Applies to EasyBoard's own transitions (like the sidebar) and is available to your QML as `Window.window.animSpeed`. |

### `<tiles>` and `<tilecolor>` – sound tiles
`<tiles>` sets how every sound tile looks:

| Attribute      | Meaning |
|----------------|---------|
| `radius`       | Corner radius of the tiles (default 18). |
| `pictureStyle` | `inset` (default): the picture is a square with a margin inside the tile, the name below it; `cover` (the new look): the picture fills the top of the tile and fades into the tile's color, with the name on that. |
| `addStyle`     | `solid` (default): the "Add sound" tile has a thin solid outline; `dashed`: a thicker dashed one. |
| `glyph`        | Text shown on a sound without a picture (default `♪`); any character or emoji. |
| `glyphFile`    | A picture (SVG, PNG, …) to show instead of the text glyph. |
| `glyphSize`    | Size of the glyph in pixels (default 64). |
| `glyphOpacity` | 0 to 1 (default 0.35). |
| `uniform`      | `true`: every tile looks like a tile without a color (`<tilecolor name="default">`), whatever color the sound has. |
| `surface`      | `true`: the theme's `surface` part under every tile too. |
| `align`        | `left` (default) or `center`: where the columns of tiles sit in the Soundboard's box. |
| `width`        | Tile width in pixels, up to 360 (default 190); the height follows. |
| `pictures`     | `false`: no picture square on the tiles, just the name (shorter tiles). |
| `gifs`         | When a GIF picture on a tile plays: `playing` (default: while its sound plays, resting on its first frame otherwise), `always`, `hover` (while the mouse is over the tile) or `never`. |
| `ids`          | `false`: never show the sound IDs on the tiles, whatever the setting says. |
| `hoverScale`   | 1 to 1.3: tiles grow this much under the mouse. |
| `editButton`   | `false`: no pencil on hover (right-click still edits). |
| `selectButton` | `false`: the round select button doesn't appear on plain hover (it still shows while you're selecting). |

`<tilecolor>` restyles one of the tile colors you can pick for a sound (one element per color). The sound
keeps its color; the theme only decides how that color looks.

| Attribute   | Meaning |
|-------------|---------|
| `name`      | `default` (sounds without a color), `red`, `orange`, `yellow`, `green`, `teal`, `blue`, `purple`, `magenta`, `pink`, `lightgreen`, `lightblue`. |
| `primary`   | The tile itself. Also used for the color's dot in the editor and in the Colors filter. |
| `secondary` | The square behind the picture / glyph. |
| `text`      | The sound's name and glyph. |
| `progress`  | The playing progress bar. |
| `label`     | The pill behind the sound's name. |
| `chip`      | The small pills on the picture (ID, loop, hotkey). |

```xml
<tilecolor name="red" primary="#FC3232" secondary="#F25959" text="#ffffff"/>
<tilecolor name="default" primary="#33ffffff" secondary="#22ffffff"/>
```

### `<order>` – reorganize
`<order area="..." items="a, b, c"/>` puts the items of an area in your order. Items you leave out
keep their usual order after yours (hide them with `<hide>` instead).

| Area           | Items (default order) |
|----------------|-----------------------|
| `sidebar`      | `@top, toggle, board, studio, library, routing, themes, \|, @bottom, settings` |
| `boardHeader`  | `title, search, colors, sort` |
| `boardButtons` | `loop, stop, \|` |

`|` is a stretchy gap: in the sidebar everything after it sits at the bottom; under the board,
`|, stop, loop` moves the buttons to the right. `@top` and `@bottom` are where your `sidebarTop` and
`sidebarBottom` elements go.

### `<replace>` – draw your own version of a part
`<replace part="..." file="Something.qml"/>` draws your QML file instead of one of EasyBoard's parts.
EasyBoard gives your file the values in the last column (declare them as properties to use them).

| Part               | What it replaces | Your file gets |
|--------------------|------------------|----------------|
| `spinner`          | The loading circle (Sound library: playing, reverting) | – (it is only shown while loading) |
| `downloadProgress` | The download bar in the Sound library | `property real progress` (0 to 1) |
| `soundId`          | The ID pill on the Soundboard's tiles (set its own `implicitWidth` / `implicitHeight`) | `property string text` |
| `tileGlyph`        | The glyph on sounds without a picture | `property color color`, `property bool playing` |
| `tileProgress`     | The playing progress bar under a tile | `property real progress`, `property color color` |
| `playingBadge`     | Nothing: it is drawn over a tile's picture square while its sound plays (on tiles with and without a picture), and removed when it stops | `property bool playing`, `property real level` (how loud the sound is right now, 0 to 1), `property real progress` (0 to 1), `property color color`, `property bool hasPicture`, `property real radius` (the picture's corner radius) |
| `surface`          | The glass under every big surface (and under controls / tiles with `surface="true"`): see [Glass](#surfaces--draw-your-own-as-code-glass-for-example) | `property real radius`, `property string kind` |
| `pictureFrame`     | Nothing: it is drawn over a tile's picture and takes it over (not with the `cover` picture style) | `property Item source`, `property real radius` |
| `switchKnob`       | The knob of every on/off switch (its size is the knob's: see `switchKnobWidth` in `<controls>`; the track stays as it is). EasyBoard moves it, also while you drag it. It may draw outside its size (a lens that lifts out of the track) | `property bool moving` (held or sliding), `property bool checked`, `property var track` (the track under it: `color`, `width`, `height`, `radius`) |
| `tileLabel`        | The pill behind the name under a tile | `property real radius`, `property bool dim` |
| `tooltip`          | Every tooltip in the app (set its own `implicitWidth` / `implicitHeight`; it draws the whole tooltip, text included) | `property string text` |

```qml
// a progress bar made of dots
import QtQuick
Row {
    property real progress: 0
    property color color: "white"
    spacing: 3
    Repeater {
        model: 12
        Rectangle { width: 5; height: 5; radius: 2.5; color: (index + 1) / 12 <= progress ? parent.color : "#33ffffff" }
    }
}
```

```qml
// playingBadge: three bars in the corner that jump with the sound
import QtQuick
Item {
    property real level: 0
    property color color: "white"
    Row {
        anchors.right: parent.right; anchors.bottom: parent.bottom; anchors.margins: 8
        spacing: 3
        Repeater {
            model: 3
            Rectangle {
                anchors.bottom: parent.bottom
                width: 5; radius: 2.5; color: parent.parent.color
                height: 4 + 22 * level * [0.7, 1, 0.5][index]
                Behavior on height { NumberAnimation { duration: 100 } }
            }
        }
    }
}
```

### `<icon>` – replace an icon
`<icon name="..." file="..."/>`, one per icon. SVGs that draw with `currentColor` are recolored to
match the text (and to stay readable on a highlighted button); other pictures are shown as they are.

Use exactly these names; other names are ignored.

| Name         | Icon |
|--------------|------|
| `home`       | Sidebar / dock: Soundboard |
| `studio`     | Sidebar / dock: Sound editor |
| `library`    | Sidebar / dock: Sound library |
| `routing`    | Sidebar / dock: App routing |
| `themes`     | Sidebar / dock: Themes |
| `settings`   | Sidebar / dock: Settings |
| `chevron`    | The arrow that expands the sidebar |
| `loop`, `stop` | "Loop Sounds" and "Stop All Sounds", when they are glyph buttons (`boardButtonStyle="glyph"`); `loop` is also the Sound editor's Loop button next to the dock (`editorButtons="dock"`; `play`, `pause` and `revert` are its Preview and Reset glyphs) |
| `play`, `pause` | Sound editor: Preview (and, while it plays, pause), as a glyph button |
| `speaker`, `muted` | Settings: the mute buttons of the volume sliders (sound on / muted) |
| `undo`, `redo` | Sound editor: undo and redo |
| `braceopen`, `braceclose` | Sound editor: make the crop start / end at the playhead |
| `backspace`  | The "Clear" buttons (a sound's file, the Sound editor's file, the background picture) |
| `revert`     | Sound library: revert a sound to its original version; Sound editor: Reset, as a glyph button |
| `tray`       | The tray / menu bar icon |

### `<hide>` – hide parts of the app
`<hide element="..."/>`, one per element:

| Element            | What it hides |
|--------------------|---------------|
| `sidebar.toggle`   | The arrow that expands the sidebar. |
| `sidebar.board`, `sidebar.studio`, `sidebar.library`, `sidebar.routing`, `sidebar.themes`, `sidebar.settings` | A page's sidebar button. (Hiding `sidebar.themes` leaves no way back to the Themes page except editing the config.) |
| `board.title`      | The "Soundboard" title. |
| `board.search`     | The search field. |
| `board.colors`     | The color filter. |
| `board.sort`       | The sort menu. |
| `board.loop`       | The "Loop Sounds" button. |
| `board.stop`       | The "Stop All Sounds" button. |
| `editor.color`     | The Color choice in the add / edit sound panel (useful with `<tiles uniform="true">`). |

### `<element>` – add your own elements (QML and JavaScript)
`<element slot="..." file="Something.qml"/>` loads a QML file into one of these places:

| Slot              | Where |
|-------------------|-------|
| `background`      | Fills the window, behind everything (animated skies, patterns, …). |
| `overlay`         | Fills the window, above everything. It can't be clicked, so it never gets in the way. |
| `sidebarTop`      | At the top of the sidebar, as wide as the sidebar. |
| `sidebarBottom`   | At the bottom of the sidebar, above Settings. |
| `boardBackground` | Inside the Soundboard's box, behind the sounds. |

A slot can have several elements. Performance: a `Canvas` is drawn by the CPU, so don't repaint a large one every frame (draw it once, or only
when its size changes); move, scale and fade ordinary items instead, which the GPU does for free. Elements
pause while the window is hidden or minimized, and `boardBackground` elements while another page is open.

Each file is an ordinary QML component: animations (`NumberAnimation`,
`SequentialAnimation`, …), `Canvas`, `Image`, `Timer`, effects (`import QtQuick.Effects`) and JavaScript
all work. Give elements in the sidebar slots an `implicitHeight`.

Inside your QML:
* `Qt.resolvedUrl("star.png")` and plain relative paths find files next to the QML file.
* `Window.window.theme` is your theme as EasyBoard read it (`.colors`, `.background`, `.dir`, …).
* `Window.window.isDark`, `Window.window.animSpeed`, `Window.window.page` (`"board"`, `"studio"`,
  `"library"`, `"routing"`, `"themes"`, `"settings"`) and `palette` (the theme's colors) are available.
* Playing sounds: `Window.window.soundPlaying` is `true` while any sound plays, `Window.window.playing` lists
  the IDs of the playing sounds (`["00", "03"]`), and `Window.window.soundLevel` is how loud the loudest one
  is right now (0 to 1). By default they update about 10 times a second ("lazy"): for smooth movement, animate
  towards them (`Behavior on height { NumberAnimation { duration: 100 } }`). A theme that wants a snappier
  visualizer can ask for **accurate** levels with `<audio levels="accurate"/>` in `theme.xml`: `soundLevel` is then
  read about 60 times a second while the window shows. That costs a little processor time, so leave it out unless the
  theme really needs it. (`soundPlaying` and `playing` always update 10 times a second.)
* JavaScript can sit in the QML file, or in a `.js` file you import: `import "helpers.js" as Helpers`.

Example – a slowly pulsing glow in the corner:

```qml
import QtQuick

Item {
    Rectangle {
        width: 300; height: 300; radius: 150
        x: parent.width - 200; y: -120
        color: Window.window.theme.colors.accent
        SequentialAnimation on opacity {
            loops: Animation.Infinite
            NumberAnimation { from: 0.10; to: 0.30; duration: 3000 }
            NumberAnimation { from: 0.30; to: 0.10; duration: 3000 }
        }
    }
}
```

### `<sandbox>` – turn the sandbox off
Plenty of themes need JavaScript for completely normal things (animations, reacting to the sounds), and
that is fine: QML and JavaScript run in the sandbox by default, with nothing to declare and no warning.

Only a theme that needs more than the sandbox allows has to turn it off, and then it must say why:

```xml
<sandbox enabled="false" reason="Reads the sound files' names to draw them as falling letters."/>
```

Such a theme runs with the same access as EasyBoard itself: it can read and change your files and use the
internet. So before installing it from a theme file EasyBoard shows a warning (including a reminder to check that its code is safe) and asks, and once installed
its card shows an **open padlock**; hovering it shows the warning and your reason again. Without a reason
the warning says in red that the author didn't explain it, which makes most people cancel. Keep the reason
honest and specific. Installing a new version of a theme asks again, since its code may have changed.
(`<javascript reason="..."/>`, from older themes, still works as the reason.)

#### What the sandbox is (and isn't)
Sandboxed QML runs in a second QML engine that has nothing of EasyBoard in it, and is drawn into a picture
that EasyBoard puts in the slot. So:

- **It works for** everything a theme draws with QML: the window-level parts (`<element slot="background |
  boardBackground | overlay | sidebarTop | sidebarBottom" file="..."/>`) and the replaced parts
  (`<replace part="...">`: the ID pill, tile glyph, progress bars, playing badge, spinner, tooltips).
  The mouse reaches them: a `MouseArea`, `HoverHandler`, `TapHandler` or `DragHandler` in your QML gets
  hover, clicks, presses and drags, and `cursorShape` works, so a sandboxed theme can have its own buttons
  and widgets. The mouse only goes to places where your code has something that takes it; everywhere else
  it passes through to EasyBoard (a part that only draws never blocks a tile). The `overlay` slot is never
  clicked. Keyboard and scroll wheel don't reach sandboxed code, and it can't call EasyBoard: a button can
  change what the theme draws, but it can't play a sound or change a setting. A theme that needs that
  has to turn the sandbox off.
- **It can read** only these on `Window.window`: `animSpeed`, `isDark`, `systemAccent`, `page`,
  `soundPlaying`, `soundLevel`, `playing`, `language`. Pictures, fonts and other QML files must be inside the theme's
  folder. Only Qt's drawing modules can be imported (`QtQuick`, `QtQuick.Shapes`, `QtQuick.Layouts`,
  `QtQuick.Particles`, `QtQuick.Effects`, `QtQuick.Window`, `QtQml`); the network is shut.
- **Small parts share one picture**, so keep them small: a part is drawn into a cell as big as its
  `implicitWidth` and `implicitHeight` (or the size EasyBoard gives it), and nothing outside that cell
  shows (a glow around an ID pill would be cut off at its edge).
- **Not run at all**: code that uses what the sandbox can't take away from QML itself. That is
  `Qt.openUrlExternally`, `Qt.quit`/`Qt.exit`, `Qt.include`, `Qt.application`, `Qt.platform`,
  `Qt.createQmlObject`/`Qt.createComponent`, `eval`, `Function(...)`, `globalThis`, `WorkerScript`,
  `ApplicationWindow`, `Window { }`, and `Qt` used as a value (`var q = Qt`, `Qt[...]`). EasyBoard
  checks for these words in your QML and JavaScript files (comments and text don't count). Such a theme
  is still installed, but its code is left out and its card says why; turn the sandbox off if you need
  one of them.
- **Code the check can't read for sure is refused too**, because a check that guesses can be fooled: a backslash
  outside a text (a regular expression, or a name written with `\u`), a regular expression at all, and a slash
  with a quote after it on the same line (division or regular expression?). Write a division and a text with a slash
  on separate lines. Every file in the theme's folder that starts like QML (an `import` line) is checked, whatever
  its name: QML can be loaded from any file. Folders nested more than 8 levels deep are refused, because the
  check doesn't look that far down.
- **The word check is a safety net, not the lock.** The sandbox itself keeps your files, the network and links
  out of reach (a link a theme tries to open is dropped even when the check misses it). The check catches
  mistakes and lazy attempts, and it can't be certain about everything a language as loose as JavaScript
  allows. The sandbox gets stricter in later versions; until then, install themes from people you trust, as
  you would any program.
- **The sandbox does not stop** a theme from using a lot of processor time or memory.

Prefer settings over code, and code that stays in the sandbox: everything `theme.xml` can do needs no code
at all, so people can install it without a second thought.

## Checking a theme
`easyboard --check-theme "My Theme.ebtheme"` (or the theme's folder, or a `.zip`) reads a theme without installing it
and lists what EasyBoard makes of it: whether it has code, whether that code is refused in the sandbox (every problem at
once, with file and line), files that `theme.xml` points to that are missing, and what the warning will say for a theme
that turns the sandbox off. It exits with 1 when something is wrong, so it can run in a build script. (It isn't in
`easyboard -h`: it is for theme makers.) The same reasons also show on the theme's card on the Themes page, and a
sandboxed theme whose code is refused logs a line when it loads.

## Packaging and sharing a theme
There are two ways to package a theme. Use the first.

**1. `.ebtheme` (recommended)**
An `.ebtheme` file is the theme's folder packed into a zip archive that has the extension `.ebtheme`, so it can
hold anything a theme folder can: `theme.xml` at the top or inside one folder (`My Theme/theme.xml`,
`My Theme/...`), plus the pictures, fonts and QML it uses.

* Linux / macOS: `cd "My Theme" && zip -r "../My Theme.ebtheme" .`
* Windows: select what is inside the theme's folder, right-click, *Send to > Compressed (zipped) folder*, and
  rename the `.zip` to `.ebtheme`.

Whoever gets the file just double-clicks it: EasyBoard opens on the Themes page and asks if it should install
the theme (and shows the security warning first if the theme runs outside the sandbox). That works from the
file manager, from a download in the browser and from a chat, without opening EasyBoard first. Nothing else
needs to be installed: the installer, the packages and the app bundle make EasyBoard the program for
`.ebtheme` files, and the AppImage and tar.gz versions do it on first run.

**2. `.zip` (deprecated)**
The same archive with the extension `.zip`. It still installs through **+** on the Themes page (or by dropping it
there) and keeps working for now, but it can't be double-clicked to install, and it may be dropped in a
later version. If you have one, rename it to `.ebtheme` (nothing inside changes).

## Look at the built-in themes
The built-in themes in the themes folder are complete examples:
* *Starry Night*: an animated background, a replaced icon and its own tile colors.
* *Kitty*: replaced icons, pastel tile colors and a cat glyph, a heart `spinner` and `soundId`, a
  background and a `boardBackground` pattern.
* *Liquid Glass*: nearly everything at once: clear glass written as code (a `surface` part and a `pictureFrame` part with their own shader), a dock
  (`<sidebar position="bottom">` with `slide`), glass controls and tiles, `<depth>`, `<layout>` and
  `<tiles>` options, reordering, hidden elements, a `soundId` part and a melting animated background.
* *OLED*: the smallest possible theme: `<colors>`, one `<tilecolor>` and a few `<hide>`s.
* *Legacy*: EasyBoard 0.3's look, with a light and a dark `<styles>` (`light.xml` is only the colors).
* *Liquid Glass* also has a dark style (`dark.xml`): its colors (its glass reads `isDark`), with the background drawn in
  dark grays.

*Kitty*, *OLED* and *Starry Night* use the new look's options (`pictureStyle="cover"`, `addStyle="dashed"`,
`boardButtonStyle="glyph"`, `hiddenColors="border"`, `titleWeight`). A theme that leaves them out keeps the
look of EasyBoard 0.3 for those things.
