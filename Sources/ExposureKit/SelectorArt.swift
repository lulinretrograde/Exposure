import AppKit
import ExposureCore

/// What the area selector shows, as layers: the frozen screen is uploaded once and then only moved, so
/// following the mouse on a 5K display changes a few shapes instead of redrawing the whole picture.
final class SelectorArt: NSView {
    struct State {
        var imageFrame = CGRect.zero
        var dim: CGFloat = 0.3
        var hole: CGRect?
        var handles = false
        var cross: NSPoint?
        var label: String?
        var hint: String?
        var loupe: (pixels: PixelBuffer, x: Int, y: Int, at: NSPoint)?
    }

    private let picture = CALayer()
    private let shade = CAShapeLayer()
    private let border = CAShapeLayer()
    private let grips = CAShapeLayer()
    private let crossV = CALayer(), crossH = CALayer()
    private let sizeBadge = BadgeView(), hintBadge = BadgeView()
    private let loupe = LoupeView()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // A hosted layer tree: AppKit leaves its sublayers alone.
        let host = CALayer()
        host.masksToBounds = true
        let stage = FlippedView(frame: bounds)
        stage.layer = host
        stage.wantsLayer = true
        stage.autoresizingMask = [.width, .height]
        picture.magnificationFilter = .nearest
        picture.contentsGravity = .resize
        shade.fillRule = .evenOdd
        border.fillColor = nil
        border.strokeColor = .white
        border.lineWidth = 1
        grips.fillColor = .white
        grips.strokeColor = CGColor(gray: 0, alpha: 0.6)
        grips.lineWidth = 1
        for c in [crossV, crossH] {
            c.backgroundColor = CGColor(gray: 1, alpha: 0.9)
            c.borderColor = CGColor(gray: 0, alpha: 0.35)
            c.shadowColor = .black
            c.shadowOpacity = 0.9
            c.shadowRadius = 1
            c.shadowOffset = .zero
        }
        for l in [picture, shade, border, grips, crossV, crossH] { host.addSublayer(l) }
        for v in [stage, loupe, sizeBadge, hintBadge] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setImage(_ image: CGImage?) { picture.contents = image }

    func show(_ s: State) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        picture.frame = s.imageFrame
        let p = CGMutablePath()
        p.addRect(bounds)
        if let h = s.hole { p.addRect(h) }
        shade.path = p
        shade.fillColor = CGColor(gray: 0, alpha: s.dim)
        border.path = s.hole.map { CGPath(rect: $0.insetBy(dx: -0.5, dy: -0.5), transform: nil) }

        if s.handles, let h = s.hole {
            let dots = CGMutablePath()
            for x in [h.minX, h.midX, h.maxX] {
                for y in [h.minY, h.midY, h.maxY] where x != h.midX || y != h.midY {
                    dots.addRect(CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
                }
            }
            grips.path = dots
        } else { grips.path = nil }

        crossV.isHidden = s.cross == nil
        crossH.isHidden = s.cross == nil
        if let c = s.cross {
            crossV.frame = CGRect(x: c.x - 0.5, y: 0, width: 1, height: bounds.height)
            crossH.frame = CGRect(x: 0, y: c.y - 0.5, width: bounds.width, height: 1)
            for l in [crossV, crossH] { l.shadowPath = CGPath(rect: l.bounds, transform: nil) }
        }

        sizeBadge.show(s.hole == nil ? nil : s.label) { size in
            NSPoint(x: s.hole!.minX, y: s.hole!.minY - 12 - size.height)
        }
        hintBadge.show(s.hint) { size in NSPoint(x: bounds.midX - size.width / 2, y: 40) }
        loupe.show(s.loupe, in: bounds)
    }
}

/// AppKit sets the layer's flipping from the view, and overrides it when it is set on the layer directly.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Small dark label that stays inside its superview.
private final class BadgeView: NSView {
    private var text = ""
    private static let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white,
    ]
    override var isFlipped: Bool { true }

    func show(_ s: String?, at place: (NSSize) -> NSPoint) {
        isHidden = s == nil
        guard let s, let area = superview?.bounds else { return }
        if s != text { text = s; needsDisplay = true }
        let t = (s as NSString).size(withAttributes: Self.attributes)
        let size = NSSize(width: ceil(t.width) + 10, height: ceil(t.height) + 4)
        var o = place(size)
        o.x = min(max(o.x, 4), area.maxX - size.width - 4)
        o.y = min(max(o.y, 4), area.maxY - size.height - 4)
        frame = NSRect(origin: NSPoint(x: o.x.rounded(), y: o.y.rounded()), size: size)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 0.75).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(at: NSPoint(x: 5, y: 2), withAttributes: Self.attributes)
    }
}

/// 15 x 15 device pixels around the cursor with grid, centre pixel, position and hex value.
private final class LoupeView: NSView {
    private static let count = 15, cell: CGFloat = 8, margin: CGFloat = 12
    private var content: (pixels: PixelBuffer, x: Int, y: Int, at: NSPoint)?
    private let badge = BadgeView()
    private var side: CGFloat { CGFloat(Self.count) * Self.cell }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(badge)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ c: (pixels: PixelBuffer, x: Int, y: Int, at: NSPoint)?, in area: NSRect) {
        isHidden = c == nil
        guard let c else { content = nil; return }
        let m = Self.margin
        var o = NSPoint(x: c.at.x + 24, y: c.at.y + 24)
        if o.x + side > area.maxX { o.x = c.at.x - 24 - side }
        if o.y + side + 22 > area.maxY { o.y = c.at.y - 46 - side }
        // Wide enough for the longest label, which is wider than the circle.
        frame = NSRect(x: o.x - m, y: o.y - m, width: side + m * 2 + 60, height: side + m * 2 + 14)
        if content?.x != c.x || content?.y != c.y { needsDisplay = true }
        content = c
        let hex = c.pixels.contains(c.x, c.y) ? ColorMath.hex(c.pixels.pixel(c.x, c.y)) : ""
        badge.show("\(c.x), \(c.y)  \(hex)") { _ in NSPoint(x: m + 4, y: m + side + 4) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let c = content else { return }
        let n = Self.count, cell = Self.cell
        let box = CGRect(x: Self.margin, y: Self.margin, width: side, height: side)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: CGColor(gray: 0, alpha: 0.5))
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
        ctx.fillEllipse(in: box)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addEllipse(in: box)
        ctx.clip()
        for j in 0..<n {
            for i in 0..<n {
                let x = c.x - n / 2 + i, y = c.y - n / 2 + j
                guard c.pixels.contains(x, y) else { continue }
                let p = c.pixels.pixel(x, y)
                ctx.setFillColor(CGColor(srgbRed: CGFloat(p.r) / 255, green: CGFloat(p.g) / 255, blue: CGFloat(p.b) / 255, alpha: 1))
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
        ctx.setStrokeColor(.white)
        ctx.setLineWidth(1.5)
        ctx.stroke(CGRect(x: box.minX + CGFloat(n / 2) * cell, y: box.minY + CGFloat(n / 2) * cell, width: cell, height: cell))
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.8))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: box)
    }
}
