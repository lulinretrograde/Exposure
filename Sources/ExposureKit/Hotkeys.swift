import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A global shortcut: virtual key code plus Carbon modifier mask.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }

    init?(event: NSEvent) {
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var m: UInt32 = 0
        if f.contains(.command) { m |= UInt32(cmdKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        // Function keys may stand alone; everything else needs a modifier.
        let isFn = Self.fKeys[UInt32(event.keyCode)] != nil
        guard m != 0 || isFn else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: m)
    }

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + (Self.keyNames[keyCode] ?? Self.fKeys[keyCode] ?? "#\(keyCode)")
    }

    /// The way Coffee writes shortcuts, for example "shift-cmd-1". Empty for keys it has no name for.
    var chord: String {
        let names = ["Space": "space", "↩": "enter", "⎋": "escape", "⌫": "backspace", "⇥": "tab", "←": "left", "→": "right", "↑": "up", "↓": "down"]
        let key: String
        if let n = Self.keyNames[keyCode] { key = names[n] ?? n.lowercased() } else if let f = Self.fKeys[keyCode], Int(f.dropFirst())! <= 12 { key = f.lowercased() } else { return "" }
        let mods = [(controlKey, "ctrl"), (optionKey, "alt"), (shiftKey, "shift"), (cmdKey, "cmd")].filter { modifiers & UInt32($0.0) != 0 }
        return (mods.map(\.1) + [key]).joined(separator: "-")
    }

    static let fKeys: [UInt32: String] = [
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4", UInt32(kVK_F5): "F5",
        UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8", UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10",
        UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12", UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15",
        UInt32(kVK_F16): "F16", UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18", UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20",
    ]

    static let keyNames: [UInt32: String] = {
        let pairs: [(Int, String)] = [
            (kVK_ANSI_A, "A"), (kVK_ANSI_B, "B"), (kVK_ANSI_C, "C"), (kVK_ANSI_D, "D"), (kVK_ANSI_E, "E"), (kVK_ANSI_F, "F"),
            (kVK_ANSI_G, "G"), (kVK_ANSI_H, "H"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"), (kVK_ANSI_K, "K"), (kVK_ANSI_L, "L"),
            (kVK_ANSI_M, "M"), (kVK_ANSI_N, "N"), (kVK_ANSI_O, "O"), (kVK_ANSI_P, "P"), (kVK_ANSI_Q, "Q"), (kVK_ANSI_R, "R"),
            (kVK_ANSI_S, "S"), (kVK_ANSI_T, "T"), (kVK_ANSI_U, "U"), (kVK_ANSI_V, "V"), (kVK_ANSI_W, "W"), (kVK_ANSI_X, "X"),
            (kVK_ANSI_Y, "Y"), (kVK_ANSI_Z, "Z"), (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"),
            (kVK_ANSI_4, "4"), (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9"),
            (kVK_Space, "Space"), (kVK_Return, "↩"), (kVK_Escape, "⎋"), (kVK_Delete, "⌫"), (kVK_Tab, "⇥"),
            (kVK_ANSI_Minus, "-"), (kVK_ANSI_Equal, "="), (kVK_ANSI_LeftBracket, "["), (kVK_ANSI_RightBracket, "]"),
            (kVK_ANSI_Semicolon, ";"), (kVK_ANSI_Quote, "'"), (kVK_ANSI_Comma, ","), (kVK_ANSI_Period, "."), (kVK_ANSI_Slash, "/"),
            (kVK_LeftArrow, "←"), (kVK_RightArrow, "→"), (kVK_UpArrow, "↑"), (kVK_DownArrow, "↓"),
        ]
        return Dictionary(uniqueKeysWithValues: pairs.map { (UInt32($0.0), $0.1) })
    }()
}

enum HotkeyAction: String, CaseIterable, Identifiable {
    case fullscreen, area, window, scrolling, scrollingReverse, repeatArea, delayed, append, ocr, loadClipboard, loadFile, copyLast
    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullscreen: "Fullscreen capture"
        case .area: "Area capture"
        case .window: "Window capture"
        case .scrolling: "Scrolling capture"
        case .scrollingReverse: "Scrolling capture (upwards)"
        case .repeatArea: "Repeat area"
        case .delayed: "Delayed capture"
        case .append: "Add capture to open image"
        case .ocr: "Capture text (OCR)"
        case .loadClipboard: "Open image from clipboard"
        case .loadFile: "Open image file"
        case .copyLast: "Copy last capture"
        }
    }

    var defaultShortcut: Shortcut? {
        let cs = UInt32(cmdKey | shiftKey)
        switch self {
        case .fullscreen: return Shortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: cs)
        case .area: return Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: cs)
        case .window: return Shortcut(keyCode: UInt32(kVK_ANSI_7), modifiers: cs)
        case .scrolling: return Shortcut(keyCode: UInt32(kVK_ANSI_8), modifiers: cs)
        case .repeatArea: return Shortcut(keyCode: UInt32(kVK_ANSI_9), modifiers: cs)
        case .ocr: return Shortcut(keyCode: UInt32(kVK_ANSI_O), modifiers: UInt32(controlKey | optionKey | cmdKey))
        default: return nil
        }
    }

    private var defaultsKey: String { "hotkey.\(rawValue)" }

    var shortcut: Shortcut? {
        get {
            let d = UserDefaults.standard
            if d.object(forKey: defaultsKey) == nil { return defaultShortcut }
            guard let data = d.data(forKey: defaultsKey) else { return nil }  // explicitly cleared
            return try? JSONDecoder().decode(Shortcut.self, from: data)
        }
        nonmutating set {
            let d = UserDefaults.standard
            if let s = newValue { d.set(try? JSONEncoder().encode(s), forKey: defaultsKey) } else { d.set("none", forKey: defaultsKey) }
            NotificationCenter.default.post(name: .hotkeysChanged, object: nil)
        }
    }
}

extension Notification.Name {
    static let hotkeysChanged = Notification.Name("ExposureHotkeysChanged")
}

/// Carbon `RegisterEventHotKey`: global shortcuts without the Accessibility permission an event tap would need.
final class HotkeyCenter {
    static let shared = HotkeyCenter()
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: () -> Void] = [:]
    private var installed = false
    var isSuspended = false  // while the settings recorder listens

    func registerAll(_ perform: @escaping (HotkeyAction) -> Void) {
        unregisterAll()
        installIfNeeded()
        for (i, action) in HotkeyAction.allCases.enumerated() {
            guard let s = action.shortcut else { continue }
            let id = UInt32(i + 1)
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x4558_504F), id: id)  // 'EXPO'
            if RegisterEventHotKey(s.keyCode, s.modifiers, hkID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                refs[id] = ref
                handlers[id] = { perform(action) }
            } else {
                NSLog("Exposure: could not register hotkey \(s.display) for \(action.rawValue)")
            }
        }
    }

    func unregisterAll() {
        for (_, r) in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
        handlers.removeAll()
    }

    fileprivate func fire(_ id: UInt32) {
        guard !isSuspended else { return }
        handlers[id]?()
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            DispatchQueue.main.async { HotkeyCenter.shared.fire(hk.id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

// MARK: Recorder for the settings window

final class ShortcutRecorderView: NSButton {
    var action_: HotkeyAction?
    var onChange: (() -> Void)?
    private var recording = false { didSet { refresh() } }

    override var acceptsFirstResponder: Bool { true }

    private var heldModifiers = ""

    func refresh() {
        if recording { title = heldModifiers.isEmpty ? "Type shortcut…" : heldModifiers + "…" } else {
            title = action_?.shortcut?.display ?? "None"
        }
    }

    override func flagsChanged(with event: NSEvent) {
        guard recording else { return super.flagsChanged(with: event) }
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        heldModifiers = (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "")
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        recording = true
        HotkeyCenter.shared.isSuspended = true
        window?.makeFirstResponder(self)
    }

    override func resignFirstResponder() -> Bool {
        heldModifiers = ""
        recording = false
        HotkeyCenter.shared.isSuspended = false
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        if event.keyCode == UInt16(kVK_Escape) { window?.makeFirstResponder(nil); return }
        if event.keyCode == UInt16(kVK_Delete) {
            action_?.shortcut = nil
        } else if let s = Shortcut(event: event) {
            action_?.shortcut = s
        } else {
            NSSound.beep(); return
        }
        onChange?()
        window?.makeFirstResponder(nil)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if recording { keyDown(with: event); return true }
        return super.performKeyEquivalent(with: event)
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let action: HotkeyAction
    func makeNSView(context: Context) -> ShortcutRecorderView {
        let v = ShortcutRecorderView()
        v.bezelStyle = .rounded
        v.action_ = action
        v.refresh()
        return v
    }
    func updateNSView(_ v: ShortcutRecorderView, context: Context) { v.refresh() }
}
