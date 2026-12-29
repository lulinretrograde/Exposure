import AppKit
import Combine
import ExposureCore

// The functions other languages link against. Main thread only. Strings are UTF-8; the ones returned by
// `exposure_call` belong to the caller, who gives them back to `exposure_free`.

public typealias ExposureEvent = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void

@MainActor private var changes: AnyCancellable?

/// Starts everything except windows and the menu bar item. `event` is called with a name and a payload.
@_cdecl("exposure_start")
public func exposureStart(_ event: @escaping ExposureEvent) {
    MainActor.assumeIsolated {
        AppActions.quitIfAlreadyRunning()
        Prefs.registerDefaults()
        FrontEnd.shared = FrontEnd { name, payload in name.withCString { n in payload.withCString { p in event(n, p) } } }
        _ = EditorWindowController.shared
        func registerHotkeys() {
            HotkeyCenter.shared.registerAll { a in MainActor.assumeIsolated { CaptureCoordinator.shared.perform(a) } }
        }
        registerHotkeys()
        NotificationCenter.default.addObserver(forName: .hotkeysChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { registerHotkeys(); FrontEnd.shared?.send("menu") }
        }
        // `objectWillChange` fires before the change, so look on the next turn; many changes in one turn are one event.
        changes = Publishers.Merge(HistoryStore.shared.objectWillChange, UploadService.shared.objectWillChange)
            .debounce(for: .milliseconds(30), scheduler: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated { FrontEnd.shared?.send("changed") } }
        Task { await CaptureService.shared.refresh() }
    }
}

/// A view to host, as a reference the caller owns (+1), or null for an unknown name.
@_cdecl("exposure_view")
public func exposureView(_ name: UnsafePointer<CChar>) -> UnsafeMutableRawPointer? {
    let name = String(cString: name)
    return MainActor.assumeIsolated {
        let view: NSView? = switch name {
        case "canvas": EditorWindowController.shared.canvas
        case let n where n.hasPrefix("shortcut:"): recorder(String(n.dropFirst(9)))
        default: nil
        }
        return view.map { Unmanaged.passRetained($0).toOpaque() }
    }
}

@MainActor private func recorder(_ action: String) -> NSView {
    let v = ShortcutRecorderView()
    v.bezelStyle = .rounded
    v.action_ = HotkeyAction(rawValue: action)
    v.refresh()
    return v
}

/// Keeps a small panel above everything, including full-screen apps.
@_cdecl("exposure_float")
public func exposureFloat(_ window: UnsafeMutableRawPointer) {
    let w = Unmanaged<NSWindow>.fromOpaque(window).takeUnretainedValue()
    MainActor.assumeIsolated {
        w.level = .statusBar
        w.hidesOnDeactivate = false
        w.hasShadow = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }
}

@_cdecl("exposure_adopt_editor")
public func exposureAdoptEditor(_ window: UnsafeMutableRawPointer) {
    let w = Unmanaged<NSWindow>.fromOpaque(window).takeUnretainedValue()
    MainActor.assumeIsolated { EditorWindowController.shared.adopt(w) }
}

/// Runs `name` with a text argument. Returns text, or null when there is nothing to say.
@_cdecl("exposure_call")
public func exposureCall(_ name: UnsafePointer<CChar>, _ argument: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let name = String(cString: name), argument = String(cString: argument)
    return MainActor.assumeIsolated { FrontEndCalls.run(name, argument) }.flatMap { strdup($0) }
}

@_cdecl("exposure_free")
public func exposureFree(_ s: UnsafeMutablePointer<CChar>?) { free(s) }
