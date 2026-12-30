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

- **Smart Region, Window, Fixed-Size & Repeat Capture**: Highlights windows under the cursor, supports **repeat last selection (`⌥⇧A`)**, **fixed pixel size & aspect ratio selection (`D`)**, **3s / 5s delayed capture**, `Shift`-drag 1:1 square selection, multi-display mutual exclusion & display-change protection, active hotkey conflict detection, 8 resize handles, 1px/10px arrow-key nudging, **`⇧⌘S` quick save**, optional **auto-save on copy**, and a **bottom-right draggable floating preview**.
- **Live Pixel Loupe & Color Picker**: 11×11 zoomed pixel grid, coordinates, and live HEX color readout—press `C` to copy the HEX color instantly.
- **Editable Annotations, Dual Privacy Masking & Re-Annotation**: Rectangle (`R`), ellipse (`E`), arrow (`A`), line (`L`), freehand (`P`), highlighter (`H`), **pixel mosaic (`M`) + smooth Gaussian blur (`B`)** (brush or **rectangular mask** via toggle/`Shift`), step counters (`N`), and **multiline (`Shift+Enter`) plain / badged text (`T`)**. Hold `Shift` for 1:1 shapes or 45° angle snapping; click any annotation to move, resize via corner/endpoint handles, restyle, double-click text to edit, or delete individually with full snapshot Undo/Redo (`⌘Z`/`⇧⌘Z`). Open any **Pin or History item in a full-resolution Re-Annotation window (`⌘E`)**.
- **One-Click Beautify Studio**: 8 curated gradient presets, live-readout padding/corner-radius/shadow sliders with smooth async rendering, optional dark/light macOS window chrome, and `⌘C` / `⌘S` / `ESC` shortcuts—accessible from the capture toolbar, floating preview, pins, scrolling captures, history, or clipboard.
- **Always-on-Top Pin Windows**: Float screenshots above all spaces (including full-res image files copied from Finder). Hover to reveal the top-right close button (`✕`) or press `ESC` / `⌘W`; drag to move, scroll to zoom (20%–500%), `Option + Scroll` to adjust opacity, double-click to copy, or right-click to Annotate / Beautify / OCR / Save.
- **Offline OCR & QR Code Detection**: Powered by Apple's native Vision framework (Chinese + English, accurate offline recognition, one-click link opening).
- **Scrolling Long Screenshots + Live Sidebar Preview + Quick Trim**: Automatically skips sticky headers/footers and duplicate frames, stops cleanly at height limits while preserving stitched content, with a live side preview strip, fast-scroll warning, and top/bottom trim sliders in preview.
- **Screen Recording (MP4 / GIF + Single-Window + Live Audio Meters + Custom GIF Clips)**: Region, **single-window**, or fullscreen recording with an optional **3-2-1 countdown**, live menu bar timer, native system audio capture via ScreenCaptureKit, optional microphone capture (macOS 15+) with **live system & mic level meters**, optional **click ripples & keystroke overlay**, seamless host-clock pause/resume, variable-delay GIF timing, safe quit finalization, and a **bottom-right draggable preview card** with **custom ≤30s MP4-to-GIF clip export**.
- **Capture History Management, Bilingual UI, Launch at Login & Update Checker**: Background-saved last 20 captures with **pause toggle**, **local date filtering & clear-by-day**, and **full-resolution re-annotation**; built-in Chinese/English language switching, single-instance protection, native Launch at Login, and GitHub Releases update check.

![LumiShot Beautify Showcase](docs/images/beautify-showcase.png)

---

## Installation

### Option 1: Homebrew (Recommended)
```bash
# Install
brew install --cask --no-quarantine pikecode/tap/lumishot

# Upgrade
brew upgrade --cask --no-quarantine pikecode/tap/lumishot
```
> Note: `--no-quarantine` skips macOS Gatekeeper quarantine for this free, ad-hoc signed open-source build. After launching, grant **Screen & System Audio Recording** permission in **System Settings → Privacy & Security**, then press **`Option + A` (`⌥A`)** to capture.

### Option 2: Download Universal `.dmg`
1. Download the latest `LumiShot-*-universal.dmg` and matching `.sha256` file from [Releases](https://github.com/pikecode/LumiShot/releases/latest) (macOS 14.0+, Apple Silicon & Intel).
2. Verify SHA-256 before installing:
   ```bash
   shasum -a 256 -c LumiShot-*-universal.dmg.sha256
   ```
3. Open the `.dmg` and drag `LumiShot.app` into your `Applications` folder.
4. Launch LumiShot from Applications, then press **`Option + A` (`⌥A`)** to capture. Grant **Screen & System Audio Recording** permission in **System Settings → Privacy & Security** when prompted.

### Option 3: Build from Source
Requires macOS Command Line Tools (`xcode-select --install`):
```bash
git clone https://github.com/pikecode/LumiShot.git
cd LumiShot
./scripts/bundle.sh --install
```

---

## Default Shortcuts (All Customizable)

| Action | Default Shortcut | Notes |
| :--- | :---: | :--- |
| Region / Window Capture | `⌥A` (`Option + A`) | Opens selection & annotation overlay |
| Reuse Last Selection | `⌥⇧A` (`Option + Shift + A`) | Restores last capture area on the current screen |
| Scrolling Capture | `⌥S` (`Option + S`) | Select area to start vertical stitching |
| Region Screen Recording | `⌥R` (`Option + R`) | Press again while recording to stop & save |
| Quick OCR | `⌥O` (`Option + O`) | Offline text recognition |
| Pin from Clipboard | `⌥V` (`Option + V`) | Float clipboard image above all windows |

### Quick Tips
- **Selection Sizing (`D`)**: After drawing a selection, press `D` (or click the ruler icon) to lock an aspect ratio (`1:1`, `4:3`, `16:9`, etc.) or exact export pixel dimensions (e.g. `801 × 601`).
- **Floating Preview**: Appears for ~6 seconds after copying or saving (pauses while hovered or dragging). Drag directly into Finder or chat apps, or disable it in **Preferences → General & Startup**.
- **Re-Annotate (`⌘E`)**: Right-click any Pin (or click **Edit** in Capture History) to annotate the original-resolution image without altering the original item.
- **Single-Window Recording & GIF Clips**: Choose **Screen Recording → Record Window…** from the menu bar to track a single window. After recording an MP4, click **To GIF** in the preview card to export any start/end clip up to 30 seconds.
- **History Controls**: Pause new history entries in Preferences, or filter and clear captures by local date in **Recent Captures → Open Capture History…**.

---

## Developer Commands

```bash
# Core self-tests
swift run LumiShotSelfTest

# AppKit & media integration tests (window tests require a macOS GUI session)
swift test

# Build & install locally to /Applications/LumiShot.app
./scripts/bundle.sh --install

# Build Universal Binary (Apple Silicon + Intel) .dmg + .sha256
./scripts/bundle.sh --universal --dmg
```

---

## Privacy & Permissions

**100% local & offline.** Zero telemetry, zero ads, zero cloud uploads. The only optional network request happens when you manually click **Check for Updates** (queries GitHub Releases API).

- **Screen & System Audio Recording** *(Required)*: Capturing screens, scrolling screenshots, and native system audio recording.
- **Microphone** *(Optional)*: Only needed if you enable microphone recording (macOS 15+).
- **Accessibility** *(Optional)*: Only needed for Auto-Scroll in scrolling capture or the recording keystroke overlay (manual scrolling and standard recording work without it).

---

## Contributing & Security

See [CONTRIBUTING.md](CONTRIBUTING.md) for development guidelines and [SECURITY.md](SECURITY.md) for reporting security or privacy issues.

## License

Released under the [MIT License](LICENSE).
