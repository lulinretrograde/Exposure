import AppKit
import ExposureCore
import ScreenCaptureKit

enum SelectionResult {
    /// `rect` is in display-local points, top-left origin. `frozen` is set when the screen was frozen.
    case area(rect: CGRect, screen: NSScreen, frozen: Capture?)
    case window(SCWindow, screen: NSScreen, frozen: Capture?)
    case cancelled
}

enum SelectorMode { case area, window }

/// Full-screen overlay for picking an area or a window on the screen under the cursor.
/// By default the screen is frozen first (menus and tooltips stay put); Space twice switches to the live legacy mode.
@MainActor
final class AreaSelector {
    private static var active: SelectorWindow?

    static var isActive: Bool { active != nil }

    static func select(mode: SelectorMode, hint: String? = nil) async -> SelectionResult {
        guard active == nil else { return .cancelled }
        let screen = CaptureService.screenUnderCursor()
        var frozen: Capture?
        if mode == .window || !Prefs.legacyArea {
            frozen = try? await CaptureService.shared.capture(screen: screen, mode: "area")
        }
        var windows: [(SCWindow, CGRect)] = []
        if mode == .window {
            // The list first: it refreshes the content the display frame is read from.
            let found = await CaptureService.shared.windows(on: screen)
            let disp = CaptureService.shared.displayFrame(CaptureService.displayID(of: screen)) ?? .zero
            windows = found.map { localize($0, disp) }
        }
        return await withCheckedContinuation { cont in
            let w = SelectorWindow(screen: screen, mode: mode, frozen: frozen, windows: windows, hint: hint) { result in
                active?.orderOut(nil)
                active = nil
                cont.resume(returning: result)
            }
            active = w
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            Signposts.overlayShown()
        }
    }

    /// Window frame (global, top-left) to display-local view coordinates.
    private static func localize(_ w: SCWindow, _ disp: CGRect) -> (SCWindow, CGRect) {
        (w, w.frame.offsetBy(dx: -disp.minX, dy: -disp.minY))
    }
}

final class SelectorWindow: NSWindow {
    init(screen: NSScreen, mode: SelectorMode, frozen: Capture?, windows: [(SCWindow, CGRect)], hint: String?, done: @escaping (SelectionResult) -> Void) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        setFrame(screen.frame, display: false)
        let v = SelectorView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen, mode: mode, frozen: frozen, windows: windows, hint: hint, done: done)
        contentView = v
        makeFirstResponder(v)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class SelectorView: NSView {
    private let screen: NSScreen
    private let mode: SelectorMode
    private var frozen: Capture?
    private var frozenPixels: PixelBuffer?
    private let windows: [(SCWindow, CGRect)]
    private let hint: String?
    private let done: (SelectionResult) -> Void
    private var finished = false

    private var cursor = NSPoint.zero       // virtual cursor, view points (top-left origin)
    private var anchor: NSPoint?
    private var rect: CGRect?
    private var loupe = true
    private var zoomAnchor: NSPoint?        // set while Z is held
    private var decoupled = false
    private var lastSpace: TimeInterval = 0
    private var hovered: Int?
    private var cursorHidden = false
    private var aspect = SelectionGeometry.Aspect.free
    /// With "adjust before capturing" on, letting go keeps the rectangle here until it is confirmed.
    private var adjusting = false
    private enum Drag { case new, move(from: NSPoint, original: CGRect), resize(dx: Int, dy: Int) }
    private var drag = Drag.new
    private let art = SelectorArt()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var scale: CGFloat { screen.backingScaleFactor }

    init(frame: NSRect, screen: NSScreen, mode: SelectorMode, frozen: Capture?, windows: [(SCWindow, CGRect)], hint: String?, done: @escaping (SelectionResult) -> Void) {
        self.screen = screen
        self.mode = mode
        self.frozen = frozen
        self.windows = windows
        self.hint = hint
        self.done = done
        frozenPixels = frozen.flatMap { PixelBuffer(cgImage: $0.image) }
        super.init(frame: frame)
        let m = NSEvent.mouseLocation
        cursor = NSPoint(x: m.x - screen.frame.minX, y: screen.frame.maxY - m.y)
        updateHover()
        art.frame = bounds
        art.autoresizingMask = [.width, .height]
        art.setImage(frozen?.image)
        addSubview(art)
        if mode == .area { hideCursor() }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    // Everything is handled here; the art view only shows it.
    override func hitTest(_ point: NSPoint) -> NSView? { self }

    /// `NSCursor.hide` and `unhide` count, so each hide needs exactly one unhide.
    private func hideCursor() { if !cursorHidden { NSCursor.hide(); cursorHidden = true } }
    private func showCursor() { if cursorHidden { NSCursor.unhide(); cursorHidden = false } }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    private func finish(_ r: SelectionResult) {
        guard !finished else { return }
        finished = true
        recouple()
        showCursor()
        done(r)
    }

    // MARK: Cursor handling

    private func snap(_ p: NSPoint) -> NSPoint {
        NSPoint(x: (p.x * scale).rounded() / scale, y: (p.y * scale).rounded() / scale)
    }

    private func moveCursor(_ e: NSEvent) {
        let slow = e.modifierFlags.contains(.command)
        let factor: CGFloat? = zoomAnchor != nil ? 0.1 : slow ? 0.2 : nil
        if let f = factor {
            if !decoupled { CGAssociateMouseAndMouseCursorPosition(0); decoupled = true }
            cursor = NSPoint(x: cursor.x + e.deltaX * f, y: cursor.y + e.deltaY * f)
        } else {
            if decoupled { recouple() }
            let p = convert(e.locationInWindow, from: nil)
            cursor = p
        }
        cursor.x = min(max(cursor.x, 0), bounds.width)
        cursor.y = min(max(cursor.y, 0), bounds.height)
        cursor = snap(cursor)
    }

    /// Re-attaches the system cursor at the virtual cursor's position.
    private func recouple() {
        guard decoupled else { return }
        decoupled = false
        let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let global = CGPoint(x: screen.frame.minX + cursor.x, y: primaryH - (screen.frame.maxY - cursor.y))
        CGWarpMouseCursorPosition(global)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private func updateRect(shift: Bool) {
        let ratio = shift ? 1 : aspect.ratio
        switch drag {
        case .new:
            guard let a = anchor else { return }
            rect = snap(SelectionGeometry.rect(from: a, to: cursor, ratio: ratio, in: bounds))
        case let .move(from, original):
            rect = snap(SelectionGeometry.move(original, dx: cursor.x - from.x, dy: cursor.y - from.y, in: bounds))
        case let .resize(dx, dy):
            guard let r = rect else { return }
            if ratio == nil || (dx != 0 && dy != 0) {
                guard let a = anchor, dx != 0, dy != 0 else { rect = SelectionGeometry.resize(r, dx: dx, dy: dy, to: cursor, ratio: nil, in: bounds); return }
                rect = snap(SelectionGeometry.rect(from: a, to: cursor, ratio: ratio, in: bounds))
            } else {
                // A side cannot move alone while the ratio is locked: it pulls the corner with it.
                let corner = NSPoint(x: dx == 0 ? r.maxX : cursor.x, y: dy == 0 ? r.maxY : cursor.y)
                let fixed = NSPoint(x: dx < 0 ? r.maxX : r.minX, y: dy < 0 ? r.maxY : r.minY)
                let long = dx != 0 ? NSPoint(x: corner.x, y: fixed.y) : NSPoint(x: fixed.x, y: corner.y)
                rect = snap(SelectionGeometry.rect(from: fixed, to: long, ratio: r.width >= r.height ? ratio : ratio.map { 1 / $0 }, in: bounds))
            }
        }
    }

    private func snap(_ r: CGRect) -> CGRect {
        let a = snap(r.origin), b = snap(NSPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    private func updateHover() {
        guard mode == .window else { return }
        hovered = windows.firstIndex { $0.1.contains(cursor) }
    }

    // MARK: Events

    override func mouseMoved(with e: NSEvent) { moveCursor(e); updateHover(); refresh() }

    override func mouseDown(with e: NSEvent) {
        moveCursor(e)
        defer { refresh() }
        guard mode == .area else { return }
        if adjusting, let r = rect, let grip = SelectionGeometry.grip(at: cursor, of: r, slop: 8) {
            if e.clickCount == 2, grip == .inside { confirm(); return }
            switch grip {
            case .inside: drag = .move(from: cursor, original: r)
            case let .edge(dx, dy):
                drag = .resize(dx: dx, dy: dy)
                anchor = NSPoint(x: dx < 0 ? r.maxX : r.minX, y: dy < 0 ? r.maxY : r.minY)
            }
            return
        }
        adjusting = false
        drag = .new
        anchor = cursor
        rect = nil
    }

    override func mouseDragged(with e: NSEvent) {
        moveCursor(e)
        if mode == .area { updateRect(shift: e.modifierFlags.contains(.shift)) }
        refresh()
    }

    override func mouseUp(with e: NSEvent) {
        moveCursor(e)
        switch mode {
        case .window:
            if let i = hovered { finish(.window(windows[i].0, screen: screen, frozen: frozen)) }
        case .area:
            guard !finished else { return }
            if let r = rect, r.width >= 2, r.height >= 2 {
                if Prefs.adjustArea {
                    adjusting = true
                    anchor = nil
                    refresh()
                } else { confirm() }
            } else {
                // A click without dragging takes the whole screen.
                finish(.area(rect: bounds, screen: screen, frozen: frozen))
            }
        }
    }

    private func confirm() {
        guard let r = rect, r.width >= 1, r.height >= 1 else { return }
        finish(.area(rect: r, screen: screen, frozen: frozen))
    }

    override func rightMouseDown(with event: NSEvent) { finish(.cancelled) }

    override func keyDown(with e: NSEvent) {
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        let step: CGFloat = (e.modifierFlags.contains(.shift) ? 10 : 1) / scale
        switch e.keyCode {
        case 53: finish(.cancelled); return
        case 36, 76:
            confirm()
            return
        case 123: nudge(-step, 0); return
        case 124: nudge(step, 0); return
        case 125: nudge(0, step); return
        case 126: nudge(0, -step); return
        default: break
        }
        switch chars {
        case "a": nudge(-step, 0)
        case "d": nudge(step, 0)
        case "w": nudge(0, -step)
        case "s": nudge(0, step)
        case "l": loupe.toggle(); refresh()
        case "r":
            aspect = aspect.next
            if adjusting, let r = rect, let k = aspect.ratio {
                rect = snap(SelectionGeometry.rect(from: r.origin, to: NSPoint(x: r.maxX, y: r.maxY), ratio: k, in: bounds))
            } else if anchor != nil { updateRect(shift: e.modifierFlags.contains(.shift)) }
            refresh()
        case "z":
            if !e.isARepeat, frozen != nil { zoomAnchor = cursor; refresh() }
        case " ":
            guard !e.isARepeat, mode == .area else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastSpace < 0.4 { toggleLegacy(); lastSpace = 0 } else { lastSpace = now }
        default: break
        }
    }

    override func keyUp(with e: NSEvent) {
        if e.charactersIgnoringModifiers?.lowercased() == "z" {
            zoomAnchor = nil
            refresh()
        }
    }

    override func flagsChanged(with e: NSEvent) {
        if !e.modifierFlags.contains(.command), zoomAnchor == nil { recouple() }
        if anchor != nil { updateRect(shift: e.modifierFlags.contains(.shift)); refresh() }
    }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        if adjusting, let r = rect {
            rect = SelectionGeometry.move(r, dx: dx, dy: dy, in: bounds)
            refresh()
            return
        }
        cursor = snap(NSPoint(x: min(max(cursor.x + dx, 0), bounds.width), y: min(max(cursor.y + dy, 0), bounds.height)))
        if !decoupled {
            let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height
            CGWarpMouseCursorPosition(CGPoint(x: screen.frame.minX + cursor.x, y: primaryH - (screen.frame.maxY - cursor.y)))
        }
        if anchor != nil { updateRect(shift: NSEvent.modifierFlags.contains(.shift)) }
        refresh()
    }

    /// Legacy mode drops the frozen image and selects on the live screen (needed for some full-screen apps).
    private func toggleLegacy() {
        if frozen != nil { setFrozen(nil); return }
        Task { @MainActor in
            window?.orderOut(nil)
            let c = try? await CaptureService.shared.capture(screen: screen, mode: "area")
            guard !finished else { return }
            setFrozen(c)
            window?.makeKeyAndOrderFront(nil)
        }
    }

    /// The loupe reads the same picture, so both always change together.
    private func setFrozen(_ c: Capture?) {
        frozen = c
        frozenPixels = c.flatMap { PixelBuffer(cgImage: $0.image) }
        zoomAnchor = nil
        art.setImage(c?.image)
        refresh()
    }

    // MARK: Drawing

    /// While Z is held everything is drawn 10x around the anchor.
    private func display(_ p: NSPoint) -> NSPoint {
        guard let a = zoomAnchor else { return p }
        return NSPoint(x: a.x + (p.x - a.x) * 10, y: a.y + (p.y - a.y) * 10)
    }

    private func display(_ r: CGRect) -> CGRect {
        let a = display(r.origin), b = display(NSPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// Updates the layers. Nothing here touches the frozen image itself, which is up to 60 MB.
    private func refresh() {
        var st = SelectorArt.State()
        st.imageFrame = display(bounds)
        st.dim = frozen == nil ? 0.15 : 0.3
        st.hole = mode == .window ? hovered.map { display(windows[$0].1) } : rect.map(display)
        st.handles = adjusting
        if mode == .area, !adjusting { st.cross = display(cursor) }
        if mode == .window, let i = hovered {
            let w = windows[i].0
            st.label = "\(w.owningApplication?.applicationName ?? "")  \(Int(w.frame.width * scale)) × \(Int(w.frame.height * scale))"
        } else if let r = rect, mode == .area {
            st.label = "\(Int((r.width * scale).rounded())) × \(Int((r.height * scale).rounded()))"
            if aspect != .free { st.label! += "   \(aspect.label)" }
        } else if aspect != .free { st.hint = "Ratio \(aspect.label)" }
        if adjusting { st.hint = "Return to capture, Esc to cancel" } else if let hint, anchor == nil { st.hint = hint }
        if loupe, mode == .area, zoomAnchor == nil, !adjusting, let px = frozenPixels {
            st.loupe = (px, Int(cursor.x * scale), Int(cursor.y * scale), cursor)
        }
        art.show(st)
        if adjusting { showCursor(); updateCursorShape() } else if mode == .area { hideCursor() }
    }

    private func updateCursorShape() {
        guard let r = rect else { return }
        switch SelectionGeometry.grip(at: cursor, of: r, slop: 8) {
        case .inside: NSCursor.openHand.set()
        case .edge(_, 0): NSCursor.resizeLeftRight.set()
        case .edge(0, _): NSCursor.resizeUpDown.set()
        case .edge, nil: NSCursor.crosshair.set()
        }
    }
}
