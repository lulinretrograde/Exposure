# Exposure

A screenshot tool for macOS that lives in the menu bar. Capture an area, a window, the full screen or a scrolling page, mark it up, and copy, save, pin or upload it.

## Features

- **Capture:** area (on a frozen screen, with loupe and pixel nudging), optional adjusting and fixed ratios before the capture, window (no shadow, wallpaper, solid colour or transparent), fullscreen, scrolling (automatic or manual, down or up), repeat last area, delayed, add to the open image, text (OCR and QR codes).
- **After capture:** any mix of open editor, floating thumbnail, copy, save and upload. Files are written as PNG, JPEG or HEIC.
- **Uploads:** Amazon S3 and compatible stores (R2, B2, MinIO), plus custom HTTP uploaders that read and write ShareX `.sxcu` files. Catbox, 0x0.st and Imgur presets included. Uploads show progress and can be cancelled or tried again. Links are copied, can open in the browser, and are kept in a list.
- **Editor:** arrows (curved, several heads), lines, rectangles, ovals, text bubbles, freehand, highlighter, spotlight, numbered steps, magnifier, hand-drawn style. Pixelate or erase a selection or only the text in it. Crop, rotate, resize, plain background with padding and shadow, before and after GIF.
- **Precision:** auto-adjust selection to content, pick an object with Command-click, ruler to the nearest edge, guides, pipette with HEX, RGB and OKLCH, WCAG and APCA contrast.
- **Elsewhere:** pins that float above other windows, history with editable annotations, a size limit, filters and a search that also finds text inside captures (read on this Mac while it is idle), `exposure://` URL commands for Shortcuts, Raycast or scripts.

Press `?` in the editor for all shortcuts.

## Download

Get a zip from [Releases](https://github.com/lulinretrograde/Exposure/releases), unpack it and move Exposure to Applications. The builds need a Mac with Apple silicon and macOS 14 or later. Pick `Exposure` unless you want to try the Coffee edition described below.

The builds are not notarized by Apple, so macOS blocks the first launch. Open the app once, then go to System Settings, Privacy & Security, and click Open Anyway. After an update, macOS may ask for the Screen Recording permission again.

## Building

Requires macOS 14 or later and Swift 5.10 or later. Command Line Tools are enough.

```sh
scripts/bundle.sh --run        # builds build/Exposure.app and opens it
swift run ExposureSelfTest     # runs the checks
swift run -c release ExposureBench   # times the slow image operations
```

Exposure asks for the Screen Recording permission on first use. Automatic scrolling capture also needs Accessibility.

## Coffee edition

`coffee/` holds a second edition whose windows, menus and menu bar item are drawn by [Coffee](https://instant.coffee), a UI framework for Rust. Capturing, the area selector, the editor canvas, exports and uploads are the same Swift code in both, so the results are identical. It needs a Mac with Apple silicon and macOS 14 or later, and Rust from [rustup](https://rustup.rs) to build.

```sh
scripts/bundle-coffee.sh --run           # a development build with its own app ID and history
scripts/bundle-coffee.sh --release-id    # the one to ship: shares app ID, settings and history with Exposure
```

The two editions never run at the same time under the same app ID.

Made with Coffee: https://instant.coffee
