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
            let disp = CaptureService.shared.displayFrame(CaptureService.displayID(of: screen)) ?? .zero
            windows = await CaptureService.shared.windows(on: screen).map { localize($0, disp) }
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
    private let frozenPixels: PixelBuffer?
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
        NSCursor.hide()
        cursorHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    private func finish(_ r: SelectionResult) {
        guard !finished else { return }
        finished = true
        recouple()
        if cursorHidden { NSCursor.unhide(); cursorHidden = false }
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
        guard let a = anchor else { return }
        var w = cursor.x - a.x, h = cursor.y - a.y
        if shift { let s = max(abs(w), abs(h)); w = s * (w < 0 ? -1 : 1); h = s * (h < 0 ? -1 : 1) }
        rect = CGRect(x: a.x, y: a.y, width: w, height: h).standardized
    }

    private func updateHover() {
        guard mode == .window else { return }
        hovered = windows.firstIndex { $0.1.contains(cursor) }
    }

    // MARK: Events

    override func mouseMoved(with e: NSEvent) { moveCursor(e); updateHover(); needsDisplay = true }

    override func mouseDown(with e: NSEvent) {
        moveCursor(e)
        if mode == .area { anchor = cursor; rect = nil }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        moveCursor(e)
        if mode == .area { updateRect(shift: e.modifierFlags.contains(.shift)) }
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        moveCursor(e)
        switch mode {
        case .window:
            if let i = hovered { finish(.window(windows[i].0, screen: screen, frozen: frozen)) }
        case .area:
            if let r = rect, r.width >= 2, r.height >= 2 { finish(.area(rect: r, screen: screen, frozen: frozen)) } else {
                // A click without dragging takes the whole screen.
                finish(.area(rect: bounds, screen: screen, frozen: frozen))
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) { finish(.cancelled) }

    override func keyDown(with e: NSEvent) {
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        let step: CGFloat = (e.modifierFlags.contains(.shift) ? 10 : 1) / scale
        switch e.keyCode {
        case 53: finish(.cancelled); return
        case 36, 76:
            if let r = rect, r.width >= 1 { finish(.area(rect: r, screen: screen, frozen: frozen)) }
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
        case "l": loupe.toggle(); needsDisplay = true
        case "z":
            if !e.isARepeat, frozen != nil { zoomAnchor = cursor; needsDisplay = true }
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
            needsDisplay = true
        }
    }

    override func flagsChanged(with e: NSEvent) {
        if !e.modifierFlags.contains(.command), zoomAnchor == nil { recouple() }
        if anchor != nil { updateRect(shift: e.modifierFlags.contains(.shift)); needsDisplay = true }
    }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        cursor = snap(NSPoint(x: min(max(cursor.x + dx, 0), bounds.width), y: min(max(cursor.y + dy, 0), bounds.height)))
        if !decoupled {
            let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height
            CGWarpMouseCursorPosition(CGPoint(x: screen.frame.minX + cursor.x, y: primaryH - (screen.frame.maxY - cursor.y)))
        }
        if anchor != nil { updateRect(shift: NSEvent.modifierFlags.contains(.shift)) }
        needsDisplay = true
    }

    /// Legacy mode drops the frozen image and selects on the live screen (needed for some full-screen apps).
    private func toggleLegacy() {
        if frozen != nil { frozen = nil } else {
            Task { @MainActor in
                window?.orderOut(nil)
                frozen = try? await CaptureService.shared.capture(screen: screen, mode: "area")
                window?.makeKeyAndOrderFront(nil)
                needsDisplay = true
            }
        }
        needsDisplay = true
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

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let f = frozen {
            ctx.interpolationQuality = .none
            ImageUtil.draw(f.image, in: display(bounds), ctx: ctx)
        }
        // Dim everything except the selection / hovered window.
        let hole: CGRect? = mode == .window ? hovered.map { display(windows[$0].1) } : rect.map(display)
        let dim = CGMutablePath()
        dim.addRect(bounds)
        if let h = hole { dim.addRect(h) }
        ctx.addPath(dim)
        ctx.setFillColor(CGColor(gray: 0, alpha: frozen == nil ? 0.15 : 0.3))
        ctx.fillPath(using: .evenOdd)

        if let h = hole {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(h.insetBy(dx: -0.5, dy: -0.5))
        }
        if mode == .window, let i = hovered {
            let w = windows[i].0
            label("\(w.owningApplication?.applicationName ?? "")  \(Int(w.frame.width * scale)) × \(Int(w.frame.height * scale))",
                  at: NSPoint(x: display(windows[i].1).minX, y: display(windows[i].1).minY - 8), above: true)
        }

        let c = display(cursor)
        if mode == .area {
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            ctx.setLineWidth(1)
            ctx.setShadow(offset: .zero, blur: 1.5, color: CGColor(gray: 0, alpha: 0.9))
            ctx.move(to: CGPoint(x: c.x, y: 0)); ctx.addLine(to: CGPoint(x: c.x, y: bounds.height))
            ctx.move(to: CGPoint(x: 0, y: c.y)); ctx.addLine(to: CGPoint(x: bounds.width, y: c.y))
            ctx.strokePath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
        } else {
            NSCursor.unhide(); cursorHidden = false
        }

        if let r = rect, mode == .area {
            label("\(Int((r.width * scale).rounded())) × \(Int((r.height * scale).rounded()))", at: NSPoint(x: display(r).minX, y: display(r).minY - 8), above: true)
        }
        if loupe, mode == .area, zoomAnchor == nil, let px = frozenPixels { drawLoupe(ctx, pixels: px) }
        if let hint, anchor == nil {
            label(hint, at: NSPoint(x: bounds.midX - 120, y: 40), above: false)
        }
    }

    private func label(_ s: String, at p: NSPoint, above: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let size = (s as NSString).size(withAttributes: attrs)
        var r = NSRect(x: p.x, y: above ? p.y - size.height - 4 : p.y, width: size.width + 10, height: size.height + 4)
        r.origin.x = min(max(r.minX, 4), bounds.maxX - r.width - 4)
        r.origin.y = min(max(r.minY, 4), bounds.maxY - r.height - 4)
        NSColor(white: 0, alpha: 0.75).setFill()
        NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        (s as NSString).draw(at: NSPoint(x: r.minX + 5, y: r.minY + 2), withAttributes: attrs)
    }

    /// 15 x 15 device pixels around the cursor, nearest-neighbour, with grid, centre pixel and its hex value.
    private func drawLoupe(_ ctx: CGContext, pixels: PixelBuffer) {
        let n = 15, cell: CGFloat = 8
        let size = CGFloat(n) * cell
        var origin = NSPoint(x: cursor.x + 24, y: cursor.y + 24)
        if origin.x + size > bounds.maxX { origin.x = cursor.x - 24 - size }
        if origin.y + size + 22 > bounds.maxY { origin.y = cursor.y - 24 - size - 22 }
        let box = CGRect(x: origin.x, y: origin.y, width: size, height: size)
        let cx = Int(cursor.x * scale), cy = Int(cursor.y * scale)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: CGColor(gray: 0, alpha: 0.5))
        ctx.addEllipse(in: box)
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addEllipse(in: box)
        ctx.clip()
        for j in 0..<n {
            for i in 0..<n {
                let x = cx - n / 2 + i, y = cy - n / 2 + j
                guard pixels.contains(x, y) else { continue }
                let c = pixels.pixel(x, y)
                ctx.setFillColor(CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1))
                ctx.fill(CGRect(x: box.minX + CGFloat(i) * cell, y: box.minY + CGFloat(j) * cell, width: cell, height: cell))
            }
        }
        ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 0.25))
        ctx.setLineWidth(0.5)
        for k in 0...n {
            let o = CGFloat(k) * cell
            ctx.move(to: CGPoint(x: box.minX + o, y: box.minY)); ctx.addLine(to: CGPoint(x: box.minX + o, y: box.maxY))
            ctx.move(to: CGPoint(x: box.minX, y: box.minY + o)); ctx.addLine(to: CGPoint(x: box.maxX, y: box.minY + o))
        }
        ctx.strokePath()
        let mid = CGRect(x: box.minX + CGFloat(n / 2) * cell, y: box.minY + CGFloat(n / 2) * cell, width: cell, height: cell)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(mid)
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.8))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: box)

        let hex = pixels.contains(cx, cy) ? ColorMath.hex(pixels.pixel(cx, cy)) : ""
        label("\(cx), \(cy)  \(hex)", at: NSPoint(x: box.minX + 10, y: box.maxY + 4), above: false)
    }
}
