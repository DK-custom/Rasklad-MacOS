# Rasklad

**English** · [Русский](README.ru.md)

A macOS menu bar utility, a replacement for Punto Switcher: fixes text typed in the wrong keyboard
layout (RU ↔ EN), small typos and an accidental Caps Lock, switches layouts instantly with Fn/🌐
and shows word definitions from the macOS dictionaries. Swift, no third-party dependencies.

**Free and open-source Punto Switcher alternative for Mac** — an automatic Russian/English keyboard
layout switcher that fixes text typed in the wrong layout (like Caramba Switcher or Punto Switcher on Windows).
It works with the dictionaries built into macOS: nothing to download, works offline.

**[⬇ Download Rasklad.dmg](https://github.com/DK-custom/Rasklad-MacOS/releases/latest/download/Rasklad.dmg)**
· [Website](https://dk-custom.github.io/Rasklad-MacOS/) · macOS 13+, Apple Silicon and Intel · interface in English and Russian

<img src="docs/setup-en.png" width="520" alt="Rasklad setup window: permissions, Fn/🌐 layout switch, correction key">

## Features

- **Built-in macOS dictionaries:** words are checked against the system Russian and English spelling
  dictionaries (words added with "Learn Spelling" count too), definitions come from the macOS Dictionary app —
  no word lists to download, works offline.
- **Auto-switch on space:** `ghbdtn` → «привет», `рщц` → "how"; short words are decided by lists
  of common words; words that exist in both languages («руку» / "here") — by the language of the phrase.
- **Typos:** `првиет` → «привет», including together with a wrong layout (`ghbtdn` → «привет»); a stray space before punctuation (`word ,` → `word,`).
- **A word typed in two layouts** (`ска;b` → «скажи») and **accidental Caps Lock** (`правописанИЕ` → «правописание»).
- **Correction key** (right ⌥ by default; also left ⌥, right/left ⌘, ⌃): undo the last fix,
  retype the current word, the word just finished (right after space) or the selection; with ⇧ — a definition popup styled like the system "Look Up".
- **Fn/🌐** switches the layout without the macOS delay (the stock 🌐 action is turned off in Settings).
- **Leaves code alone:** IDEs and terminals, code editors in the browser, text inside ``` and `…`.
- **Leaves passwords alone:** password fields, the lock screen, system password dialogs.
- **Adapts to you, locally:** words you retype by hand become learned replacements, words you keep typing that no dictionary knows (pr, git) join a personal dictionary, the per-app layout follows the language you start phrases with. macOS Text Replacements work in browsers and Electron apps too.
- Word and app exceptions, per-app layout, hints at the caret, a first-run setup window.
- **"IT-термины" dictionary** for macOS Dictionary: FOLDOC (~15k English terms) plus Russian IT terms.

Typed text is never sent anywhere and is not written to the log (`~/Library/Logs/Rasklad.log`).
The only network request: once a day Rasklad asks GitHub for the latest release (menu → "Check for Updates Automatically" turns it off).

**Updates:** menu → "Update to X…" downloads the release from GitHub, checks that it is signed with the same certificate, replaces the app and restarts it; permissions are kept.

## Requirements

- macOS 13+ (Apple Silicon and Intel), "ABC" and "Russian" input sources.
- To build — Command Line Tools (`xcode-select --install`); Xcode is not required.
- For the "IT-термины" dictionary — Dictionary Development Kit from "Additional Tools for Xcode"
  (developer.apple.com/download/all) in `~/Developer/DictionaryDevelopmentKit` (no spaces in the path).

## Build

```bash
./build.sh test   # self-test, no frameworks
./build.sh        # build, install to /Applications and launch
./build.sh dist   # installer build/Rasklad.dmg for another Mac
python3 -I ItDict/build.py --install   # rebuild and install the "IT-термины" dictionary
python3 -I ItDict/test_build.py        # dictionary builder test
```

Signing: since 2.0 releases are signed with Developer ID and notarized by Apple (`./build.sh dist`
needs the "Developer ID Application" certificate and the `rasklad-notary` notarytool profile).
Without Developer ID `build.sh` falls back to the self-signed "Rasklad Dev" certificate, then to ad-hoc
(permissions have to be granted again after every build).

## Install

Download `Rasklad.dmg` from [Releases](https://github.com/DK-custom/Rasklad-MacOS/releases/latest) (or build it with `./build.sh dist`), open it and drag Rasklad to Applications — see [INSTALL.txt](INSTALL.txt) (Russian; also covers uninstalling).
The Accessibility and Input Monitoring permissions are requested step by step in the first-run window.

## Layout

| File | Contents |
|---|---|
| `Sources/main.swift` | menu, setup window, converting the selection, definitions, login item |
| `Sources/KeyTap.swift` | keystroke tap (CGEventTap), word check on space, retyping |
| `Sources/Detector.swift` | rules: layout, short words, phrases, typos, case, code, keys |
| `Sources/Layouts.swift` | character tables from system layouts, switching that keeps Caps Lock |
| `Sources/Settings.swift` | settings, exceptions, code apps, log |
| `Sources/Hint.swift` | hints at the caret, Accessibility queries to the text field |
| `Sources/Dictionary.swift` | system dictionary entries, the bundled "IT-термины" dictionary |
| `Sources/Onboarding.swift` | first-run window |
| `Tests/main.swift` | rule self-test |
| `ItDict/` | "IT-термины" dictionary build (FOLDOC + `ru_terms.tsv`) |
| `Tools/icon.swift` | icon generator |

Docs (Russian): [AUDIT.md](AUDIT.md) — audit and fixes; `*_WINDOWS.md` — notes for porting hints,
dictionaries and typo fixing to Windows; [PROJECT_STATE.md](PROJECT_STATE.md) — project state.

## License

Code — MIT (see [LICENSE](LICENSE)); third-party content — [NOTICE](NOTICE). `ItDict/foldoc/Dictionary.txt` — FOLDOC, © Denis Howe,
GNU Free Documentation License 1.1+.
