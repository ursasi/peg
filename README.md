<p align="center">
  <img src="docs/banner.png" alt="Peg — a free screenshot tool for macOS" width="100%">
</p>

<h1 align="center">Peg</h1>

<p align="center">
  A free, open-source screenshot tool for macOS.
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-blue">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-AppKit-orange">
  <img alt="No dependencies" src="https://img.shields.io/badge/dependencies-none-brightgreen">
  <img alt="MIT" src="https://img.shields.io/badge/license-MIT-green">
</p>

<p align="center">
  <a href="README.zh-CN.md">中文说明</a>
</p>

Peg sits in the menu bar and does the everyday screenshot work: frame a
region or a window, mark it up, keep it floating, stitch a long page, record a
short GIF. Recent shots hang on a line under the menu bar — a clothesline,
borrowed from the idea in [Tendedero](https://github.com/mrthomaswebb/tendedero).

Built with AppKit only. Free to use and modify, no account, no analytics, no
background network traffic. Screen Recording is the only permission it asks for.
The one thing that goes online is 检查更新 in the menu, and only when you ask.

## Features

| | |
|---|---|
| **Frozen-screen snip** | Every display is captured first, so the selection overlay never appears in the output and the magnifier works on real pixels. |
| **Window snapping** | Hover a window and it is outlined; click to take the whole window, drag to pick your own rectangle. |
| **Inline annotation** | 9 tools (rectangle, ellipse, arrow, pen, highlighter, text, numbered steps, mosaic, blur) drawn straight onto the frozen screen with full Undo/Redo (`⌘Z` / `⇧⌘Z`), Shift-constrained shapes, 8-handle resize, and arrow-key nudging. Any drawn mark can be picked up and dragged afterwards; shrinking the frame keeps marks outside it. |
| **Offline OCR** | Native macOS Vision text recognition (Chinese & English, zero network). Extract text straight from a selection (`E`), a pin, the clothesline, or history. |
| **Scroll capture** | Manually scroll a region; frames are aligned off the main thread by row fingerprints and stitched both downwards and upwards, with a live preview and resolution counter beside the frame. |
| **GIF & MP4 recording** | Frame a region, record as GIF (with duplicate-frame compression and true frame timing) or 30 fps hardware-encoded MP4, stop with the same shortcut or cancel cleanly. |
| **Clothesline** | Recent shots hang from a GPU-animated rippling rope with a timestamp under each sheet; hover for a Retina preview (including animated GIFs), click to copy, ⌘-click to pick several and drag them out together, drag anywhere (⌥-drag to pin where you drop), double-click to open. |
| **Pins** | Any shot floats above other windows — drag to move, scroll to zoom, `⌘` + scroll for opacity, double-click or `Esc` to close, right-click for OCR, annotate, or click-through. Clipboard text pins as a syntax-highlighted dark code card with line numbers; hold `⌥` to select or scroll inside. |
| **History** | `⌃⌥H` opens instantly with async thumbnails, search, single-click select, double-click annotate, drag-out, OCR, pin, and trash. |
| **Settings** | Save folder, PNG/JPEG + quality, GIF/MP4 recording format, launch at login, auto-copy, history retention, rounded corners, dock icon, clothesline size & timing, and editable shortcuts with conflict warnings (including F1–F12). |

## A closer look

Everything in these screenshots is fabricated — a demo desktop, demo documents,
demo file names — so the shots show the app and nothing else.

**Frame a region or a window.** Numbers pick a tool, `⏎` commits, `P` pins, `L`
starts a scroll capture; the magnifier reads real pixels.

<p align="center">
  <img src="docs/screen-snip.png" alt="Selection with the tool bar and magnifier" width="100%">
</p>

**The clothesline.** Recent shots hang under the menu bar with the time they
were taken; hover for a preview, click to copy, ⌘-click a few and drag them out
as one bundle, or drag anywhere.

<p align="center">
  <img src="docs/screen-shelf.png" alt="Clothesline with pegged screenshots" width="100%">
</p>

**Paste anything.** Copied text becomes a code card with line numbers and light
syntax colouring; copied images become pins that float above other windows.

<p align="center">
  <img src="docs/screen-code.png" alt="A pinned code card" width="100%">
</p>

## Shortcuts

| Key | Action |
|---|---|
| `⌥Q` | Snip and save — release the mouse and it is already copied and written to disk |
| `⌥1` | Snip and annotate — the tool bar appears under the selection |
| `⌃⌥G` | Record GIF / MP4 — frame a region, press again to stop |
| `⌃⌥L` | Long capture — frame a region and scroll; the frames are stitched |
| `⌥3` | Pin: press once for the most recent copy, again to walk back through recent copies and then the shots on disk (images as pictures, text as code cards); skips password-manager secrets |
| `⌃⌥H` | Screenshot history |
| `<` `>` | Inside a snip: walk back / forward through recent captures — the frame, the selection and the marks come back, ready to edit (the `,` `.` keys, with or without ⇧) |
| `⌃⌥S` | Show / hide the clothesline |

Hold `⇧` with a snip to keep Peg's own windows in the frame — the clothesline, a
pin, the settings window — which is how you photograph Peg itself. Or tick
「截图包含 Peg 自己的窗口」 in the menu to keep it on.

An existing frame is moved by dragging inside it and resized by any of its 8
corner or edge handles; arrow keys nudge by 1 px (`⇧` for 10 px), `⌘A` selects
the full screen, and dragging outside starts a new selection.

While annotating: `R` `O` `A` `D` `H` `T` `N` `M` `B` (or `1`–`9`) pick a tool
(rect, ellipse, arrow, draw/pen, highlighter, text, numbered step, mosaic, blur),
hold `⇧` to constrain squares/circles/45° arrows, `⌘Z` / `⇧⌘Z` undo & redo,
`E` runs offline OCR, `P` pins the selection, `L` starts a scroll capture,
`⏎` or `⌘C` commits, `c` / `⇧c` copies the colour under the cursor, and `Esc`
leaves the tool and then the snip.

## Install

### Download

Grab `Peg-0.8.0.zip` from [Releases](https://github.com/ursasi/peg/releases), unzip it, and
double-click `install.command`. It copies Peg into `/Applications`, clears the
quarantine flag and opens it.

After that, 检查更新… in the menu looks for a newer release and installs it in
place, so this download is only needed for the first install.

macOS refuses to launch apps that are not notarised and calls them "damaged" —
the file is fine, Gatekeeper just will not run it. If you prefer to do it by
hand, drag `Peg.app` into `/Applications` and run:

```bash
xattr -dr com.apple.quarantine /Applications/Peg.app
```

### Build

Peg is not notarized. Build it yourself:

```bash
git clone https://github.com/ursasi/peg.git
cd peg
bash scripts/build-app.sh
cp -R build/Peg.app /Applications/
open -a /Applications/Peg.app
```

The first snip asks for **Screen Recording**. Grant it, then relaunch Peg —
macOS only hands the screen to an app after a restart. The build script signs
with the first code-signing identity it finds so the permission survives
rebuilds.

Requires macOS 14 or newer and a Swift toolchain (Xcode or the Command Line
Tools).

## Project layout

```
Sources/Peg
├── App         entry point, status item, hot keys, permissions, debug logging
├── Capture     screen capture, snip session, selection overlay, window lookup
├── Annotate    annotation model, renderer, canvas, editor
├── Scroll      frame receiver, matcher, stitcher, self tests
├── Record      GIF recorder and HUD/border
├── Shelf       clothesline panel, cards, hover preview
├── Pin         floating pin windows
├── History     history window and retention
├── Settings    preferences window and stored defaults
└── Support     displays, clipboard/storage, rounded corners
Tools
├── Design      the app mark, shared by both generators
├── MakeIcon    renders AppIcon.icns at build time
└── MakeBanner  renders docs/banner.png
```

## Development

```bash
swift build                 # compile
bash scripts/build-app.sh   # build, generate the icon, sign Peg.app
PEG_SELFTEST=1 .build/debug/Peg   # scroll-capture matcher/stitcher tests
PEG_DEMO=shelf|snip|overlay|settings|annotate  # open one UI without a capture
```

`PEG_DEBUG=1` adds a test channel: write a command to `/tmp/peg-cmd`
(`snip`, `record`, `hover:N`, `click:x,y`, …) and read `/tmp/peg-debug.log`.
It exists so automation never has to synthesise system-wide key events.

## Known limitations

- One display per selection; nothing spans screens.
- Scroll capture needs manual scrolling and refuses frames it cannot align
  confidently rather than guessing.
- Copying a GIF puts a still frame on the clipboard; drag the file for the
  animation.
- macOS 14+ only, and no notarization.

## License

MIT — see [LICENSE](LICENSE).
