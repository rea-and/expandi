<div align="center">

<img src="docs/images/icon.png" width="112" alt="Expandi app icon">

# Expandi

**Type less. Say more.**<br>
A fast, native text expander and snippet manager for macOS.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-111111?logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![Dependencies: none](https://img.shields.io/badge/dependencies-none-2ea44f)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[Features](#features) · [Install](#install) · [Macros](#macros) · [Privacy](#privacy) · [Development](#development)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/quick-search-dark.png">
  <img src="docs/images/quick-search-light.png" width="620" alt="Quick Search listing snippets that match “date”, with a live preview">
</picture>

</div>

<br>

Type a short abbreviation in any app and Expandi replaces it with the full text: a signature, a reply, a block of code, today's date, or a template that asks you for the details first.

```text
;sig       →  your full email signature
;today     →  December 24, 2026
;meeting   →  a meeting request, after asking who it is for and how long
```

## Features

**Expands anywhere you type**
- Expand immediately, or after a space, Tab, Return or punctuation mark.
- Follows your casing: `;hello`, `;Hello` and `;HELLO` each give a matching result.
- Keep typing at full speed. Keys pressed during an expansion arrive right after it, in order.
- Press <kbd>⌫</kbd> straight after an expansion to get your abbreviation back.
- Your clipboard is restored after every expansion.

**Quick Search**
- Press <kbd>⌥</kbd> <kbd>Space</kbd> (or your own shortcut) to find any snippet by abbreviation, title, tag or content.
- <kbd>↵</kbd> inserts it into the app you were using, and <kbd>⌘</kbd> <kbd>C</kbd> copies it.

**Templates and automation**
- Fill-in forms with text fields, menus, date pickers and optional sections, plus a live preview.
- Dates and date math, clipboard contents, cursor placement, key presses and nested snippets.
- Output from shell commands and AppleScript.
- Rich text snippets written in Markdown or HTML.

**An organised library**
- Groups with their own prefix, color, on/off switch and excluded apps, plus tags, favorites and a trash.
- Import from CSV, JSON and TextExpander-style CSV files. Export to CSV or JSON.
- Daily backups, and an extra copy before anything that replaces or deletes your library.

<table>
<tr>
<td width="50%" valign="top">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/fill-in-dark.png">
  <img src="docs/images/fill-in-light.png" alt="Fill-in form for a meeting request, with a live preview">
</picture>
<p align="center"><sub><b>Fill-in forms</b> preview the result as you type</sub></p>
</td>
<td width="50%" valign="top">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/stats-dark.png">
  <img src="docs/images/stats-light.png" alt="Statistics window with totals and a chart of expansions per day">
</picture>
<p align="center"><sub><b>Statistics</b> show what your snippets save you</sub></p>
</td>
</tr>
</table>

<div align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/editor-dark.png">
  <img src="docs/images/editor-light.png" width="680" alt="Snippet editor with macros, abbreviation settings and a live preview">
</picture>
<br>
<sub><b>The editor</b> inserts macros at the cursor and previews the result</sub>
</div>

## Install

Expandi needs macOS 14 or later, on Apple silicon or Intel.

1. **[Download the latest release](https://github.com/rea-and/expandi/releases/latest)**, open the DMG and drag Expandi to **Applications**.
2. Open Expandi. macOS blocks it the first time, because the app isn't notarized by Apple.
3. In **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
4. Turn on Expandi in **System Settings → Privacy & Security → Accessibility**. macOS requires this for any app that reads and types text in other apps. No restart is needed.

### Build from source

You need a Swift 6 toolchain (Xcode or its Command Line Tools).

```bash
git clone https://github.com/rea-and/expandi.git
cd expandi
./deploy.sh
open /Applications/Expandi.app
```

`deploy.sh` builds Expandi and installs it in `/Applications`, or in `~/Applications` if that folder isn't writable. It replaces any version already there.

On first launch, turn on Accessibility as in step 4 above.

## Macros

Add macros from the editor's toolbar, or type them.

### Dates and content

| Macro | Result |
| :--- | :--- |
| `{{date}}` · `{{date:MMMM d, yyyy}}` | Today, in the default or your own format |
| `{{time}}` · `{{time:HH:mm}}` | The current time |
| `{{datetime}}` · `{{timestamp}}` | Date and time · Unix timestamp |
| `{{date+7d}}` · `{{date-1m}}` | Date math in days `d`, weeks `w`, months `m`, years `y` or business days `bd` |
| `{{date:offset=+1d,format=EEEE}}` | Date math with a custom format |
| `{{clipboard}}` | The text on your clipboard |
| `{{cursor}}` | Where the cursor ends up |
| `{{key:tab}}` · `{{key:return}}` | Presses a key |
| `{{snippet:;sig}}` | Another snippet |
| `{{shell:command}}` | Output of a shell command, stopped after 5 seconds |
| `{{applescript:code}}` | Result of an AppleScript |

### Fill-in fields

| Macro | Field |
| :--- | :--- |
| `{{fill:Name}}` · `{{fill:Name:default=Sam}}` | Single line of text |
| `{{multiline:Notes}}` | Several lines of text |
| `{{choice:Team:Sales,Support:default=Support}}` | Menu |
| `{{datepicker:Due:format=yyyy-MM-dd}}` | Calendar |
| `{{opt:Add title:Senior Engineer}}` | Checkbox that includes or leaves out the text |

Script snippets can use fields too. The values reach the script as data, never as code.

## Privacy

- **No account, analytics or telemetry.** Your library is stored as JSON files in `~/Library/Application Support/Expandi`.
- **Keystrokes stay in memory.** Expandi keeps only the last few characters you typed, to recognise abbreviations, and never writes them to disk.
- **Off where it matters.** Expansion is turned off in common password managers by default, and you can exclude any other app.
- **Scripts need your approval.** Imported snippets that run shell commands or AppleScript are listed for confirmation first.

## Development

Expandi is a Swift package built with SwiftUI and AppKit, with no third-party dependencies.

| Command | What it does |
| :--- | :--- |
| `swift test` | Runs the test suite. It uses temporary folders, never your own library. |
| `./build.sh` | Builds a signed release app at `build/Expandi.app` |
| `./deploy.sh` | Builds and installs the app |
| `./release.sh` | Builds a universal DMG in `build/`. Add `--publish` to test, tag and release it on GitHub. |
| `./clean.sh` | Removes build output |

```text
Sources/Expandi
├── App        App lifecycle, menu bar and panels
├── Engine     Key monitoring, matching, macros and text insertion
├── Models     Snippets, groups, settings and statistics
├── Storage    Library, backups, import and export
└── UI         Windows, views and components
```

## License

Expandi is open source under the [MIT License](LICENSE).
