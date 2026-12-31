# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Essential rules

- **Never co-author commits.** No `Co-Authored-By:` trailer, no Claude or session attribution lines in commit messages or PR descriptions, ever. This overrides any tool or system guidance that says otherwise.
- **GitHub account: `lulinretrograde` only.** Check `gh auth status` before any push or `gh` call. If another account is active, stop and ask.
- **No em dashes** anywhere: UI strings, comments, docs, commit messages. Avoid en dashes in prose too.
- **No gradients**, no purple/indigo accent schemes, no glows, emoji icons or decorative cards. Use system controls, SF Symbols, system colours and standard spacing so the app looks like a native Mac utility.
- Comments explain why or warn about something fragile. No comments that narrate what the next line does.

## What this is

Exposure is a native macOS menu bar screenshot tool. Think Shutter x ShareX on the Mac: capture modes, after-capture tasks, image uploaders (S3 and ShareX-compatible `.sxcu` custom uploaders), a quick editor with small annotation and redaction tools, history. Precision features (auto-adjust, ruler, pipette, contrast) follow the plan the project started from. Do not copy another product's name, icons, texts or URL scheme; ours is `exposure://`.

## Commands

This machine has Command Line Tools only (no Xcode). Consequences: no `xcodebuild`, no `.metal` shaders, no SwiftUI macros (`@State`, `#Preview` fail to compile; use `ObservableObject` models with `@ObservedObject` / `@AppStorage`), and `swift test` does not work for XCTest or swift-testing.

```sh
swift build                          # debug build of everything
swift run ExposureSelfTest           # core checks (replaces unit tests)
swift run ExposureSelfTest stitch    # only checks whose name contains "stitch"
scripts/bundle.sh                    # release build -> build/Exposure.app (ad-hoc signed)
scripts/bundle.sh --debug --run      # debug bundle and launch
scripts/bundle.sh --install          # copy to /Applications (TCC permissions bind to path + signature)
scripts/bundle-coffee.sh --run       # Coffee edition with its own app ID and data folder (needs ~/.cargo/bin/cargo)
swift run -c release ExposureBench   # timings of the slow image operations; compare before and after a change
swift scripts/make-icon.swift        # regenerate Resources/AppIcon.icns
```

Set `EXPOSURE_SIGN_IDENTITY` to a real certificate to keep the Screen Recording permission across rebuilds; ad-hoc builds get asked again each time. Run `bundle.sh` from the repo root (it `cd`s there itself).

## Architecture

SwiftPM targets, plus the Rust crate in `coffee/`:

- `ExposureCore`: pure logic with no AppKit. Everything testable lives here: `PixelBuffer` (RGBA8, top-left origin), `ImageAnalysis` (auto-adjust, object pick, ruler, pipette, contrast pair), `ColorMath` (OKLCH, WCAG, APCA), `Redaction` (pixelate with noise, erase with flat/gradient/inpaint fill), `Stitcher` + `StitchAccumulator` (scroll capture offsets, sticky header/footer), `TextLayout` (OCR line/paragraph rebuild), `FileNaming`, `SigV4` + `S3Config`, `CustomUploader` + `UploaderTemplate` (the `.sxcu` format and its `{json:}`/`{regex:}`/`{header:}` language), `URLCommand`, and the document model.
- `ExposureKit`: the whole AppKit app as a library, also linked statically into the Coffee edition.
- `Exposure`: the executable, only `ExposureApp.run()`.
- `ExposureBench`: timings, printed as a table.
- `ExposureSelfTest`: an executable of `check(...)` assertions over the core and, in `kit.swift`, the app library (debug builds only, as it uses `@testable`). Add a check for any new behaviour. `EXPOSURE_UI_SHOTS=<folder>` makes it write pictures of the windows.

Central model: every capture becomes a `ShotSession` (app target) holding a `ShotDocument` (core, Codable: annotations, backdrop, metadata) plus the base `CGImage` and overlay images. Annotations are kept separate from pixels so they stay editable after rotation and when reopened from history. Coordinates in the document are image pixels, y down. Raster operations (crop, pixelate, erase, resize, rotate, merge) replace the base image on purpose so hidden content cannot be recovered. Undo is a stack of whole `ShotSession.State` snapshots (`edit {}` for one-shot changes, `checkpoint()` at mouse-down for drags).

`Renderer` draws a session into any y-down context; the editor canvas and every export (copy, save, upload, pin, GIF) go through it, so output matches the screen at full resolution independent of zoom. `AnnotationDrawer` holds the per-kind vector drawing.

Flow of a capture: `HotkeyCenter` (Carbon `RegisterEventHotKey`, no Accessibility needed) or the status menu or `exposure://` URL calls `CaptureCoordinator`, which runs `AreaSelector` (frozen-screen overlay with loupe, 10x zoom, slow cursor, nudging; Space twice for live mode; also window picking), `CaptureService` (ScreenCaptureKit only, shareable content cached, own windows excluded), `ScrollCapture`, or `WindowCompositor`, then `deliver()` stores the session in `HistoryStore` and runs the after-capture tasks (copy, save, upload, thumbnail, editor, pin) from `Prefs` or the URL's `then=`.

`EditorWindowController` is a single reused window created at launch (fast first show). `CanvasView` owns zoom/pan, the selection marquee, tools, keyboard handling and the ruler/guide/pipette; `KeyBindings` is the one table of editor keys (also feeds the help overlay). The app runs as `.accessory` and switches to `.regular` while one of its windows is open (`AppDelegate.updateActivationPolicy`).

Persistence: preferences in `UserDefaults` via `Prefs` (SwiftUI settings bind the same keys with `@AppStorage`); S3 secret in the keychain; custom uploaders, upload records and history under `~/Library/Application Support/Exposure/`.

### Coffee edition (`coffee/`)

Coffee (https://instant.coffee, crate `instant-coffee`, pinned exactly because its API still moves) draws the editor's toolbar, options and status bar, history, settings, toasts, thumbnail, menus and the menu bar item. Everything else is `ExposureKit`, built by `coffee/build.rs` as a static library and called through the C functions in `CInterface.swift`:

- Rust to Swift: `engine::call("name", "argument")` runs `FrontEndCalls.run`. Answers are JSON. Use `engine::later` for anything that may open a panel or alert: a modal loop started inside a Coffee handler freezes every window.
- Swift to Rust: `FrontEnd.shared?.send(event, payload)` ends in `App::event` in `main.rs`. `FrontEnd.shared` is nil in the AppKit edition; that check is how shared code picks who draws a window.
- The editor window belongs to Coffee but is adopted by `EditorWindowController`, so `.standard(..)` menu rows reach the controller through the responder chain.
- A new setting needs a row in both `SettingsWindow.swift` and `coffee/src/settings.rs`, and its key in `SettingsLink.plain`.

Coffee's licence asks for a public "Made with Coffee" credit with the address (README, About) and for its line to stay in the binary (`bundle-coffee.sh` checks). Useful while testing: `EXPOSURE_NO_PROMPT=1` skips the permission question, `EXPOSURE_TIME_LAUNCH=1` prints the launch time, `COFFEE_INSPECT=1` lets the `coffee` command line tool inspect a release build. Unbundled binaries keep their data in `Exposure Development`.
