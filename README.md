# Exposure

A screenshot tool for macOS that lives in the menu bar. Capture an area, a window, the full screen or a scrolling page, mark it up, and copy, save, pin or upload it.

## Features

- **Capture:** area (on a frozen screen, with loupe and pixel nudging), window (no shadow, wallpaper, solid colour or transparent), fullscreen, scrolling (automatic or manual, down or up), repeat last area, delayed, add to the open image, text (OCR and QR codes).
- **After capture:** any mix of open editor, floating thumbnail, copy, save and upload.
- **Uploads:** Amazon S3 and compatible stores (R2, B2, MinIO), plus custom HTTP uploaders that read and write ShareX `.sxcu` files. Catbox, 0x0.st and Imgur presets included. Links are copied, can open in the browser, and are kept in a list.
- **Editor:** arrows (curved, several heads), lines, rectangles, ovals, text bubbles, freehand, highlighter, spotlight, numbered steps, magnifier, hand-drawn style. Pixelate or erase a selection or only the text in it. Crop, rotate, resize, plain background with padding and shadow, before and after GIF.
- **Precision:** auto-adjust selection to content, pick an object with Command-click, ruler to the nearest edge, guides, pipette with HEX, RGB and OKLCH, WCAG and APCA contrast.
- **Elsewhere:** pins that float above other windows, history with editable annotations, `exposure://` URL commands for Shortcuts, Raycast or scripts.

Press `?` in the editor for all shortcuts.

## Building

Requires macOS 14 or later and Swift 5.10 or later. Command Line Tools are enough.

```sh
scripts/bundle.sh --run        # builds build/Exposure.app and opens it
swift run ExposureSelfTest     # runs the core checks
```

Exposure asks for the Screen Recording permission on first use. Automatic scrolling capture also needs Accessibility.
