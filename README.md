<p align="center">
  <img src="Docs/icon.png" width="100" alt="ElementShot icon">
</p>
<h1 align="center">ElementShot</h1>
<p align="center"><strong>Point at a button. Click to copy it.</strong><br>
A native macOS menu bar app for capturing individual interface elements.</p>
<p align="center">
  <a href="https://github.com/innokentiy2517/ElementShot/releases/latest"><strong>Download for Apple Silicon</strong></a> &nbsp;·&nbsp;
  <a href="#install">Homebrew</a> &nbsp;·&nbsp;
  <a href="README.ru.md">По-русски</a> &nbsp;·&nbsp;
  <a href="LICENSE">MIT</a>
</p>

![Example showing a selected Export PNG button and the clean crop that goes to the clipboard](Docs/selection.svg)

Press **⌘⇧2** and move the pointer over a button, field, or panel. Click when the outline fits. Paste the PNG with **⌘V**. The outline, pointer, and size label stay out of the image.

Need the whole card around a button? Scroll or press **Tab** to move up a level. Press **Space** to select the window, or drag to draw your own rectangle.

## Install

The prebuilt app requires **macOS 14 Sonoma or later** and **Apple Silicon**. The current menu and settings are in Russian.

### Homebrew

```sh
brew install --cask innokentiy2517/tap/elementshot
open -a ElementShot
```

The [project tap](https://github.com/innokentiy2517/homebrew-tap/blob/main/Casks/elementshot.rb) downloads the same ZIP as the manual install and verifies its SHA-256 digest.

### Manual download

1. Download the [latest macOS arm64 ZIP](https://github.com/innokentiy2517/ElementShot/releases/latest).
2. Unzip it and move **ElementShot.app** to **Applications**.
3. Open it and look for the viewfinder in the menu bar.

> [!IMPORTANT]
> The release uses a local ad-hoc signature and has not been notarized by Apple. macOS may block the first launch. Review the [source](Sources) and [Apple’s guidance](https://support.apple.com/en-us/102445) before deciding whether to open it. You can also [build locally](#build-from-source).

## First capture

1. Open **System Settings → Privacy & Security → Screen & System Audio Recording**. Allow ElementShot to capture the screen. On some macOS versions this pane is called **Screen Recording**. Relaunch the app if prompted.
2. Optionally enable **Accessibility** for ElementShot in the same settings section. This helps it find native controls and nested panels. Visual detection and manual selection work without this permission.
3. Press **⌘⇧2**, hover over a control, then click. Paste into Notes or an issue description with **⌘V**.

The default destination is the clipboard. Open the menu bar icon → **Настройки…** (Settings) → **Основные** (General) to change the shortcut, save PNG files to a folder, or use both destinations. **Выделение** (Selection) controls the outline, dimming, and detection sensitivity.

## Controls

| During capture | Action |
| --- | --- |
| Click or <kbd>Return</kbd> | Capture the selection |
| Drag | Draw a rectangle and capture it on release |
| Scroll, swipe with two fingers, or <kbd>Tab</kbd> / <kbd>⇧ Tab</kbd> | Cycle through nested elements |
| <kbd>Space</kbd> | Switch between the window and its elements |
| <kbd>1</kbd> / <kbd>2</kbd> / <kbd>3</kbd> / <kbd>4</kbd> | Element / region / window / display |
| Arrow keys | Extend the corresponding edge by one point |
| Hold <kbd>⇧</kbd> or <kbd>⌥</kbd> with arrows | Shrink the edge or use a ten-point step. Combine both to shrink faster. |
| <kbd>Esc</kbd>, right-click, or the shortcut again | Cancel |

## What gets captured

- **On demand.** ScreenCaptureKit freezes the connected displays when you start a capture. ElementShot keeps the frames in memory while you select and crops the original pixels. It does not record audio.
- **On your Mac.** Accessibility supplies control bounds. Image analysis finds outlines and text regions. ElementShot has no network client, analytics, or account system. Screenshots go to the destinations you choose.
- **Across displays.** A crop on one display keeps its native scale. A crop spanning displays uses the highest scale. Window mode includes anything visibly covering the selected window.

Custom controls, translucent panels, and low-contrast borders can be hard to detect. Drag to select an exact area. If the shortcut is taken, choose a different one in **Основные** and click **Применить** (Apply). If permissions stop working after an update, quit the app and re-add the installed copy in Privacy & Security.

## Build from source

Use Swift 6 and the macOS SDK from Xcode or Command Line Tools. Swift 6.2 with SDK 26 enables the direct capture path on macOS 26. The package has no third-party dependencies.

```sh
git clone https://github.com/innokentiy2517/ElementShot.git
cd ElementShot
./Scripts/build.sh
open dist/ElementShot.app
```

Run `./Scripts/verify.sh` for the core and controller checks. Add `--overlay` to exercise the panels and gestures against a synthetic screen. `./Scripts/package.sh` builds an isolated release copy, verifies the unpacked app, and prints its checksum.

Tested on macOS 26.3 with a Retina display and an external monitor, including full-screen apps and Split View. See the [test report and reproduction steps](TESTING.md) in Russian.

[Report an issue](https://github.com/innokentiy2517/ElementShot/issues/new) · [MIT license](LICENSE)
