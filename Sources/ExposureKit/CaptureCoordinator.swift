import AppKit
import ExposureCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Runs a capture mode and then the after-capture tasks (from Settings, or from a URL's `then=`).
@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()
    private var busy = false
    private(set) var last: ShotSession?

    func perform(_ action: HotkeyAction) {
        switch action {
        case .fullscreen: capture(.fullscreen)
        case .area: capture(.area)
        case .window: capture(.window)
        case .scrolling: capture(.scrolling)
        case .scrollingReverse: capture(.scrollingReverse)
        case .repeatArea: capture(.repeatArea)
        case .delayed: capture(.delayed, delay: 3)
        case .append: capture(.append)
        case .ocr: capture(.ocr)
        case .loadClipboard: loadClipboard()
        case .loadFile: loadFile()
        case .copyLast:
            if let s = last ?? HistoryStore.shared.entries.first.flatMap({ HistoryStore.shared.load($0.id) }) {
                Output.copyWithToast(s, message: "Last capture copied")
            }
        }
    }

    func capture(_ mode: CaptureMode, delay: Int? = nil, then: [AfterAction]? = nil) {
        guard !busy, !AreaSelector.isActive else { return }
        guard Permissions.ensureScreenRecording() else { return }
        busy = true
        Signposts.captureRequested()
        Task { @MainActor in
            defer { busy = false }
            do {
                try await run(mode, delay: delay, then: then)
            } catch {
                Toast.show("Capture failed", detail: error.localizedDescription)
            }
        }
    }

    private func run(_ mode: CaptureMode, delay: Int?, then: [AfterAction]?) async throws {
        switch mode {
        case .fullscreen:
            let c = try await CaptureService.shared.capture(screen: CaptureService.screenUnderCursor(), mode: "fullscreen")
            deliver(c, then: then)

        case .delayed:
            await withCheckedContinuation { cont in Countdown.run(seconds: delay ?? 3) { cont.resume() } }
            let c = try await CaptureService.shared.capture(screen: CaptureService.screenUnderCursor(), mode: "delayed")
            deliver(c, then: then)

        case .area, .append, .ocr:
            let hint = mode == .ocr ? "Select the text to copy" : nil
            guard case let .area(rect, screen, frozen) = await AreaSelector.select(mode: .area, hint: hint) else { return }
            var c: Capture
            if let f = frozen, let crop = f.image.cropping(to: CGRect(x: rect.minX * f.scale, y: rect.minY * f.scale, width: rect.width * f.scale, height: rect.height * f.scale).integral) {
                c = f
                c.image = crop
                c.rect = rect
            } else {
                try await Task.sleep(nanoseconds: 60_000_000)
                c = try await CaptureService.shared.capture(screen: screen, rect: rect, mode: "area")
            }
            c.mode = mode == .ocr ? "ocr" : "area"
            Prefs.storeRepeat(rect: rect, displayID: CaptureService.displayID(of: screen))
            if mode == .ocr {
                await TextRecognition.copyText(from: c.image)
            } else if mode == .append, let open = EditorWindowController.shared.session {
                open.edit { $0.append(image: c.image, scale: c.scale) }
                EditorWindowController.shared.showAndFit()
            } else {
                deliver(c, then: then)
            }

        case .repeatArea:
            guard let (rect, display) = Prefs.repeatArea, let screen = CaptureService.screen(for: display) else {
                Toast.show("No area to repeat yet", detail: "Capture an area first.")
                return
            }
            let c = try await CaptureService.shared.capture(screen: screen, rect: rect, mode: "area")
            deliver(c, then: then)

        case .window:
            guard case let .window(w, screen, _) = await AreaSelector.select(mode: .window) else { return }
            let style = Prefs.windowBackground
            let raw = try await CaptureService.shared.capture(window: w, scale: screen.backingScaleFactor, trimShadow: style == .trimShadow)
            let img = WindowCompositor.compose(raw, style: style, screen: screen, scale: screen.backingScaleFactor)
            var c = Capture(image: img, scale: screen.backingScaleFactor, colorSpace: img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                            displayID: CaptureService.displayID(of: screen), rect: w.frame, mode: "window")
            c.sourceApp = w.owningApplication?.applicationName ?? ""
            c.sourceWindow = w.title ?? ""
            deliver(c, then: then)

        case .scrolling, .scrollingReverse:
            if let c = await ScrollCapture().run(upwards: mode == .scrollingReverse) { deliver(c, then: then) }
        }
    }

    func deliver(_ c: Capture, then: [AfterAction]? = nil) {
        let s = ShotSession(capture: c)
        deliver(s, then: then)
    }

    func deliver(_ s: ShotSession, then: [AfterAction]? = nil) {
        last = s
        Signposts.captured()
        HistoryStore.shared.store(s)
        HistoryTextIndexer.shared.wake()
        var actions = then ?? []
        if then == nil {
            if Prefs.afterCopy { actions.append(.copy) }
            if Prefs.afterSave { actions.append(.save) }
            if UserDefaults.standard.bool(forKey: "after.upload") { actions.append(.upload) }
            if Prefs.afterThumbnail { actions.append(.thumbnail) }
            if Prefs.afterEditor { actions.append(.edit) }
            if actions.isEmpty { actions = [.edit] }
        }
        // Asked before anything opens, so the panel is not hidden behind the editor.
        let folder = actions.contains(.save) ? Output.chooseFolderIfNeeded() : nil
        let copies = actions.contains(.copy)
        if copies || folder != nil {
            Task {
                var messages: [String] = []
                if copies, await Output.copy(s) { messages.append("Copied") }
                if let folder, let u = await Output.save(s, to: folder) { messages.append("Saved as \(u.lastPathComponent)") }
                if !messages.isEmpty, !actions.contains(.edit), !actions.contains(.upload) {
                    Toast.show(messages.joined(separator: ". "), detail: nil)
                }
            }
        }
        for a in actions {
            switch a {
            case .copy, .save: break
            case .upload: Output.upload(s)
            case .pin: PinWindow.show(s)
            case .thumbnail: ThumbnailPanel.show(s)
            case .edit: EditorWindowController.shared.open(s)
            }
        }
    }

    func loadClipboard() {
        guard let ns = NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.first as? NSImage, let img = ImageUtil.cgImage(from: ns) else {
            Toast.show("No image on the clipboard", detail: nil)
            return
        }
        let scale = CGFloat(img.width) / max(ns.size.width, 1)
        let s = ShotSession(image: img, scale: max(1, scale.rounded()), mode: "clipboard")
        HistoryStore.shared.store(s)
        EditorWindowController.shared.open(s)
    }

    func loadFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let url = p.url else { return }
        open(file: url)
    }

    func open(file url: URL) {
        guard let ns = NSImage(contentsOf: url), let img = ImageUtil.cgImage(from: ns) else {
            Toast.show("Could not open the image", detail: url.lastPathComponent)
            return
        }
        let scale = CGFloat(img.width) / max(ns.size.width, 1)
        let s = ShotSession(image: img, scale: max(1, scale.rounded()), mode: "file")
        s.document.sourceWindow = url.deletingPathExtension().lastPathComponent
        HistoryStore.shared.store(s)
        EditorWindowController.shared.open(s)
    }

    func handle(_ cmd: URLCommand) {
        guard Prefs.urlAPI else {
            Toast.show("URL commands are turned off", detail: "Turn them on in Settings, Advanced.")
            return
        }
        switch cmd {
        case .show: EditorWindowController.shared.reopen()
        case let .grab(mode, delay, then): capture(mode, delay: delay, then: then.isEmpty ? nil : then)
        case .ocr: capture(.ocr)
        case .loadClipboard: loadClipboard()
        case .loadFile: loadFile()
        case .uploads: HistoryWindow.show(uploads: true)
        case .settings: SettingsWindow.show()
        }
    }
}

enum Permissions {
    /// EXPOSURE_NO_PROMPT=1 leaves the question out, for test runs with nobody there to answer.
    @MainActor
    static func askAtLaunch() {
        if ProcessInfo.processInfo.environment["EXPOSURE_NO_PROMPT"] == nil { _ = ensureScreenRecording() }
    }

    @MainActor
    static func ensureScreenRecording() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        let alert = NSAlert()
        alert.messageText = "Allow screen recording"
        alert.informativeText = "Exposure needs the Screen Recording permission to take screenshots. macOS will ask you to allow it in System Settings, Privacy & Security. You may need to quit and reopen Exposure afterwards."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
        return CGPreflightScreenCaptureAccess()
    }
}
