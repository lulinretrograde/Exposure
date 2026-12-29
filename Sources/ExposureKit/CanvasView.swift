import AppKit
import ExposureCore

enum Tool: String, CaseIterable {
    case select, arrow, line, rect, oval, text, freehand, highlighter, spotlight, counter, magnifier

    var title: String {
        switch self {
        case .select: "Select"; case .arrow: "Arrow"; case .line: "Line"; case .rect: "Rectangle"; case .oval: "Oval"
        case .text: "Text"; case .freehand: "Freehand"; case .highlighter: "Highlighter"; case .spotlight: "Spotlight"
        case .counter: "Counter"; case .magnifier: "Magnifier"
        }
    }

    var symbol: String {
        switch self {
        case .select: "crop"; case .arrow: "arrow.up.right"; case .line: "line.diagonal"; case .rect: "rectangle"
        case .oval: "circle"; case .text: "text.bubble"; case .freehand: "scribble"; case .highlighter: "highlighter"
        case .spotlight: "light.max"; case .counter: "1.circle"; case .magnifier: "plus.magnifyingglass"
        }
    }
}

enum EditorAction {
    case copy, save, saveAs, escape, ocr, pin, upload, help, crop, pixelate(textOnly: Bool), erase(textOnly: Bool)
}

@MainActor
protocol CanvasDelegate: AnyObject {
    func canvasStatusChanged(_ canvas: CanvasView)
    func canvasSelectionChanged(_ canvas: CanvasView)
    func canvas(_ canvas: CanvasView, perform action: EditorAction)
    func canvas(_ canvas: CanvasView, toast: String)
}

final class CanvasView: NSView, NSTextViewDelegate {
    weak var delegate: CanvasDelegate?
    var session: ShotSession! {
        didSet {
            session.onChange = { [weak self] in self?.sessionChanged() }
            marquee = nil; selectedID = nil; drag = .none; tool = .select
            needsDisplay = true
        }
    }

    // View transform: view = origin + image * zoom (zoom in view points per image pixel).
    private(set) var zoom: CGFloat = 1
    private var origin = CGPoint.zero

    var tool: Tool = .select {
        didSet { if tool != .select { activeCorner = nil }; window?.invalidateCursorRects(for: self); delegate?.canvasSelectionChanged(self) }
    }
    var marquee: IntRect? { didSet { if marquee != oldValue { contrastCache = nil; delegate?.canvasSelectionChanged(self); needsDisplay = true } } }
    var selectedID: UUID? { didSet { if selectedID != oldValue { delegate?.canvasSelectionChanged(self); needsDisplay = true } } }
    private(set) var cursorImage: CGPoint?

    private enum Drag {
        case none
        case pan(start: NSPoint, origin0: CGPoint)
        case zoomRect(start: CGPoint, current: CGPoint)
        case marqueeNew(start: CGPoint)
        case marqueeHandle(Int, original: IntRect, start: CGPoint, moved: Bool)
        case annotationMove(UUID, start: CGPoint, original: Annotation)
        case annotationHandle(UUID, Int)
        case create(UUID, start: CGPoint)
    }
    private var drag = Drag.none
    private var held: Set<String> = []
    private var lastSpaceTap: TimeInterval = 0
    private var activeCorner: Int?  // 0 = top-left, 1 = bottom-right (Q / W)
    private var rulerAxis: Axis?
    private var rulerPoint: (Int, Int)?
    private var guidePreview: (vertical: Bool, pos: Int)?
    private var counterBuffer = ""
    private var counterTimer: Timer?
    private var textView: NSTextView?
    private var editingID: UUID?
    private var contrastCache: (IntRect, String, RGB8, RGB8)?
    private var trackingArea: NSTrackingArea?
    private lazy var marqueeBar = MarqueeBar(canvas: self)

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    var backing: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }
    /// Zoom as users think of it: 100 % = one image pixel per device pixel.
    var zoomPercent: CGFloat { zoom * backing * 100 }
    var ppp: CGFloat { CGFloat(session?.document.pixelsPerPoint ?? 2) }

    var selectedAnnotation: Annotation? {
        guard let id = selectedID else { return nil }
        return session.document.annotations.first { $0.id == id }
    }

    // MARK: Coordinates

    func toImage(_ v: NSPoint) -> CGPoint { CGPoint(x: (v.x - origin.x) / zoom, y: (v.y - origin.y) / zoom) }
    func toView(_ p: CGPoint) -> NSPoint { NSPoint(x: origin.x + p.x * zoom, y: origin.y + p.y * zoom) }
    func toView(_ r: CGRect) -> NSRect { NSRect(origin: toView(r.origin), size: CGSize(width: r.width * zoom, height: r.height * zoom)) }
    private func imagePoint(_ e: NSEvent) -> CGPoint { toImage(convert(e.locationInWindow, from: nil)) }
    private func snapped(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x.rounded(), y: p.y.rounded()) }

    // MARK: Zoom & pan

    func setZoom(_ z: CGFloat, anchor: NSPoint? = nil) {
        let minZ = min(fitZoom * 0.5, 0.05), maxZ = 32 / backing
        let nz = min(max(z, minZ), maxZ)
        let a = anchor ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let img = toImage(a)
        zoom = nz
        origin = CGPoint(x: a.x - img.x * nz, y: a.y - img.y * nz)
        afterViewChange()
    }

    private var fitZoom: CGFloat {
        guard let s = session else { return 1 }
        let r = Renderer.outputRect(s, includeBackdrop: true)
        let avail = bounds.insetBy(dx: 24, dy: 24)
        return min(avail.width / max(r.width, 1), avail.height / max(r.height, 1))
    }

    func zoomToFit() {
        guard let s = session else { return }
        let r = Renderer.outputRect(s, includeBackdrop: true)
        zoom = min(fitZoom, 1 / backing * 2)  // never blow tiny images up past 200 %
        center(on: CGPoint(x: r.midX, y: r.midY))
    }

    func zoomActual() { setZoom(1 / backing) }

    func zoomToDefault() {
        if Prefs.defaultZoom == .actual {
            zoom = 1 / backing
            let r = session.document.imageRect
            if r.width * zoom > bounds.width || r.height * zoom > bounds.height {
                origin = CGPoint(x: 12, y: 12)
                afterViewChange()
            } else { center(on: CGPoint(x: r.midX, y: r.midY)) }
        } else { zoomToFit() }
    }

    func zoomTo(rect: CGRect, margin: CGFloat = 0.1) {
        guard rect.width > 0, rect.height > 0 else { return }
        let r = rect.insetBy(dx: -rect.width * margin, dy: -rect.height * margin)
        zoom = min(bounds.width / r.width, bounds.height / r.height, 32 / backing)
        center(on: CGPoint(x: r.midX, y: r.midY))
    }

    func zoomToSelection() {
        if let m = marquee { zoomTo(rect: m.cgRect) } else if let a = selectedAnnotation, !a.bounds.isNull { zoomTo(rect: a.bounds) } else { zoomToFit() }
    }

    func zoomStep(_ dir: Int, anchor: NSPoint? = nil) {
        setZoom(zoom * (dir > 0 ? 1.25 : 0.8), anchor: anchor)
    }

    private func center(on p: CGPoint) {
        origin = CGPoint(x: bounds.midX - p.x * zoom, y: bounds.midY - p.y * zoom)
        afterViewChange()
    }

    private func afterViewChange() {
        layoutMarqueeBar()
        if let tv = textView, let id = editingID, let a = session.document.annotations.first(where: { $0.id == id }), case let .text(f, _, fs, _) = a.kind {
            tv.frame = toView(f)
            tv.font = NSFont.systemFont(ofSize: CGFloat(fs) * zoom, weight: .semibold)
        }
        needsDisplay = true
        delegate?.canvasStatusChanged(self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // Not the default since macOS 14, and `draw` fills everything it is given.
        clipsToBounds = true
    }

    private var fitPending = false

    func fitWhenSized() {
        fitPending = bounds.width < 50 || bounds.height < 50
        if !fitPending { zoomToDefault() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if fitPending, newSize.width >= 50, newSize.height >= 50 {
            super.setFrameSize(newSize)
            fitWhenSized()
            return
        }
        let c = toImage(NSPoint(x: bounds.midX, y: bounds.midY))
        super.setFrameSize(newSize)
        if session != nil { center(on: c) }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSColor(calibratedWhite: 0.13, alpha: 1).setFill()
        dirtyRect.fill()
        guard let s = session else { return }

        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: zoom, y: zoom)
        if s.document.backdrop == nil {
            // Checkerboard under transparent canvas growth.
            ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
            ctx.fill(s.document.contentRect)
        }
        var opts = Renderer.Options()
        if let id = editingID { opts.excluding = [id] }
        Renderer.draw(s, in: ctx, options: opts, interpolation: zoom * backing >= 1 ? .none : .high)
        ctx.restoreGState()

        if zoom * backing >= 8 { drawPixelGrid(ctx) }
        drawMarquee(ctx)
        drawSelectionHandles(ctx)
        drawRuler(ctx)
        drawGuidePreview(ctx)
        if case let .zoomRect(a, b) = drag {
            let r = toView(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineDash(phase: 0, lengths: [4, 4])
            ctx.stroke(r)
            ctx.setLineDash(phase: 0, lengths: [])
        }
    }

    private func drawPixelGrid(_ ctx: CGContext) {
        let r = session.document.imageRect
        let vis = toImage(NSPoint(x: bounds.minX, y: bounds.minY)), vis2 = toImage(NSPoint(x: bounds.maxX, y: bounds.maxY))
        let x0 = max(Int(r.minX), Int(floor(vis.x))), x1 = min(Int(r.maxX), Int(ceil(vis2.x)))
        let y0 = max(Int(r.minY), Int(floor(vis.y))), y1 = min(Int(r.maxY), Int(ceil(vis2.y)))
        guard x1 > x0, y1 > y0 else { return }
        ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 0.25))
        ctx.setLineWidth(1 / backing)
        for x in x0...x1 { let v = toView(CGPoint(x: x, y: 0)).x; ctx.move(to: CGPoint(x: v, y: toView(CGPoint(x: 0, y: y0)).y)); ctx.addLine(to: CGPoint(x: v, y: toView(CGPoint(x: 0, y: y1)).y)) }
        for y in y0...y1 { let v = toView(CGPoint(x: 0, y: y)).y; ctx.move(to: CGPoint(x: toView(CGPoint(x: x0, y: 0)).x, y: v)); ctx.addLine(to: CGPoint(x: toView(CGPoint(x: x1, y: 0)).x, y: v)) }
        ctx.strokePath()
    }

    private func marqueeHandleRects(_ r: NSRect) -> [NSRect] {
        let pts = [NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.midX, y: r.minY), NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.maxX, y: r.midY),
                   NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.midX, y: r.maxY), NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.minX, y: r.midY)]
        return pts.map { NSRect(x: $0.x - 4, y: $0.y - 4, width: 8, height: 8) }
    }

    private func drawMarquee(_ ctx: CGContext) {
        guard let m = marquee, !m.isEmpty else { return }
        let r = toView(m.cgRect)
        // Dim outside the selection.
        let content = toView(Renderer.outputRect(session, includeBackdrop: true))
        let p = CGMutablePath()
        p.addRect(content); p.addRect(r)
        ctx.addPath(p)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.35))
        ctx.fillPath(using: .evenOdd)

        ctx.setLineWidth(1)
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.stroke(r.insetBy(dx: -0.5, dy: -0.5))
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineDash(phase: 0, lengths: [5, 5])
        ctx.stroke(r.insetBy(dx: -0.5, dy: -0.5))
        ctx.setLineDash(phase: 0, lengths: [])
        for (i, h) in marqueeHandleRects(r).enumerated() {
            let active = (activeCorner == 0 && i == 0) || (activeCorner == 1 && i == 4)
            ctx.setFillColor(active ? NSColor.systemYellow.cgColor : NSColor.white.cgColor)
            ctx.fill(h)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.stroke(h)
        }
        // Size and contrast above the marquee.
        var label = sizeLabel(m.width, m.height)
        if let c = contrastText(for: m) { label += "   " + c }
        hudText(label, at: NSPoint(x: r.minX, y: r.minY - 6), above: true)
    }

    func sizeLabel(_ w: Int, _ h: Int) -> String {
        if Prefs.showPoints { return String(format: "%g × %g pt", Double(w) / Double(ppp), Double(h) / Double(ppp)) }
        return "\(w) × \(h)"
    }

    func contrastText(for m: IntRect) -> String? {
        if let c = contrastCache, c.0 == m { return c.1 }
        guard m.width * m.height < 4_000_000, let pair = ImageAnalysis.contrastPair(session.pixels, m) else { return nil }
        let s = ColorMath.contrastLabel(text: pair.text, background: pair.background, mode: Prefs.contrastMode)
        contrastCache = (m, s, pair.text, pair.background)
        return s
    }

    private func hudText(_ s: String, at p: NSPoint, above: Bool = false) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let size = (s as NSString).size(withAttributes: attrs)
        var r = NSRect(x: p.x, y: above ? p.y - size.height - 4 : p.y, width: size.width + 10, height: size.height + 4)
        r.origin.x = min(max(r.minX, 4), bounds.maxX - r.width - 4)
        r.origin.y = min(max(r.minY, 4), bounds.maxY - r.height - 4)
        NSColor(white: 0, alpha: 0.75).setFill()
        NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        (s as NSString).draw(at: NSPoint(x: r.minX + 5, y: r.minY + 2), withAttributes: attrs)
    }

    private func drawSelectionHandles(_ ctx: CGContext) {
        guard let a = selectedAnnotation else { return }
        if !a.bounds.isNull {
            ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.setLineWidth(1)
            ctx.stroke(toView(a.bounds))
            ctx.setLineDash(phase: 0, lengths: [])
        }
        for h in a.handles {
            let v = toView(h)
            let r = NSRect(x: v.x - 5, y: v.y - 5, width: 10, height: 10)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: r)
        }
    }

    private func currentMeasurement() -> (CGPoint, CGPoint, Int)? {
        guard let axis = rulerAxis, let (x, y) = rulerPoint else { return nil }
        let outer = NSEvent.modifierFlags.contains(.option)
        guard let m = ImageAnalysis.measure(session.pixels, x: x, y: y, axis: axis, threshold: Prefs.rulerSensitivity, outer: outer) else { return nil }
        if axis == .vertical {
            return (CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(m.start)), CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(m.end)), m.length)
        }
        return (CGPoint(x: CGFloat(m.start), y: CGFloat(y) + 0.5), CGPoint(x: CGFloat(m.end), y: CGFloat(y) + 0.5), m.length)
    }

    private func lengthLabel(_ px: Int) -> String {
        Prefs.showPoints ? String(format: "%g pt", Double(px) / Double(ppp)) : "\(px) px"
    }

    private func drawRuler(_ ctx: CGContext) {
        guard let (a, b, len) = currentMeasurement() else { return }
        let va = toView(a), vb = toView(b)
        ctx.setStrokeColor(NSColor.systemPink.cgColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: va); ctx.addLine(to: vb)
        let vertical = rulerAxis == .vertical
        for p in [va, vb] {
            if vertical { ctx.move(to: CGPoint(x: p.x - 5, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + 5, y: p.y)) } else {
                ctx.move(to: CGPoint(x: p.x, y: p.y - 5)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + 5))
            }
        }
        ctx.strokePath()
        let mid = NSPoint(x: (va.x + vb.x) / 2 + (vertical ? 8 : 0), y: (va.y + vb.y) / 2 + (vertical ? 0 : 8))
        hudText(lengthLabel(len) + "  (sens. \(Prefs.rulerSensitivity))", at: mid)
    }

    private func drawGuidePreview(_ ctx: CGContext) {
        guard let g = guidePreview else { return }
        ctx.setStrokeColor(NSColor.systemTeal.cgColor)
        ctx.setLineWidth(1)
        if g.vertical {
            let x = toView(CGPoint(x: CGFloat(g.pos) + 0.5, y: 0)).x
            ctx.move(to: CGPoint(x: x, y: bounds.minY)); ctx.addLine(to: CGPoint(x: x, y: bounds.maxY))
        } else {
            let y = toView(CGPoint(x: 0, y: CGFloat(g.pos) + 0.5)).y
            ctx.move(to: CGPoint(x: bounds.minX, y: y)); ctx.addLine(to: CGPoint(x: bounds.maxX, y: y))
        }
        ctx.strokePath()
    }

    // MARK: Tracking

    override func updateTrackingAreas() {
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited], owner: self)
        addTrackingArea(t)
        trackingArea = t
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }

    private func updateCursor() {
        if held.contains(" ") { NSCursor.openHand.set() } else if tool == .text { NSCursor.iBeam.set() } else { NSCursor.crosshair.set() }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = imagePoint(event)
        cursorImage = p
        let ix = Int(floor(p.x)), iy = Int(floor(p.y))
        if rulerAxis != nil { rulerPoint = (ix, iy); needsDisplay = true }
        if let g = guidePreview { guidePreview = (g.vertical, g.vertical ? ix : iy); needsDisplay = true }
        delegate?.canvasStatusChanged(self)
    }

    override func mouseExited(with event: NSEvent) {
        cursorImage = nil
        delegate?.canvasStatusChanged(self)
    }

    // MARK: Mouse

    private var defaultColor: RGBAColor { RGBAColor.palette[min(max(Prefs.colorIndex, 0), RGBAColor.palette.count - 1)] }
    var customColor: RGBAColor?

    private func newAnnotation(_ kind: AnnotationKind) -> Annotation {
        var a = Annotation(kind: kind, color: customColor ?? defaultColor, strokeWidth: Prefs.strokeWidth)
        if Prefs.handDrawn { a.handDrawnSeed = UInt64.random(in: 1...UInt64.max) }
        return a
    }

    private func annotation(at p: CGPoint) -> Annotation? {
        let slop = 5 / zoom
        return session.document.annotations.reversed().first { $0.hitTest(p, slop: slop) }
    }

    private func handleIndex(at v: NSPoint, of a: Annotation) -> Int? {
        a.handles.firstIndex { hypot(toView($0).x - v.x, toView($0).y - v.y) <= 8 }
    }

    private func marqueeHandle(at v: NSPoint) -> Int? {
        guard let m = marquee else { return nil }
        let r = toView(m.cgRect)
        if let i = marqueeHandleRects(r).firstIndex(where: { $0.insetBy(dx: -3, dy: -3).contains(v) }) { return i }
        // Edges (for click = adjust this edge, drag = resize).
        let t: CGFloat = 4
        if abs(v.y - r.minY) < t, v.x > r.minX, v.x < r.maxX { return 1 }
        if abs(v.x - r.maxX) < t, v.y > r.minY, v.y < r.maxY { return 3 }
        if abs(v.y - r.maxY) < t, v.x > r.minX, v.x < r.maxX { return 5 }
        if abs(v.x - r.minX) < t, v.y > r.minY, v.y < r.maxY { return 7 }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if editingID != nil { commitText() }
        let v = convert(event.locationInWindow, from: nil)
        let p = imagePoint(event)
        let mods = event.modifierFlags

        if held.contains(" ") { drag = .pan(start: v, origin0: origin); NSCursor.closedHand.set(); return }
        if held.contains("z") { drag = .zoomRect(start: p, current: p); return }
        if let (a, b, len) = currentMeasurement() {
            session.edit { $0.document.annotations.append(Annotation(kind: .ruler(start: a, end: b, label: lengthLabel(len)), color: RGBAColor(0.93, 0.18, 0.45), strokeWidth: 1)) }
            return
        }
        if let g = guidePreview {
            session.edit { $0.document.annotations.append(Annotation(kind: .guide(vertical: g.vertical, position: Double(g.pos)), color: RGBAColor(0.1, 0.75, 0.85), strokeWidth: 1)) }
            return
        }

        // Handles of the selected annotation always win.
        if let a = selectedAnnotation, let h = handleIndex(at: v, of: a) {
            session.checkpoint()
            drag = .annotationHandle(a.id, h)
            return
        }

        if tool == .select || mods.contains(.command) && tool != .select {
            if event.clickCount == 2, let a = annotation(at: p) {
                doubleClick(a)
                return
            }
            if let a = annotation(at: p), !mods.contains(.command) {
                session.checkpoint()
                var target = a
                if mods.contains(.option) {
                    target.id = UUID()
                    session.document.annotations.append(target)
                }
                selectedID = target.id
                marquee = nil
                drag = .annotationMove(target.id, start: p, original: target)
                return
            }
            selectedID = nil
            if let h = marqueeHandle(at: v), let m = marquee {
                drag = .marqueeHandle(h, original: m, start: p, moved: false)
                return
            }
            if let c = activeCorner, let m = marquee {
                drag = .marqueeHandle(c == 0 ? 0 : 4, original: m, start: p, moved: true)
                return
            }
            if mods.contains(.command) {
                if let r = ImageAnalysis.objectBounds(session.pixels, x: Int(p.x), y: Int(p.y)) { marquee = r }
                return
            }
            drag = .marqueeNew(start: snapped(p))
            marquee = nil
            return
        }

        // Drawing tools.
        selectedID = nil
        session.checkpoint()
        let a: Annotation
        switch tool {
        case .arrow: a = newAnnotation(.arrow(start: p, end: p, control: nil, head: .solid, double: false))
        case .line: a = newAnnotation(.line(start: p, end: p))
        case .rect: a = newAnnotation(.rect(CGRect(origin: p, size: .zero)))
        case .oval: a = newAnnotation(.oval(CGRect(origin: p, size: .zero)))
        case .spotlight: a = newAnnotation(.spotlight(CGRect(origin: p, size: .zero), oval: false, darkness: 5))
        case .freehand: a = newAnnotation(.freehand(points: [p], variability: false, smoothing: 1))
        case .highlighter: a = newAnnotation(.highlighter(points: [p], squareCap: false))
        case .counter:
            let n = session.document.counterNext
            session.document.counterNext = min(99, n + 1)
            a = newAnnotation(.counter(center: p, value: n, pointer: nil))
        case .magnifier:
            let rad = 60 * ppp
            let src = CGRect(x: p.x - rad / 3, y: p.y - rad / 3, width: rad * 2 / 3, height: rad * 2 / 3)
            var m = newAnnotation(.magnifier(source: src, center: p, radius: Double(rad)))
            m.color = RGBAColor(1, 1, 1)
            a = m
        case .text:
            let fs = 14 * Double(ppp) * max(1, Prefs.strokeWidth / 4)
            let size = AnnotationDrawer.bubbleSize("", fontSize: CGFloat(fs))
            a = newAnnotation(.text(frame: CGRect(x: p.x, y: p.y - size.height / 2, width: size.width, height: size.height), text: "", fontSize: fs, pointer: nil))
        case .select: return
        }
        session.document.annotations.append(a)
        selectedID = a.id
        drag = .create(a.id, start: p)
        if tool == .text { drag = .none; beginEditing(a.id) }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let v = convert(event.locationInWindow, from: nil)
        var p = imagePoint(event)
        cursorImage = p
        let mods = event.modifierFlags
        switch drag {
        case .none: return
        case let .pan(start, o0):
            origin = CGPoint(x: o0.x + v.x - start.x, y: o0.y + v.y - start.y)
            afterViewChange()
        case let .zoomRect(start, _):
            drag = .zoomRect(start: start, current: p)
        case let .marqueeNew(start):
            p = snapped(p)
            var w = p.x - start.x, h = p.y - start.y
            if mods.contains(.shift) { let s = max(abs(w), abs(h)); w = s * (w < 0 ? -1 : 1); h = s * (h < 0 ? -1 : 1) }
            marquee = IntRect(CGRect(x: start.x, y: start.y, width: w, height: h)).clamped(width: session.base.width, height: session.base.height)
        case let .marqueeHandle(i, orig, start, _):
            p = snapped(p)
            var x0 = CGFloat(orig.minX), y0 = CGFloat(orig.minY), x1 = CGFloat(orig.maxX), y1 = CGFloat(orig.maxY)
            if [0, 6, 7].contains(i) { x0 = p.x }
            if [2, 3, 4].contains(i) { x1 = p.x }
            if [0, 1, 2].contains(i) { y0 = p.y }
            if [4, 5, 6].contains(i) { y1 = p.y }
            marquee = IntRect(CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0)))
                .clamped(width: session.base.width, height: session.base.height)
            if hypot(p.x - start.x, p.y - start.y) * zoom > 2 { drag = .marqueeHandle(i, original: orig, start: start, moved: true) }
        case let .annotationMove(id, start, orig):
            var dx = p.x - start.x, dy = p.y - start.y
            if mods.contains(.shift) { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            var moved = orig
            moved.translate(dx: dx, dy: dy)
            if Prefs.snapping { snapMove(&moved) }
            replace(id) { $0 = moved }
        case let .annotationHandle(id, h):
            replace(id) { a in
                var q = p
                if mods.contains(.shift) || Prefs.snapping, case let .arrow(s, e, _, _, _) = a.kind, h < 2 {
                    q = snap45(from: h == 0 ? e : s, to: p, force: mods.contains(.shift))
                }
                a.moveHandle(h, to: q)
            }
        case let .create(id, start):
            replace(id) { a in updateCreation(&a, start: start, p: p, mods: mods) }
        }
        layoutMarqueeBar()
        needsDisplay = true
        delegate?.canvasStatusChanged(self)
    }

    override func mouseUp(with event: NSEvent) {
        let p = imagePoint(event)
        defer { drag = .none; updateCursor(); layoutMarqueeBar(); needsDisplay = true }
        switch drag {
        case let .zoomRect(a, _):
            let r = CGRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(a.x - p.x), height: abs(a.y - p.y))
            if r.width * zoom < 4 { setZoom(zoom * 2, anchor: convert(event.locationInWindow, from: nil)) } else { zoomTo(rect: r, margin: 0) }
        case .marqueeNew:
            guard let m = marquee, m.width > 1 || m.height > 1 else { marquee = nil; return }
            if event.modifierFlags.contains(.option) { marquee = ImageAnalysis.balanced(session.pixels, m) }
        case let .marqueeHandle(i, orig, _, moved):
            if !moved, [1, 3, 5, 7].contains(i) {
                let edge: Edge = i == 1 ? .top : i == 3 ? .right : i == 5 ? .bottom : .left
                marquee = ImageAnalysis.adjustEdge(session.pixels, orig, edge: edge)
            }
            if activeCorner != nil { activeCorner = nil }
        case .annotationMove, .annotationHandle:
            session.discardCheckpointIfUnchanged()
            sessionChanged()
        case let .create(id, start):
            finishCreation(id, start: start, end: p)
            sessionChanged()
        default: break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        drag = .pan(start: convert(event.locationInWindow, from: nil), origin0: origin)
        NSCursor.closedHand.set()
    }
    override func rightMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func rightMouseUp(with event: NSEvent) { drag = .none; updateCursor() }

    override func scrollWheel(with event: NSEvent) {
        if rulerAxis != nil {
            Prefs.rulerSensitivity += event.scrollingDeltaY > 0 ? 1 : event.scrollingDeltaY < 0 ? -1 : 0
            needsDisplay = true
            return
        }
        let v = convert(event.locationInWindow, from: nil)
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            origin.x += event.scrollingDeltaX
            origin.y += event.scrollingDeltaY
            afterViewChange()
        } else {
            let d = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 50 : event.scrollingDeltaY / 4
            setZoom(zoom * pow(1.25, d), anchor: v)
        }
    }

    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification), anchor: convert(event.locationInWindow, from: nil))
    }

    private func doubleClick(_ a: Annotation) {
        switch a.kind {
        case let .arrow(s, e, c, head, double):
            let all = ArrowHead.allCases
            let i = all.firstIndex(of: head)!
            // Cycle: each head single, then each head double.
            let next: (ArrowHead, Bool) = i + 1 < all.count ? (all[i + 1], double) : (all[0], !double)
            session.edit { s2 in
                if let idx = s2.document.annotations.firstIndex(where: { $0.id == a.id }) {
                    s2.document.annotations[idx].kind = .arrow(start: s, end: e, control: c, head: next.0, double: next.1)
                }
            }
        case .text:
            beginEditing(a.id)
        default: break
        }
    }

    private func replace(_ id: UUID, _ body: (inout Annotation) -> Void) {
        guard let i = session.document.annotations.firstIndex(where: { $0.id == id }) else { return }
        body(&session.document.annotations[i])
    }

    private func snap45(from a: CGPoint, to b: CGPoint, force: Bool) -> CGPoint {
        let s = Geometry.snap45(a, b)
        if force { return s }
        // Soft snap: only when within a few screen points.
        return hypot(s.x - b.x, s.y - b.y) * zoom < 6 ? s : b
    }

    /// Snaps an object's centre/edges to the image's centre lines and edges.
    private func snapMove(_ a: inout Annotation) {
        let b = a.bounds
        guard !b.isNull else { return }
        let img = session.document.imageRect
        let t = 6 / zoom
        var dx: CGFloat = 0, dy: CGFloat = 0
        for (v, target) in [(b.midX, img.midX), (b.minX, img.minX), (b.maxX, img.maxX)] where abs(v - target) < t { dx = target - v; break }
        for (v, target) in [(b.midY, img.midY), (b.minY, img.minY), (b.maxY, img.maxY)] where abs(v - target) < t { dy = target - v; break }
        if dx != 0 || dy != 0 { a.translate(dx: dx, dy: dy) }
    }

    private func updateCreation(_ a: inout Annotation, start: CGPoint, p: CGPoint, mods: NSEvent.ModifierFlags) {
        func rect() -> CGRect {
            var w = p.x - start.x, h = p.y - start.y
            if mods.contains(.shift) { let s = max(abs(w), abs(h)); w = s * (w < 0 ? -1 : 1); h = s * (h < 0 ? -1 : 1) }
            var r = CGRect(x: start.x, y: start.y, width: w, height: h).standardized
            if mods.contains(.option) { r = CGRect(x: start.x - abs(w), y: start.y - abs(h), width: abs(w) * 2, height: abs(h) * 2) }
            return r
        }
        switch a.kind {
        case let .arrow(_, _, _, head, double):
            a.kind = .arrow(start: start, end: snap45(from: start, to: p, force: mods.contains(.shift)), control: nil, head: head, double: double)
        case .line: a.kind = .line(start: start, end: snap45(from: start, to: p, force: mods.contains(.shift)))
        case .rect: a.kind = .rect(rect())
        case .oval: a.kind = .oval(rect())
        case let .spotlight(_, o, d): a.kind = .spotlight(rect(), oval: o, darkness: d)
        case let .freehand(pts, v, s): a.kind = .freehand(points: pts + [p], variability: v, smoothing: s)
        case let .highlighter(pts, sq):
            var q = p
            if mods.contains(.shift), let f = pts.first { q.y = f.y }  // straight
            a.kind = .highlighter(points: mods.contains(.shift) ? [pts[0], q] : pts + [q], squareCap: sq)
        case let .counter(c, v, _): a.kind = .counter(center: c, value: v, pointer: hypot(p.x - c.x, p.y - c.y) > 4 ? p : nil)
        case let .magnifier(src, _, rad): a.kind = .magnifier(source: src, center: p, radius: rad)
        default: break
        }
    }

    private func finishCreation(_ id: UUID, start: CGPoint, end: CGPoint) {
        guard let i = session.document.annotations.firstIndex(where: { $0.id == id }) else { return }
        let a = session.document.annotations[i]
        let tiny = hypot(end.x - start.x, end.y - start.y) * zoom < 3
        switch a.kind {
        case .arrow, .line, .rect, .oval, .spotlight:
            if tiny { session.document.annotations.remove(at: i); selectedID = nil; session.discardCheckpointIfUnchanged() }
        case let .magnifier(src, c, rad) where tiny:
            session.document.annotations[i].kind = .magnifier(source: src, center: CGPoint(x: c.x + CGFloat(rad) * 1.4, y: c.y - CGFloat(rad) * 1.4), radius: rad)
        default: break
        }
    }

    // MARK: Text editing

    func beginEditing(_ id: UUID) {
        guard let a = session.document.annotations.first(where: { $0.id == id }), case let .text(frame, text, fs, _) = a.kind else { return }
        editingID = id
        selectedID = id
        let tv = NSTextView(frame: toView(frame))
        tv.string = text
        tv.font = NSFont.systemFont(ofSize: CGFloat(fs) * zoom, weight: .semibold)
        tv.textColor = ColorMath.prefersDarkText(on: a.color.rgb8) ? .black : .white
        tv.insertionPointColor = tv.textColor ?? .white
        tv.backgroundColor = NSColor(cgColor: a.color.cgColor) ?? .systemRed
        tv.drawsBackground = true
        tv.isRichText = false
        tv.textContainerInset = NSSize(width: CGFloat(fs) * zoom * 0.5, height: CGFloat(fs) * zoom * 0.3)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: 100_000, height: 100_000)
        tv.isHorizontallyResizable = true
        tv.delegate = self
        tv.wantsLayer = true
        tv.layer?.cornerRadius = 6
        addSubview(tv)
        textView = tv
        window?.makeFirstResponder(tv)
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = textView, let id = editingID, let a = session.document.annotations.first(where: { $0.id == id }),
              case let .text(frame, _, fs, _) = a.kind else { return }
        let size = AnnotationDrawer.bubbleSize(tv.string, fontSize: CGFloat(fs))
        tv.frame = toView(CGRect(origin: frame.origin, size: size))
    }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(cancelOperation(_:)) { commitText(); return true }
        if sel == #selector(insertNewline(_:)), !(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false) { commitText(); return true }
        return false
    }

    func commitText() {
        guard let tv = textView, let id = editingID else { return }
        let text = tv.string
        tv.removeFromSuperview()
        textView = nil
        editingID = nil
        if let i = session.document.annotations.firstIndex(where: { $0.id == id }), case let .text(frame, _, fs, p) = session.document.annotations[i].kind {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                session.document.annotations.remove(at: i)
                selectedID = nil
            } else {
                let size = AnnotationDrawer.bubbleSize(text, fontSize: CGFloat(fs))
                session.document.annotations[i].kind = .text(frame: CGRect(origin: frame.origin, size: size), text: text, fontSize: fs, pointer: p)
            }
        }
        window?.makeFirstResponder(self)
        sessionChanged()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let shift = mods.contains(.shift), cmd = mods.contains(.command), opt = mods.contains(.option)

        switch Int(event.keyCode) {
        case 123, 124, 125, 126: // arrows
            arrowKey(Int(event.keyCode), shift: shift, cmd: cmd, opt: opt); return
        case 36, 76: // return
            if cmd { commandReturn() } else if marquee != nil { delegate?.canvas(self, perform: .crop) }
            return
        case 51, 117: // delete
            if let id = selectedID {
                session.edit { s in s.document.annotations.removeAll { $0.id == id } }
                selectedID = nil
            } else if marquee != nil { delegate?.canvas(self, perform: .erase(textOnly: shift)) }
            return
        case 53: escape(); return
        case 48: pipette(darkest: shift); return
        case 120: delegate?.canvas(self, perform: .upload); return // F2
        default: break
        }
        if event.isARepeat, ["1", "2", "z", " ", "s", "d"].contains(chars) { return }

        if opt && !cmd && (chars == "s" || chars == "d") {
            held.insert(chars)
            let p = cursorImage ?? .zero
            guidePreview = (chars == "s", chars == "s" ? Int(p.x) : Int(p.y))
            needsDisplay = true
            return
        }
        if cmd { super.keyDown(with: event); return }

        // Digits go to the selected object first.
        if let d = Int(chars), let a = selectedAnnotation {
            switch a.kind {
            case let .spotlight(r, o, _) where d >= 1:
                session.edit { _ in self.replace(a.id) { $0.kind = .spotlight(r, oval: o, darkness: d) } }
                return
            case let .counter(c, _, p):
                counterBuffer += chars
                if counterBuffer.count > 2 { counterBuffer = String(counterBuffer.suffix(1)) }
                let v = min(99, Int(counterBuffer) ?? d)
                session.edit { s in
                    self.replace(a.id) { $0.kind = .counter(center: c, value: v, pointer: p) }
                    s.document.counterNext = min(99, v + 1)
                }
                counterTimer?.invalidate()
                counterTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in self?.counterBuffer = "" }
                return
            case let .overlay(id, f, o) where d == 5:
                session.edit { _ in self.replace(a.id) { $0.kind = .overlay(imageID: id, frame: f, opacity: o < 0.99 ? 1 : 0.5) } }
                return
            default: break
            }
        }

        switch chars {
        case "1", "2":
            held.insert(chars)
            rulerAxis = chars == "1" ? .vertical : .horizontal
            if let p = cursorImage { rulerPoint = (Int(floor(p.x)), Int(floor(p.y))) }
            needsDisplay = true
        case "z": held.insert("z")
        case " ":
            held.insert(" ")
            updateCursor()
        case "a":
            if let m = marquee { marquee = ImageAnalysis.autoAdjust(session.pixels, m) } else { tool = .arrow }
        case "b" where marquee != nil: delegate?.canvas(self, perform: .pixelate(textOnly: shift))
        case "q", "w":
            guard let m = marquee else { return }
            activeCorner = chars == "q" ? 0 : 1
            let corner = chars == "q" ? CGPoint(x: m.minX, y: m.minY) : CGPoint(x: m.maxX, y: m.maxY)
            zoom = 8 / backing
            center(on: corner)
        case "[", "]", "{", "}":
            guard let m = marquee else { return }
            let step = (chars == "{" || chars == "}" || shift) ? 10 : 1
            let grow = chars == "]" || chars == "}"
            marquee = m.insetBy(grow ? -step : step).clamped(width: session.base.width, height: session.base.height)
        case "c":
            if let m = marquee, let avg = ImageAnalysis.averageColor(session.pixels, m) { copyColor(avg, what: "Average") } else { tool = .counter }
        case "i":
            if let m = marquee {
                session.edit { $0.document.annotations.append(Annotation(kind: .sizeImprint(m.cgRect, label: self.sizeLabel(m.width, m.height)), color: RGBAColor(0.93, 0.2, 0.2), strokeWidth: 1)) }
            }
        case "p": delegate?.canvas(self, perform: .pin)
        case "?", "/": delegate?.canvas(self, perform: .help)
        default:
            if let t = KeyBindings.tool(forKey: chars) { tool = t; selectedID = nil } else { super.keyDown(with: event) }
        }
    }

    override func keyUp(with event: NSEvent) {
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        held.remove(chars)
        switch chars {
        case "1", "2":
            if !held.contains("1") && !held.contains("2") { rulerAxis = nil; rulerPoint = nil }
        case "s", "d":
            if !held.contains("s") && !held.contains("d") { guidePreview = nil }
        case " ":
            let now = ProcessInfo.processInfo.systemUptime
            lastSpaceTap = now
            updateCursor()
        default: break
        }
        needsDisplay = true
    }

    override func flagsChanged(with event: NSEvent) {
        if rulerAxis != nil { needsDisplay = true }
        if !event.modifierFlags.contains(.option), guidePreview != nil { guidePreview = nil; held.remove("s"); held.remove("d"); needsDisplay = true }
    }

    private func arrowKey(_ code: Int, shift: Bool, cmd: Bool, opt: Bool) {
        let step = shift ? 10 : 1
        let (dx, dy): (Int, Int) = code == 123 ? (-1, 0) : code == 124 ? (1, 0) : code == 125 ? (0, 1) : (0, -1)

        if let rp = rulerPoint, rulerAxis != nil {
            rulerPoint = (rp.0 + dx * step, rp.1 + dy * step)
            needsDisplay = true
            return
        }
        if let a = selectedAnnotation {
            if opt, case let .freehand(pts, v, s) = a.kind, dx == 0 {
                let ns = max(0, min(12, s + (dy < 0 ? 1 : -1)))
                session.edit { _ in self.replace(a.id) { $0.kind = .freehand(points: pts, variability: v, smoothing: ns) } }
                delegate?.canvas(self, toast: "Smoothing \(Int(ns))")
                return
            }
            session.edit { _ in self.replace(a.id) { $0.translate(dx: CGFloat(dx * step), dy: CGFloat(dy * step)) } }
            return
        }
        guard var m = marquee else { return }
        if cmd {
            m.width = max(1, m.width + dx * step)
            m.height = max(1, m.height + dy * step)
        } else {
            m.x += dx * step
            m.y += dy * step
        }
        marquee = m.clamped(width: session.base.width, height: session.base.height)
        layoutMarqueeBar()
    }

    private func commandReturn() {
        guard let a = selectedAnnotation else { return }
        switch a.kind {
        case let .ruler(s, e, _):
            session.edit { _ in self.replace(a.id) { $0.kind = .arrow(start: s, end: e, control: nil, head: .solid, double: true); $0.strokeWidth = 2 } }
        case let .freehand(pts, v, s):
            session.edit { _ in self.replace(a.id) { $0.kind = .freehand(points: pts, variability: !v, smoothing: s) } }
            delegate?.canvas(self, toast: v ? "Uniform stroke" : "Variable stroke")
        case let .highlighter(pts, sq):
            session.edit { _ in self.replace(a.id) { $0.kind = .highlighter(points: pts, squareCap: !sq) } }
        default: break
        }
    }

    private func escape() {
        if editingID != nil { commitText(); return }
        if case .none = drag {} else { drag = .none; needsDisplay = true; return }
        if activeCorner != nil { activeCorner = nil; needsDisplay = true; return }
        if tool != .select { tool = .select; return }
        if selectedID != nil { selectedID = nil; return }
        if marquee != nil { marquee = nil; return }
        delegate?.canvas(self, perform: .escape)
    }

    private func pipette(darkest: Bool) {
        guard let p = cursorImage else { return }
        let x = Int(floor(p.x)), y = Int(floor(p.y))
        let px = session.pixels
        guard px.contains(x, y) else { return }
        let c = darkest ? ImageAnalysis.darkestNear(px, x: x, y: y) ?? px.pixel(x, y) : px.pixel(x, y)
        copyColor(c, what: darkest ? "Text colour" : "Colour")
    }

    func copyColor(_ c: RGB8, what: String) {
        let hex = ColorMath.hex(c)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hex, forType: .string)
        delegate?.canvas(self, toast: "\(what) \(hex) copied · rgb(\(c.r), \(c.g), \(c.b)) · \(ColorMath.oklch(c).css)")
    }

    // MARK: Editing helpers used by the window controller

    func applyStyle(color: RGBAColor? = nil, width: Double? = nil, fill: FillMode? = nil, dashed: Bool? = nil, handDrawn: Bool? = nil) {
        guard let id = selectedID else { return }
        session.edit { _ in
            self.replace(id) { a in
                if let color { a.color = color }
                if let width { a.strokeWidth = width }
                if let fill { a.fill = fill }
                if let dashed { a.dashed = dashed }
                if let handDrawn { a.handDrawnSeed = handDrawn ? (a.handDrawnSeed ?? UInt64.random(in: 1...UInt64.max)) : nil }
                if let width, case let .text(f, t, _, p) = a.kind {
                    let fs = 14 * Double(self.ppp) * max(1, width / 4)
                    let size = AnnotationDrawer.bubbleSize(t, fontSize: CGFloat(fs))
                    a.kind = .text(frame: CGRect(origin: f.origin, size: size), text: t, fontSize: fs, pointer: p)
                }
            }
        }
    }

    func rerollHandDrawn() {
        guard let id = selectedID else { return }
        session.edit { _ in self.replace(id) { $0.handDrawnSeed = UInt64.random(in: 1...UInt64.max) } }
    }

    func duplicateSelected() {
        guard var a = selectedAnnotation else { return }
        a.id = UUID()
        a.translate(dx: 16 * ppp, dy: 16 * ppp)
        session.edit { $0.document.annotations.append(a) }
        selectedID = a.id
    }

    func pasteImage(_ image: CGImage) {
        let c = toImage(NSPoint(x: bounds.midX, y: bounds.midY))
        session.edit { s in
            let id = UUID()
            s.overlays[id] = image
            let f = CGRect(x: (c.x - CGFloat(image.width) / 2).rounded(), y: (c.y - CGFloat(image.height) / 2).rounded(), width: CGFloat(image.width), height: CGFloat(image.height))
            s.document.annotations.append(Annotation(kind: .overlay(imageID: id, frame: f, opacity: 1), color: .palette[6], strokeWidth: 0))
        }
        selectedID = session.document.annotations.last?.id
    }

    func toggleContrastMode() {
        Prefs.contrastMode = Prefs.contrastMode == .wcag ? .apca : .wcag
        contrastCache = nil
        needsDisplay = true
    }

    private func sessionChanged() {
        contrastCache = nil
        if let id = selectedID, !session.document.annotations.contains(where: { $0.id == id }) { selectedID = nil }
        layoutMarqueeBar()
        needsDisplay = true
        delegate?.canvasStatusChanged(self)
        delegate?.canvasSelectionChanged(self)
    }

    // MARK: Marquee action bar

    func layoutMarqueeBar() {
        guard let m = marquee, !m.isEmpty, case .none = drag else {
            if case .none = drag {} else { marqueeBar.isHidden = true; return }
            marqueeBar.isHidden = true
            return
        }
        if marqueeBar.superview == nil { addSubview(marqueeBar) }
        marqueeBar.isHidden = false
        let r = toView(m.cgRect)
        let size = marqueeBar.fittingSize
        var y = r.maxY + 8
        if y + size.height > bounds.maxY - 4 { y = r.minY - size.height - 30 }
        if y < 4 { y = r.maxY - size.height - 8 }
        marqueeBar.frame = NSRect(x: min(max(4, r.midX - size.width / 2), bounds.maxX - size.width - 4), y: y, width: size.width, height: size.height)
    }
}

/// Small floating toolbar under the selection: crop, OCR, imprint size, pixelate, erase, padding.
final class MarqueeBar: NSVisualEffectView {
    weak var canvas: CanvasView?

    init(canvas: CanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        material = .hudWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 7
        let items: [(String, String, Selector)] = [
            ("crop", "Crop (↩)", #selector(crop)),
            ("text.viewfinder", "Copy text (⌘O)", #selector(ocr)),
            ("ruler", "Imprint size (I)", #selector(imprint)),
            ("square.grid.3x3.fill", "Pixelate (B)", #selector(pixelate)),
            ("textformat", "Pixelate text only (⇧B)", #selector(pixelateText)),
            ("eraser", "Erase (⌫)", #selector(erase)),
            ("eraser.line.dashed", "Erase text only (⇧⌫)", #selector(eraseText)),
            ("arrow.up.left.and.arrow.down.right", "Auto-adjust (A)", #selector(adjust)),
            ("square.dashed", "Add 8 px padding", #selector(pad)),
            ("pin", "Pin selection (P)", #selector(pin)),
        ]
        let stack = NSStackView()
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 4, bottom: 3, right: 4)
        for (sym, tip, sel) in items {
            let b = NSButton(image: NSImage(systemSymbolName: sym, accessibilityDescription: tip)!, target: self, action: sel)
            b.bezelStyle = .accessoryBarAction
            b.isBordered = false
            b.toolTip = tip
            b.contentTintColor = .white
            b.widthAnchor.constraint(equalToConstant: 26).isActive = true
            stack.addArrangedSubview(b)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func act(_ a: EditorAction) { if let c = canvas { c.delegate?.canvas(c, perform: a) } }
    @objc private func crop() { act(.crop) }
    @objc private func ocr() { act(.ocr) }
    @objc private func pin() { act(.pin) }
    @objc private func pixelate() { act(.pixelate(textOnly: false)) }
    @objc private func pixelateText() { act(.pixelate(textOnly: true)) }
    @objc private func erase() { act(.erase(textOnly: false)) }
    @objc private func eraseText() { act(.erase(textOnly: true)) }
    @objc private func imprint() {
        guard let c = canvas, let m = c.marquee else { return }
        c.session.edit { $0.document.annotations.append(Annotation(kind: .sizeImprint(m.cgRect, label: c.sizeLabel(m.width, m.height)), color: RGBAColor(0.93, 0.2, 0.2), strokeWidth: 1)) }
    }
    @objc private func adjust() {
        guard let c = canvas, let m = c.marquee else { return }
        c.marquee = ImageAnalysis.autoAdjust(c.session.pixels, m)
        c.layoutMarqueeBar()
    }
    @objc private func pad() {
        guard let c = canvas, let m = c.marquee else { return }
        c.marquee = ImageAnalysis.pad(m, by: 8, width: c.session.base.width, height: c.session.base.height)
        c.layoutMarqueeBar()
    }
}
