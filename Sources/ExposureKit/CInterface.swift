import AppKit
import ExposureCore

// The functions other languages link against. Main thread only. Strings are UTF-8; the ones returned by
// `exposure_call` belong to the caller, who gives them back to `exposure_free`.

public typealias ExposureEvent = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void

/// Starts everything except windows and the menu bar item. `event` is called with a name and a payload.
@_cdecl("exposure_start")
public func exposureStart(_ event: @escaping ExposureEvent) {
    MainActor.assumeIsolated {
        Prefs.registerDefaults()
        FrontEnd.shared = FrontEnd { name, payload in name.withCString { n in payload.withCString { p in event(n, p) } } }
        _ = EditorWindowController.shared
        HotkeyCenter.shared.registerAll { a in MainActor.assumeIsolated { CaptureCoordinator.shared.perform(a) } }
        NotificationCenter.default.addObserver(forName: .hotkeysChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                HotkeyCenter.shared.registerAll { a in MainActor.assumeIsolated { CaptureCoordinator.shared.perform(a) } }
            }
        }
        Task { await CaptureService.shared.refresh() }
        Signposts.launched()
    }
}

/// A view to host, as a reference the caller owns (+1), or null for an unknown name.
@_cdecl("exposure_view")
public func exposureView(_ name: UnsafePointer<CChar>) -> UnsafeMutableRawPointer? {
    let name = String(cString: name)
    return MainActor.assumeIsolated {
        let view: NSView? = switch name {
        case "canvas": EditorWindowController.shared.canvas
        default: nil
        }
        return view.map { Unmanaged.passRetained($0).toOpaque() }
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

@MainActor
enum FrontEndCalls {
    static func run(_ name: String, _ arg: String) -> String? {
        switch name {
        case "perform":
            if let a = HotkeyAction(rawValue: arg) { CaptureCoordinator.shared.perform(a) }
        case "open-file":
            CaptureCoordinator.shared.open(file: URL(fileURLWithPath: arg))
        case "tool":
            if let t = Tool(rawValue: arg) { EditorWindowController.shared.canvas.tool = t }
        case "editor-shown": EditorWindowController.shared.windowShown()
        case "state":
            let c = EditorWindowController.shared.canvas
            return "tool=\(c.tool.rawValue) annotations=\(c.session?.document.annotations.count ?? -1) marquee=\(c.marquee.map { "\($0)" } ?? "none") key=\(c.window?.isKeyWindow ?? false) first=\(String(describing: c.window?.firstResponder)) active=\(NSApp.isActive)"
        default:
            NSLog("Exposure: unknown call \(name)")
        }
        return nil
    }
}
