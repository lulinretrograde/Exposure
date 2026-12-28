import AppKit

/// Set when another front end (the Coffee edition) draws the windows. Nil in the AppKit edition.
/// Capturing, hotkeys, the area selector, pins and the canvas stay the same in both.
@MainActor
final class FrontEnd {
    static var shared: FrontEnd?
    private let deliver: (String, String) -> Void

    init(_ deliver: @escaping (String, String) -> Void) { self.deliver = deliver }

    func send(_ event: String, _ payload: String = "") { deliver(event, payload) }

    func send(_ event: String, json: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return }
        deliver(event, String(decoding: d, as: UTF8.self))
    }
}

/// Regular app (Dock icon, menu bar) only while one of our windows is open.
@MainActor
enum Activation {
    static func windowOpened() { if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) } }

    static func windowClosed() {
        DispatchQueue.main.async {
            let visible = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
            if !visible { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
