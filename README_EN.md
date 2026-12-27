<div align="center">

# LumiShot

**A free, open-source, 100% offline native macOS utility for Screenshots, Annotations, Beautification, Pinning, OCR, Scrolling Capture & Screen Recording**

[![Release](https://img.shields.io/github/v/release/pikecode/LumiShot?style=flat-square&color=blue)](https://github.com/pikecode/LumiShot/releases)
[![macOS](https://img.shields.io/badge/macOS-14.0%2B-black?style=flat-square&logo=apple)](https://github.com/pikecode/LumiShot/releases)
[![Architecture](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-success?style=flat-square)](https://github.com/pikecode/LumiShot/releases)
[![Swift](https://img.shields.io/badge/Swift-Native%20AppKit-F05138?style=flat-square&logo=swift&logoColor=white)](https://github.com/pikecode/LumiShot)
[![License: MIT](https://img.shields.io/badge/License-MIT-green?style=flat-square)](LICENSE)

[简体中文](README.md) | **English** · [Download Latest DMG](https://github.com/pikecode/LumiShot/releases/latest) · [Changelog](CHANGELOG.md)

</div>

![LumiShot Capture & Annotation](docs/images/hero-capture.png)

---

## Features

- **Smart Region, Window & Delayed Capture**: Highlights windows under the cursor, supports **3s / 5s delayed capture**, `Shift`-drag 1:1 square selection, multi-display mutual exclusion, active hotkey conflict detection, 8 resize handles, 1px/10px arrow-key nudging, **`⇧⌘S` quick save**, and optional **auto-save on copy**.
- **Live Pixel Loupe & Color Picker**: 11×11 zoomed pixel grid, coordinates, and live HEX color readout—press `C` to copy the HEX color instantly.
- **Editable Annotations & Dual Privacy Masking**: Rectangle (`R`), ellipse (`E`), arrow (`A`), line (`L`), freehand (`P`), highlighter (`H`), **pixel mosaic (`M`) + smooth Gaussian blur (`B`)** (brush or **rectangular mask** via toggle/`Shift`), step counters (`N`), and **multiline (`Shift+Enter`) plain / badged text (`T`)**. Hold `Shift` for 1:1 shapes or 45° angle snapping; click any annotation to move, resize via corner/endpoint handles, restyle, double-click text to edit, or delete individually with full snapshot Undo/Redo (`⌘Z`/`⇧⌘Z`) and persistent style preferences.
- **One-Click Beautify**: 8 curated gradient backgrounds, adjustable padding, corner radius, drop shadow, and optional dark/light macOS window chrome.
- **Always-on-Top Pin Windows**: Float screenshots above all spaces (including full-res image files copied from Finder). Drag to move, scroll to zoom (20%–500%), `Option + Scroll` to adjust opacity, double-click to copy, or right-click to Beautify / OCR / Save.
- **Offline OCR & QR Code Detection**: Powered by Apple's native Vision framework (Chinese + English, accurate offline recognition, one-click link opening).
- **Scrolling Long Screenshots + Live Sidebar Preview + Quick Trim**: Automatically skips sticky headers/footers and duplicate frames, with a live side preview strip, fast-scroll warning, and top/bottom trim sliders in preview.
- **Screen Recording (MP4 / GIF + Native System Audio + Presenter Effects)**: Region or fullscreen recording with an optional **3-2-1 countdown**, live menu bar timer, native system audio capture via ScreenCaptureKit, optional microphone capture (macOS 15+), optional **click ripples & keystroke overlay**, seamless pause/resume, variable-delay GIF timing, and a **bottom-right draggable preview card** with **one-click MP4-to-GIF conversion**.
- **Capture History, Bilingual UI, Launch at Login & Update Checker**: Background-saved last 20 captures, built-in Chinese/English language switching, single-instance protection, native Launch at Login, and GitHub Releases update check.

![LumiShot Beautify Showcase](docs/images/beautify-showcase.png)

---

## Installation

### Option 1: Download Universal `.dmg` (Recommended)
1. Download the latest `LumiShot-*-universal.dmg` from [Releases](https://github.com/pikecode/LumiShot/releases/latest) (macOS 14.0+, Apple Silicon & Intel).
2. Drag `LumiShot.app` into your `Applications` folder.
3. Because LumiShot is free, open-source, and ad-hoc signed (not notarized with a paid Apple Developer account), clear the Gatekeeper quarantine attribute once in Terminal before first launch:
   ```bash
   xattr -cr /Applications/LumiShot.app
   ```
4. Launch LumiShot from Applications, then press **`Option + A` (`⌥A`)** to capture. Grant **Screen & System Audio Recording** permission in **System Settings → Privacy & Security** when prompted.

### Option 2: Build from Source
Requires macOS Command Line Tools (`xcode-select --install`):
```bash
git clone https://github.com/pikecode/LumiShot.git
cd LumiShot
./scripts/bundle.sh --install
```

---

## Default Shortcuts (All Customizable)

| Action | Default Shortcut |
| :--- | :---: |
| Region / Window Capture | `⌥A` (`Option + A`) |
| Scrolling Capture | `⌥S` (`Option + S`) |
| Region Screen Recording | `⌥R` (`Option + R`) |
| Quick OCR | `⌥O` (`Option + O`) |
| Pin from Clipboard | `⌥V` (`Option + V`) |

---

## Privacy & Permissions

**100% local & offline.** Zero telemetry, zero ads, zero cloud uploads. The only optional network request happens when you manually click **Check for Updates** (queries GitHub Releases API).

- **Screen & System Audio Recording** *(Required)*: Capturing screens, scrolling screenshots, and native system audio recording.
- **Microphone** *(Optional)*: Only needed if you enable microphone recording.
- **Accessibility** *(Optional)*: Only needed for Auto-Scroll in scrolling capture or the recording keystroke overlay (manual scrolling and standard recording work without it).

---

## License

Released under the [MIT License](LICENSE).
