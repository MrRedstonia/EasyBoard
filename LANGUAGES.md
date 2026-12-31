# Languages

EasyBoard comes in 17 languages. You can change any text, and add a language of your own (a real one, or a joke one). Everything is plain text files: nothing to install and no code, so there is nothing to be careful about, unlike [themes](THEMES.md).

Pick the language in **Settings > Language**. "System" follows the language of your computer.

## Built-in languages

| Language | File | Added in |
|---|---|---|
| English | `en_US.json` | 0.0.1 |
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

EasyBoard keeps a file for every language in its `lang` folder, named by locale (`de_DE.json`):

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
- A file you delete or break is replaced by the built-in one, written again at the next start.
- When EasyBoard is updated, the texts that are new in that version are added to the bottom of your files. The lines that are there are never changed, so a text that was reworded in an update only shows after you delete the file.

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
- It has no flag: the menu shows a globe.
- A file that is not valid JSON is skipped.

Scripts that are not Latin, Cyrillic, Chinese, Japanese or Korean are drawn with a font of your system. Right-to-left languages (Arabic, Hebrew) are shown, but the layout is not mirrored.

Themes can have their own texts for a language too, see [THEMES.md](THEMES.md#translation--the-themes-texts-in-other-languages).
