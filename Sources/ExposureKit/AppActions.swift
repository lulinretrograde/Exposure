import AppKit
import ExposureCore

/// What the app does for the system or the menus, whichever front end draws them.
@MainActor
enum AppActions {
    /// The capture part of the menu bar menu. Nil is a separator.
    static let captureRows: [(title: String, action: HotkeyAction)?] = [
        ("Capture Area", .area), ("Capture Fullscreen", .fullscreen), ("Capture Window", .window), ("Capture Scrolling", .scrolling),
        ("Capture Scrolling Upwards", .scrollingReverse), ("Repeat Last Area", .repeatArea), ("Capture in 3 Seconds", .delayed),
        nil,
        ("Capture Text", .ocr),
        nil,
        ("Open from Clipboard", .loadClipboard), ("Open File…", .loadFile),
    ]

    /// Both editions ship with the same app ID and write the same history, so only one may run.
    static func quitIfAlreadyRunning() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let me = NSRunningApplication.current
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != me && !$0.isTerminated }) else { return }
        other.activate()
        exit(0)
    }

    static func open(_ url: URL) {
        if url.scheme == "exposure" {
            if let cmd = URLCommand.parse(url) { CaptureCoordinator.shared.handle(cmd) }
        } else if url.pathExtension.lowercased() == "sxcu" {
            do {
                let u = try UploadService.shared.importSXCU(url)
                Toast.show("Uploader added", detail: u.displayName, action: ("Settings", { SettingsWindow.show(tab: .destinations) }))
            } catch { Toast.show("Could not import uploader", detail: error.localizedDescription) }
        } else {
            CaptureCoordinator.shared.open(file: url)
        }
    }

    /// A copy, save or history write that is still running finishes before the app goes away.
    static func whenReadyToQuit(_ done: @escaping @MainActor () -> Void) {
        EditorWindowController.shared.storeIfVisible()
        func check() {
            HistoryStore.shared.whenIdle {
                if Output.isBusy { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check) } else { done() }
            }
        }
        check()
    }
}
