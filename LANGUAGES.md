# Languages

EasyBoard comes in 18 languages. You can change any text, and add a language of your own.

Pick the language in **Settings > Language**. "System" follows the language of your computer.

## Built-in languages

| Language | File | Added in |
|---|---|---|
| English (US) | `en_US.json` | 0.0.1 |
| English (UK) | `en_GB.json` | 0.4.0 |
| Български (Bulgarian) | `bg_BG.json` | 0.4.0 |
| Dansk (Danish) | `da_DK.json` | 0.4.0 |
| Deutsch (German) | `de_DE.json` | 0.4.0 |
| Español (Spanish) | `es_ES.json` | 0.4.0 |
| Français (French) | `fr_FR.json` | 0.4.0 |
| Italiano (Italian) | `it_IT.json` | 0.4.0 |
| 日本語 (Japanese) | `ja_JP.json` | 0.4.0 |
| 한국어 (Korean) | `ko_KR.json` | 0.4.0 |
| Nederlands (Dutch) | `nl_NL.json` | 0.4.0 |
| Polski (Polish) | `pl_PL.json` | 0.4.0 |
| Português (Brasil) (Portuguese) | `pt_BR.json` | 0.4.0 |
| Русский (Russian) | `ru_RU.json` | 0.4.0 |
| Svenska (Swedish) | `sv_SE.json` | 0.4.0 |
| Türkçe (Turkish) | `tr_TR.json` | 0.4.0 |
| Українська (Ukrainian) | `uk_UA.json` | 0.4.0 |
| 简体中文 (Chinese, Simplified) | `zh_CN.json` | 0.4.0 |

Found a wrong or awkward text? Fix it in the file in this repository's [`lang`](lang) folder and open a pull request, or open an issue.

## The `lang` folder

EasyBoard keeps a file for every language in its `lang` folder, named by locale (`en_US.json`):

| System | Folder |
|---|---|
| Linux | `~/.local/share/easyboard/lang` |
| Windows | `%LOCALAPPDATA%\EasyBoard\lang` |
| macOS | `~/Library/Application Support/com.MrRedstonia.EasyBoard/lang` |

The folder is filled when EasyBoard starts. Each file is a list of `"id": "text"` lines, and the id says where the text is used:

```json
{
  "colors.red": "Rot",
  "settings.language": "Sprache"
}
```

The ids are the same in every language: [`lang/en_US.json`](lang/en_US.json) has all of them with the English texts.

### Changing a text

Open the file of the language in a text editor, change the text of a line, save, and restart EasyBoard (or pick the language in Settings again).

- Keep the `%1`, `%2` in a text: EasyBoard puts names and numbers there.
- A text that is missing from a file is taken from the built-in translation, so a file can hold only your changes.
- A file you delete is written again at the next start. A file that is broken (not valid JSON) is ignored: the built-in texts are used, and the file is left as it is so you can fix it.
- When EasyBoard is updated, a built-in file that differs from the new built-in one (your changes, or texts that were reworded) is copied to `lang/backup/<old version>/` (for example `backup/0.4.0/`) and replaced by the new built-in file. Copy your changes back from the backup if you want to keep them. Files you added yourself, and files of other languages like `de_AT.json`, are never touched.
- Texts that are new in a version are added to the bottom of your files.

### Making your own language

Put a new file in the `lang` folder. Its name can be anything made of letters, numbers, `_` and `-`: `pirate.json`, `tlh.json`, `eo.json`. It becomes a language in Settings > Language.

```json
{
  "_name": "Pirate",
  "settings.language": "Tongue",
  "colors.red": "Crimson"
}
```

- `"_name"` is the name in the menu. Without it, the menu shows the file's name.
- Start from a copy of `en_US.json` (to translate everything), or write only the lines you want. Texts you leave out stay English.
- A file named like a built-in language with another region, for example `de_AT.json`, starts from that language (German) instead of English, and only needs the words that differ.
- It has no flag until you add one (see [Flags](#flags)): the menu shows a globe.
- A file that is not valid JSON is skipped.

### Flags

Put pictures in a `flags` folder next to the `lang` folder (create it if it is not there) to change the flags in the language menu. A picture is named like the language file it belongs to:

| File | What it does |
|---|---|
| `flags/de_DE.svg` | Replaces the German flag |
| `flags/pirate.png` | Gives your `pirate.json` language a flag |
| `flags/auto.svg` | Replaces the globe (System, and languages without a flag) |

- `.svg`, `.png` and `.jpg` work. If there are several for one language, the order is `.svg`, `.png`, `.jpg`.
- **Proportions: 3:2** (wider than tall), like the built-in flags, which are 210 × 140. A picture with other proportions is squeezed to 3:2.
- The flag is shown at 24 × 16 pixels. A PNG or JPG should be at least 96 × 64, for example 210 × 140, so it stays sharp on high resolution screens.
- The built-in flags have rounded corners, with a 10 px radius on a 210 × 140 picture (about 5% of the width). EasyBoard does not round a picture for you: use an SVG or a PNG with transparent corners. A JPG cannot have transparent corners, so it always has square ones.
- An SVG should have no empty space around the flag: its `viewBox` should be exactly the flag (`0 0 210 140`). Otherwise the flag is shown smaller than the others.
- Delete the picture to get the built-in flag back. The picture is read when EasyBoard starts.

![A 210 × 140 picture with the edge in pink, center lines in yellow and a green circle](docs/flag-proportions-preview.png)

- **Pink:** the edge of the flag. Everything inside it is shown. Only the rounded corners are cut off, so keep important parts out of the very corners.
- **Yellow:** the center lines, to line up the main subject.
- **Green:** the recommended minimum size of the main subject (a symbol, a letter, a crest). A smaller one is not wrong, but it is harder to read at 24 × 16 pixels.

Download the guide: [SVG](https://raw.githubusercontent.com/MrRedstonia/EasyBoard/main/docs/flag-proportions.svg) · [PNG](https://raw.githubusercontent.com/MrRedstonia/EasyBoard/main/docs/flag-proportions.png)

Scripts that are not Latin, Cyrillic, Chinese, Japanese or Korean are drawn with a font of your system. Right-to-left languages (Arabic, Hebrew) are shown, but the layout is not mirrored.

Themes can have their own texts for a language too, see [THEMES.md](THEMES.md#translation--the-themes-texts-in-other-languages).
