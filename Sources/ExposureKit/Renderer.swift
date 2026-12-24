import AppKit
import ExposureCore
import ImageIO
import UniformTypeIdentifiers

/// Draws a session into any y-down context. The editor canvas and every export share this code,
/// so what you see is what you save.
enum Renderer {
    struct Options {
        var includeBackdrop = true
        var showOverlays = true
        var overlayOpacityOverride: Double?
        var excluding: Set<UUID> = []   // e.g. the text bubble being edited
    }

    /// Size of the final image (content rect, or backdrop canvas around it).
    static func outputRect(_ s: ShotSession, includeBackdrop: Bool) -> CGRect {
        let content = s.document.contentRect
        guard includeBackdrop, let b = s.document.backdrop else { return content }
        let size = b.canvasSize(for: content.size)
        return CGRect(x: content.midX - size.width / 2, y: content.midY - size.height / 2, width: size.width, height: size.height).integral
    }

    /// Draws everything in image-pixel coordinates. The context must be y-down and have an
    /// `NSGraphicsContext` current (for text).
    static func draw(_ s: ShotSession, in ctx: CGContext, options: Options = Options(), interpolation: CGInterpolationQuality = .none) {
        let doc = s.document
        let content = doc.contentRect
        let imageRect = doc.imageRect

        if options.includeBackdrop, let b = doc.backdrop {
            let outer = outputRect(s, includeBackdrop: true)
            ctx.setFillColor(b.color.cgColor)
            ctx.fill(outer)
            let radius = CGFloat(b.cornerRadius * doc.pixelsPerPoint)
            let shape = CGPath(roundedRect: content, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -CGFloat(b.shadowOffsetY * doc.pixelsPerPoint)),
                          blur: CGFloat(b.shadowRadius * doc.pixelsPerPoint),
                          color: CGColor(gray: 0, alpha: b.shadowOpacity))
            ctx.addPath(shape)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip()
            drawContent(s, ctx: ctx, imageRect: imageRect, content: content, options: options, interpolation: interpolation)
            ctx.restoreGState()
        } else {
            drawContent(s, ctx: ctx, imageRect: imageRect, content: content, options: options, interpolation: interpolation)
        }
    }

    private static func drawContent(_ s: ShotSession, ctx: CGContext, imageRect: CGRect, content: CGRect, options: Options,
                                    interpolation: CGInterpolationQuality) {
        if content != imageRect, s.document.backdrop != nil {
            // Canvas grown past the image: fill with white under the backdrop's rounded card.
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(content)
        }
        ctx.interpolationQuality = interpolation
        ImageUtil.draw(s.base, in: imageRect, ctx: ctx)
        let drawer = AnnotationDrawer(session: s, ctx: ctx, content: content)
        for a in s.document.annotations where !options.excluding.contains(a.id) {
            if case let .overlay(id, frame, opacity) = a.kind {
                guard options.showOverlays, let img = s.overlays[id] else { continue }
                ctx.saveGState()
                ctx.setAlpha(CGFloat(options.overlayOpacityOverride ?? opacity))
                ctx.interpolationQuality = interpolation
                ImageUtil.draw(img, in: frame, ctx: ctx)
                ctx.restoreGState()
                continue
            }
            drawer.draw(a)
        }
    }

    /// Full-resolution render, independent of the editor zoom.
    static func render(_ s: ShotSession, includeBackdrop: Bool = true, options: Options? = nil) -> CGImage? {
        var opts = options ?? Options()
        opts.includeBackdrop = includeBackdrop
        let out = outputRect(s, includeBackdrop: includeBackdrop)
        guard let ctx = ImageUtil.flippedContext(width: Int(out.width), height: Int(out.height), space: s.colorSpace) else { return nil }
        ctx.translateBy(x: -out.minX, y: -out.minY)
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        draw(s, in: ctx, options: opts, interpolation: .none)
        NSGraphicsContext.current = prev
        return ctx.makeImage()
    }

    /// Final image for output; optionally downscaled from Retina to 1×.
    static func export(_ s: ShotSession, downscale: Bool = false) -> CGImage? {
        guard let img = render(s) else { return nil }
        let ppp = CGFloat(s.document.pixelsPerPoint)
        guard downscale, ppp > 1 else { return img }
        return ImageUtil.scaled(img, to: CGSize(width: (CGFloat(img.width) / ppp).rounded(), height: (CGFloat(img.height) / ppp).rounded())) ?? img
    }

    /// Two-frame before/after GIF: base image, then with overlays at full opacity.
    static func beforeAfterGIF(_ s: ShotSession, to url: URL) -> Bool {
        var before = Options(); before.showOverlays = false
        var after = Options(); after.overlayOpacityOverride = 1
        guard let a = render(s, includeBackdrop: false, options: before), let b = render(s, includeBackdrop: false, options: after),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil) else { return false }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0]] as CFDictionary
        // ImageIO builds one global palette per frame; rendering both frames from the same pixels keeps them consistent.
        CGImageDestinationAddImage(dest, a, frame)
        CGImageDestinationAddImage(dest, b, frame)
        return CGImageDestinationFinalize(dest)
    }
}

/// Vector drawing of a single annotation (image-pixel coordinates, y-down context).
struct AnnotationDrawer {
    let session: ShotSession
    let ctx: CGContext
    let content: CGRect

    var ppp: CGFloat { CGFloat(session.document.pixelsPerPoint) }

    func draw(_ a: Annotation) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let color = a.color.cgColor
        let w = CGFloat(a.strokeWidth) * ppp
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(w)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if a.dashed { ctx.setLineDash(phase: 0, lengths: [w * 2, w * 1.6]) }

        switch a.kind {
        case let .arrow(s, e, c, head, double):
            drawArrow(s, e, control: c, head: head, double: double, width: w, seed: a.handDrawnSeed)

        case let .line(s, e):
            if let seed = a.handDrawnSeed { strokeSegments(Rough.line(s, e, seed: seed)) } else {
                ctx.move(to: s); ctx.addLine(to: e); ctx.strokePath()
            }

        case let .rect(r):
            let radius = min(w * 1.5, min(r.width, r.height) / 4)
            let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
            fillShape(path, mode: a.fill, color: a.color)
            if a.fill != .filled || a.handDrawnSeed != nil {
                if let seed = a.handDrawnSeed { strokeSegments(Rough.rect(r, seed: seed)) } else { ctx.addPath(path); ctx.strokePath() }
            }

        case let .oval(r):
            let path = CGPath(ellipseIn: r, transform: nil)
            fillShape(path, mode: a.fill, color: a.color)
            if a.fill != .filled || a.handDrawnSeed != nil {
                if let seed = a.handDrawnSeed {
                    for pts in Rough.ellipse(r, seed: seed) { strokePolyline(pts) }
                } else { ctx.addPath(path); ctx.strokePath() }
            }

        case let .text(frame, text, fontSize, pointer):
            drawBubble(frame, text: text, fontSize: CGFloat(fontSize), pointer: pointer, color: a.color, seed: a.handDrawnSeed)

        case let .freehand(points, variability, smoothing):
            drawFreehand(points, width: w, variability: variability, smoothing: CGFloat(smoothing))

        case let .highlighter(points, square):
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(a.color.with(alpha: 0.45).cgColor)
            ctx.setLineWidth(w * 4)
            ctx.setLineCap(square ? .butt : .round)
            guard let f = points.first else { return }
            ctx.move(to: f)
            for p in points.dropFirst() { ctx.addLine(to: p) }
            if points.count == 1 { ctx.addLine(to: CGPoint(x: f.x + 0.1, y: f.y)) }
            ctx.strokePath()

        case let .spotlight(r, oval, darkness):
            let outer = content.insetBy(dx: -1, dy: -1)
            let path = CGMutablePath()
            path.addRect(outer)
            if oval { path.addEllipse(in: r) } else { path.addRoundedRect(in: r, cornerWidth: 4 * ppp, cornerHeight: 4 * ppp) }
            ctx.addPath(path)
            ctx.setFillColor(CGColor(gray: 0, alpha: CGFloat(min(9, max(1, darkness))) * 0.1))
            ctx.fillPath(using: .evenOdd)

        case let .counter(center, value, pointer):
            drawCounter(center, value: value, pointer: pointer, color: a.color, width: w)

        case let .ruler(s, e, label):
            drawRuler(s, e, label: label, color: a.color)

        case let .sizeImprint(r, label):
            ctx.setLineWidth(max(1, ppp))
            ctx.stroke(r.insetBy(dx: ppp / 2, dy: ppp / 2))
            drawLabel(label, at: CGPoint(x: r.midX, y: r.maxY + 4 * ppp), color: a.color, anchorTop: true)

        case let .guide(vertical, pos):
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [])
            let p = CGFloat(pos) + 0.5
            if vertical { ctx.move(to: CGPoint(x: p, y: content.minY)); ctx.addLine(to: CGPoint(x: p, y: content.maxY)) } else {
                ctx.move(to: CGPoint(x: content.minX, y: p)); ctx.addLine(to: CGPoint(x: content.maxX, y: p))
            }
            ctx.strokePath()

        case let .magnifier(source, center, radius):
            let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -3 * ppp), blur: 10 * ppp, color: CGColor(gray: 0, alpha: 0.4))
            ctx.fillEllipse(in: circle)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addEllipse(in: circle)
            ctx.clip()
            if let crop = session.base.cropping(to: source.intersection(session.document.imageRect).integral) {
                ctx.interpolationQuality = .none
                ImageUtil.draw(crop, in: circle, ctx: ctx)
            }
            ctx.restoreGState()
            ctx.setLineWidth(max(2, w / 2))
            ctx.strokeEllipse(in: circle)

        case .overlay:
            break
        }
    }

    // MARK: Pieces

    private func fillShape(_ path: CGPath, mode: FillMode, color: RGBAColor) {
        switch mode {
        case .outline: return
        case .filled: ctx.setFillColor(color.cgColor)
        case .translucent: ctx.setFillColor(color.with(alpha: 0.3).cgColor)
        }
        ctx.addPath(path)
        ctx.fillPath()
    }

    private func strokeSegments(_ segs: [CubicSegment]) {
        for s in segs {
            ctx.move(to: s.p0)
            ctx.addCurve(to: s.p3, control1: s.c1, control2: s.c2)
        }
        ctx.strokePath()
    }

    private func strokePolyline(_ pts: [CGPoint]) {
        guard pts.count > 1 else { return }
        let segs = Geometry.catmullRom(pts)
        ctx.move(to: pts[0])
        for s in segs { ctx.addCurve(to: s.p3, control1: s.c1, control2: s.c2) }
        ctx.strokePath()
    }

    /// Longer arrows get relatively slimmer; short ones never get a head bigger than the arrow.
    static func arrowWidth(_ w: CGFloat, length: CGFloat) -> CGFloat {
        let slim = w * (0.75 + 0.5 * min(1, 120 / max(length, 1)))
        return min(slim, max(1, length / 5))
    }

    private func drawArrow(_ s: CGPoint, _ e: CGPoint, control: CGPoint?, head: ArrowHead, double: Bool, width w0: CGFloat, seed: UInt64?) {
        let len = hypot(e.x - s.x, e.y - s.y)
        guard len > 0.5 else { return }
        let w = Self.arrowWidth(w0, length: len)
        // Curve control: the stored handle is the point the curve passes through at t = 0.5.
        let ctrl = control.map { Geometry.quadControl(through: $0, s, e) }
        func tangent(atEnd: Bool) -> CGFloat {
            if let c = ctrl { return atEnd ? atan2(e.y - c.y, e.x - c.x) : atan2(s.y - c.y, s.x - c.x) }
            return atEnd ? atan2(e.y - s.y, e.x - s.x) : atan2(s.y - e.y, s.x - e.x)
        }
        let headLen = head == .thin ? w * 4 : w * 3.2
        let headHalf = head == .thin ? w * 1.4 : w * 1.9
        // Shorten the shaft so its round cap does not poke through a solid head.
        func inset(_ p: CGPoint, angle: CGFloat) -> CGPoint {
            guard head == .solid || head == .thin else { return p }
            return CGPoint(x: p.x - cos(angle) * headLen * 0.8, y: p.y - sin(angle) * headLen * 0.8)
        }
        let aEnd = tangent(atEnd: true), aStart = tangent(atEnd: false)
        let shaftEnd = inset(e, angle: aEnd)
        let shaftStart = double ? inset(s, angle: aStart) : s
        ctx.setLineWidth(w)
        if let seed, ctrl == nil {
            strokeSegments(Rough.line(shaftStart, shaftEnd, seed: seed))
        } else {
            ctx.move(to: shaftStart)
            if let c = ctrl { ctx.addQuadCurve(to: shaftEnd, control: c) } else { ctx.addLine(to: shaftEnd) }
            ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])
        func drawHead(at tip: CGPoint, angle: CGFloat) {
            let back = CGPoint(x: tip.x - cos(angle) * headLen, y: tip.y - sin(angle) * headLen)
            let nx = -sin(angle) * headHalf, ny = cos(angle) * headHalf
            let l = CGPoint(x: back.x + nx, y: back.y + ny), r = CGPoint(x: back.x - nx, y: back.y - ny)
            switch head {
            case .solid, .thin:
                ctx.move(to: tip); ctx.addLine(to: l); ctx.addLine(to: r); ctx.closePath()
                ctx.setLineWidth(w * 0.5)
                ctx.drawPath(using: .fillStroke)
            case .open:
                ctx.setLineWidth(w)
                ctx.move(to: l); ctx.addLine(to: tip); ctx.addLine(to: r)
                ctx.strokePath()
            case .round:
                let rr = w * 1.3
                ctx.fillEllipse(in: CGRect(x: tip.x - rr, y: tip.y - rr, width: rr * 2, height: rr * 2))
            }
        }
        drawHead(at: e, angle: aEnd)
        if double { drawHead(at: s, angle: aStart) }
    }

    private func drawFreehand(_ points: [CGPoint], width w: CGFloat, variability: Bool, smoothing: CGFloat) {
        guard let first = points.first else { return }
        if points.count == 1 {
            ctx.fillEllipse(in: CGRect(x: first.x - w / 2, y: first.y - w / 2, width: w, height: w))
            return
        }
        let simplified = Geometry.simplify(points, epsilon: max(0.3, smoothing) * ppp)
        let segs = Geometry.catmullRom(simplified)
        if !variability {
            ctx.move(to: first)
            for s in segs { ctx.addCurve(to: s.p3, control1: s.c1, control2: s.c2) }
            ctx.strokePath()
            return
        }
        // Width follows "speed": long segments are fast strokes and get thinner.
        for s in segs {
            let len = hypot(s.p3.x - s.p0.x, s.p3.y - s.p0.y)
            ctx.setLineWidth(w * (0.55 + 0.9 * max(0, 1 - len / (w * 12))))
            ctx.move(to: s.p0)
            ctx.addCurve(to: s.p3, control1: s.c1, control2: s.c2)
            ctx.strokePath()
        }
    }

    static func textAttributes(fontSize: CGFloat, on color: RGBAColor) -> [NSAttributedString.Key: Any] {
        let dark = ColorMath.prefersDarkText(on: color.rgb8)
        return [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: dark ? NSColor.black : NSColor.white,
        ]
    }

    /// Bubble size for `text` (padding included).
    static func bubbleSize(_ text: String, fontSize: CGFloat) -> CGSize {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]
        let s = (text.isEmpty ? " " : text as NSString).boundingRect(with: CGSize(width: 100_000, height: 100_000),
                                                                      options: [.usesLineFragmentOrigin], attributes: attrs)
        return CGSize(width: ceil(s.width) + fontSize * 1.1, height: ceil(s.height) + fontSize * 0.7)
    }

    private func drawBubble(_ frame: CGRect, text: String, fontSize: CGFloat, pointer: CGPoint?, color: RGBAColor, seed: UInt64?) {
        let radius = min(frame.height / 2, fontSize * 0.5)
        let path = CGMutablePath()
        path.addRoundedRect(in: frame, cornerWidth: radius, cornerHeight: radius)
        if let p = pointer, !frame.contains(p) {
            // Wedge from the bubble centre towards the pointer tip.
            let c = CGPoint(x: frame.midX, y: frame.midY)
            let ang = atan2(p.y - c.y, p.x - c.x)
            let half = min(frame.width, frame.height) * 0.22
            let nx = -sin(ang) * half, ny = cos(ang) * half
            path.move(to: CGPoint(x: c.x + nx, y: c.y + ny))
            path.addLine(to: p)
            path.addLine(to: CGPoint(x: c.x - nx, y: c.y - ny))
            path.closeSubpath()
        }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1 * ppp), blur: 4 * ppp, color: CGColor(gray: 0, alpha: 0.25))
        ctx.setFillColor(color.cgColor)
        ctx.addPath(path)
        ctx.fillPath(using: .winding)
        ctx.restoreGState()
        if let seed {
            ctx.setStrokeColor(ColorMath.prefersDarkText(on: color.rgb8) ? CGColor(gray: 0, alpha: 0.6) : CGColor(gray: 1, alpha: 0.7))
            ctx.setLineWidth(max(1, fontSize / 12))
            strokeSegments(Rough.rect(frame.insetBy(dx: 2, dy: 2), seed: seed))
        }
        let inner = frame.insetBy(dx: fontSize * 0.55, dy: fontSize * 0.35)
        (text as NSString).draw(with: inner, options: [.usesLineFragmentOrigin], attributes: Self.textAttributes(fontSize: fontSize, on: color))
    }

    static func counterRadius(width w: CGFloat) -> CGFloat { max(10, w * 3.2) }

    private func drawCounter(_ c: CGPoint, value: Int, pointer: CGPoint?, color: RGBAColor, width w: CGFloat) {
        let r = Self.counterRadius(width: w)
        ctx.setFillColor(color.cgColor)
        if let p = pointer, hypot(p.x - c.x, p.y - c.y) > r * 1.2 {
            let ang = atan2(p.y - c.y, p.x - c.x)
            let half = r * 0.75
            ctx.move(to: CGPoint(x: c.x - sin(ang) * half, y: c.y + cos(ang) * half))
            ctx.addLine(to: p)
            ctx.addLine(to: CGPoint(x: c.x + sin(ang) * half, y: c.y - cos(ang) * half))
            ctx.closePath()
            ctx.fillPath()
        }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1 * ppp), blur: 3 * ppp, color: CGColor(gray: 0, alpha: 0.3))
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        ctx.restoreGState()
        let attrs = Self.textAttributes(fontSize: r * 1.15, on: color)
        let s = String(value) as NSString
        let size = s.size(withAttributes: attrs)
        s.draw(at: CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2), withAttributes: attrs)
    }

    private func drawRuler(_ s: CGPoint, _ e: CGPoint, label: String, color: RGBAColor) {
        let lw = max(1, ppp)
        ctx.setLineWidth(lw)
        ctx.setLineCap(.butt)
        ctx.move(to: s); ctx.addLine(to: e); ctx.strokePath()
        let ang = atan2(e.y - s.y, e.x - s.x)
        let t = 5 * ppp
        for p in [s, e] {
            ctx.move(to: CGPoint(x: p.x - sin(ang) * t, y: p.y + cos(ang) * t))
            ctx.addLine(to: CGPoint(x: p.x + sin(ang) * t, y: p.y - cos(ang) * t))
        }
        ctx.strokePath()
        let mid = CGPoint(x: (s.x + e.x) / 2, y: (s.y + e.y) / 2)
        let vertical = abs(e.y - s.y) > abs(e.x - s.x)
        drawLabel(label, at: vertical ? CGPoint(x: mid.x + 8 * ppp, y: mid.y) : CGPoint(x: mid.x, y: mid.y + 6 * ppp),
                  color: color, anchorTop: !vertical, anchorLeft: vertical)
    }

    /// Small coloured pill with white text.
    func drawLabel(_ text: String, at p: CGPoint, color: RGBAColor, anchorTop: Bool = false, anchorLeft: Bool = false) {
        let fs = 10.5 * ppp
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: fs, weight: .semibold),
                                                    .foregroundColor: ColorMath.prefersDarkText(on: color.rgb8) ? NSColor.black : NSColor.white]
        let s = text as NSString
        let size = s.size(withAttributes: attrs)
        let pad = CGSize(width: 4 * ppp, height: 1.5 * ppp)
        var r = CGRect(x: p.x - size.width / 2 - pad.width, y: p.y - size.height / 2 - pad.height,
                       width: size.width + pad.width * 2, height: size.height + pad.height * 2)
        if anchorTop { r.origin.y = p.y }
        if anchorLeft { r.origin.x = p.x }
        ctx.setFillColor(color.cgColor)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 3 * ppp, cornerHeight: 3 * ppp, transform: nil))
        ctx.fillPath()
        s.draw(at: CGPoint(x: r.minX + pad.width, y: r.minY + pad.height), withAttributes: attrs)
    }
}
