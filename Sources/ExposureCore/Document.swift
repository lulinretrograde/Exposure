import CoreGraphics
import Foundation

public struct RGBAColor: Codable, Hashable, Sendable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public init(_ c: RGB8) { self.init(Double(c.r) / 255, Double(c.g) / 255, Double(c.b) / 255) }
    public var rgb8: RGB8 { RGB8(UInt8((r * 255).rounded()), UInt8((g * 255).rounded()), UInt8((b * 255).rounded())) }
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    public func with(alpha: Double) -> RGBAColor { RGBAColor(r, g, b, alpha) }

    /// The eight default annotation colours.
    public static let palette: [RGBAColor] = [
        RGBAColor(0.94, 0.20, 0.20), RGBAColor(1.00, 0.55, 0.10), RGBAColor(1.00, 0.84, 0.10), RGBAColor(0.20, 0.75, 0.35),
        RGBAColor(0.15, 0.50, 0.98), RGBAColor(0.62, 0.30, 0.92), RGBAColor(0.10, 0.10, 0.10), RGBAColor(1, 1, 1),
    ]
}

public enum FillMode: String, Codable, CaseIterable, Sendable { case outline, filled, translucent }
public enum ArrowHead: String, Codable, CaseIterable, Sendable { case solid, open, thin, round }

public indirect enum AnnotationKind: Codable, Equatable, Sendable {
    case arrow(start: CGPoint, end: CGPoint, control: CGPoint?, head: ArrowHead, double: Bool)
    case line(start: CGPoint, end: CGPoint)
    case rect(CGRect)
    case oval(CGRect)
    /// Speech bubble: `frame` is the bubble, `pointer` the optional tip.
    case text(frame: CGRect, text: String, fontSize: Double, pointer: CGPoint?)
    case freehand(points: [CGPoint], variability: Bool, smoothing: Double)
    case highlighter(points: [CGPoint], squareCap: Bool)
    case spotlight(CGRect, oval: Bool, darkness: Int)
    case counter(center: CGPoint, value: Int, pointer: CGPoint?)
    case ruler(start: CGPoint, end: CGPoint, label: String)
    case sizeImprint(CGRect, label: String)
    case guide(vertical: Bool, position: Double)
    case magnifier(source: CGRect, center: CGPoint, radius: Double)
    case overlay(imageID: UUID, frame: CGRect, opacity: Double)
}

public struct Annotation: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var kind: AnnotationKind
    public var color: RGBAColor
    public var strokeWidth: Double
    public var fill: FillMode = .outline
    public var dashed = false
    /// Non-nil = hand-drawn style; the seed keeps the wobble identical across launches. Cmd+R re-rolls it.
    public var handDrawnSeed: UInt64?

    public init(kind: AnnotationKind, color: RGBAColor, strokeWidth: Double, fill: FillMode = .outline,
                dashed: Bool = false, handDrawnSeed: UInt64? = nil) {
        self.kind = kind; self.color = color; self.strokeWidth = strokeWidth
        self.fill = fill; self.dashed = dashed; self.handDrawnSeed = handDrawnSeed
    }

    // MARK: Geometry

    /// Draggable control points, in image pixels.
    public var handles: [CGPoint] {
        switch kind {
        case let .arrow(s, e, c, _, _): return [s, e, c ?? CGPoint(x: (s.x + e.x) / 2, y: (s.y + e.y) / 2)]
        case let .line(s, e), let .ruler(s, e, _): return [s, e]
        case let .rect(r), let .oval(r), let .spotlight(r, _, _), let .sizeImprint(r, _): return corners(r)
        case let .overlay(_, r, _): return corners(r)
        case let .text(r, _, _, p): return [p ?? CGPoint(x: r.midX, y: r.maxY + 30)]
        case let .counter(c, _, p): return [p ?? CGPoint(x: c.x + 40, y: c.y + 40)]
        case let .magnifier(src, c, rad): return [CGPoint(x: src.midX, y: src.midY), CGPoint(x: c.x + rad, y: c.y)]
        case .freehand, .highlighter, .guide: return []
        }
    }

    private func corners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    private static func moveCorner(_ r: CGRect, _ i: Int, _ p: CGPoint) -> CGRect {
        let opp: CGPoint
        switch i {
        case 0: opp = CGPoint(x: r.maxX, y: r.maxY)
        case 1: opp = CGPoint(x: r.minX, y: r.maxY)
        case 2: opp = CGPoint(x: r.minX, y: r.minY)
        default: opp = CGPoint(x: r.maxX, y: r.minY)
        }
        return CGRect(x: min(p.x, opp.x), y: min(p.y, opp.y), width: abs(p.x - opp.x), height: abs(p.y - opp.y))
    }

    public mutating func moveHandle(_ i: Int, to p: CGPoint) {
        switch kind {
        case let .arrow(s, e, c, h, d):
            kind = .arrow(start: i == 0 ? p : s, end: i == 1 ? p : e, control: i == 2 ? p : c, head: h, double: d)
        case let .line(s, e): kind = .line(start: i == 0 ? p : s, end: i == 1 ? p : e)
        case let .ruler(s, e, l): kind = .ruler(start: i == 0 ? p : s, end: i == 1 ? p : e, label: l)
        case let .rect(r): kind = .rect(Self.moveCorner(r, i, p))
        case let .oval(r): kind = .oval(Self.moveCorner(r, i, p))
        case let .spotlight(r, o, d): kind = .spotlight(Self.moveCorner(r, i, p), oval: o, darkness: d)
        case let .sizeImprint(r, l): kind = .sizeImprint(Self.moveCorner(r, i, p), label: l)
        case let .overlay(id, r, o): kind = .overlay(imageID: id, frame: Self.moveCorner(r, i, p), opacity: o)
        case let .text(r, t, f, _): kind = .text(frame: r, text: t, fontSize: f, pointer: p)
        case let .counter(c, v, _): kind = .counter(center: c, value: v, pointer: p)
        case let .magnifier(src, c, rad):
            if i == 0 {
                kind = .magnifier(source: CGRect(x: p.x - src.width / 2, y: p.y - src.height / 2, width: src.width, height: src.height), center: c, radius: rad)
            } else {
                let nr = max(12, hypot(p.x - c.x, p.y - c.y))
                kind = .magnifier(source: src, center: c, radius: nr)
            }
        case .freehand, .highlighter, .guide: break
        }
    }

    /// Applies an affine transform to the geometry. Text stays upright (only its position moves).
    public mutating func apply(_ t: CGAffineTransform) {
        func P(_ p: CGPoint) -> CGPoint { p.applying(t) }
        func R(_ r: CGRect) -> CGRect { r.applying(t).standardized }
        let scale = (abs(t.a * t.d - t.b * t.c)).squareRoot()
        switch kind {
        case let .arrow(s, e, c, h, d): kind = .arrow(start: P(s), end: P(e), control: c.map(P), head: h, double: d)
        case let .line(s, e): kind = .line(start: P(s), end: P(e))
        case let .ruler(s, e, l): kind = .ruler(start: P(s), end: P(e), label: l)
        case let .rect(r): kind = .rect(R(r))
        case let .oval(r): kind = .oval(R(r))
        case let .spotlight(r, o, d): kind = .spotlight(R(r), oval: o, darkness: d)
        case let .sizeImprint(r, l): kind = .sizeImprint(R(r), label: l)
        case let .overlay(id, r, o): kind = .overlay(imageID: id, frame: R(r), opacity: o)
        case let .text(r, txt, f, p):
            let c = P(CGPoint(x: r.midX, y: r.midY))
            let size = CGSize(width: r.width * scale, height: r.height * scale)
            kind = .text(frame: CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height),
                         text: txt, fontSize: f * scale, pointer: p.map(P))
        case let .counter(c, v, p): kind = .counter(center: P(c), value: v, pointer: p.map(P))
        case let .freehand(pts, v, s): kind = .freehand(points: pts.map(P), variability: v, smoothing: s)
        case let .highlighter(pts, sq): kind = .highlighter(points: pts.map(P), squareCap: sq)
        case let .magnifier(src, c, rad): kind = .magnifier(source: R(src), center: P(c), radius: rad * scale)
        case let .guide(v, pos):
            let p = P(v ? CGPoint(x: pos, y: 0) : CGPoint(x: 0, y: pos))
            // A 90° rotation turns a vertical guide horizontal.
            let rotated = abs(t.b) > abs(t.a)
            let nv = rotated ? !v : v
            kind = .guide(vertical: nv, position: nv ? p.x : p.y)
        }
        if scale != 1, scale > 0 { strokeWidth *= scale }
    }

    public mutating func translate(dx: CGFloat, dy: CGFloat) {
        let sw = strokeWidth
        apply(CGAffineTransform(translationX: dx, y: dy))
        strokeWidth = sw
    }

    /// Approximate bounds (including stroke) for hit-testing and canvas growth.
    public var bounds: CGRect {
        let pad = CGFloat(strokeWidth) * 2 + 4
        func box(_ pts: [CGPoint]) -> CGRect {
            guard let f = pts.first else { return .null }
            var r = CGRect(origin: f, size: .zero)
            for p in pts.dropFirst() { r = r.union(CGRect(origin: p, size: .zero)) }
            return r
        }
        let b: CGRect
        switch kind {
        case let .arrow(s, e, c, _, _): b = box([s, e] + (c.map { [$0] } ?? []))
        case let .line(s, e), let .ruler(s, e, _): b = box([s, e])
        case let .rect(r), let .oval(r), let .spotlight(r, _, _), let .sizeImprint(r, _): b = r
        case let .overlay(_, r, _): b = r
        case let .text(r, _, _, p): b = p.map { r.union(CGRect(origin: $0, size: .zero)) } ?? r
        case let .counter(c, _, p):
            let rad = max(12, strokeWidth * 4)
            let circle = CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)
            b = p.map { circle.union(CGRect(origin: $0, size: .zero)) } ?? circle
        case let .freehand(pts, _, _), let .highlighter(pts, _): b = box(pts)
        case let .magnifier(_, c, rad): b = CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)
        case .guide: b = .null
        }
        return b.isNull ? b : b.insetBy(dx: -pad, dy: -pad)
    }

    /// Hit test in image pixels with a tolerance (`slop`, already converted from screen points).
    public func hitTest(_ p: CGPoint, slop: CGFloat) -> Bool {
        switch kind {
        case let .line(s, e), let .ruler(s, e, _):
            return Geometry.distance(p, segment: s, e) <= slop + strokeWidth
        case let .arrow(s, e, c, _, _):
            if let c {
                let pts = Geometry.quadSamples(s, c, e, count: 24)
                return zip(pts, pts.dropFirst()).contains { Geometry.distance(p, segment: $0, $1) <= slop + strokeWidth }
            }
            return Geometry.distance(p, segment: s, e) <= slop + strokeWidth
        case let .freehand(pts, _, _), let .highlighter(pts, _):
            if pts.count == 1 { return hypot(p.x - pts[0].x, p.y - pts[0].y) <= slop + strokeWidth }
            return zip(pts, pts.dropFirst()).contains { Geometry.distance(p, segment: $0, $1) <= slop + strokeWidth }
        case let .rect(r), let .spotlight(r, _, _):
            if fill != .outline, case .rect = kind { return r.insetBy(dx: -slop, dy: -slop).contains(p) }
            let outer = r.insetBy(dx: -slop - strokeWidth, dy: -slop - strokeWidth)
            let inner = r.insetBy(dx: slop + strokeWidth, dy: slop + strokeWidth)
            return outer.contains(p) && (inner.isNull || inner.isEmpty || !inner.contains(p))
        case let .oval(r):
            guard r.width > 0, r.height > 0 else { return false }
            let nx = (p.x - r.midX) / (r.width / 2), ny = (p.y - r.midY) / (r.height / 2)
            let d = (nx * nx + ny * ny).squareRoot()
            if fill != .outline { return d <= 1 + slop / max(r.width, r.height) }
            return abs(d - 1) * min(r.width, r.height) / 2 <= slop + strokeWidth
        case let .guide(v, pos):
            return abs((v ? p.x : p.y) - pos) <= slop
        default:
            return bounds.contains(p)
        }
    }
}

public struct Backdrop: Codable, Equatable, Sendable {
    public enum Aspect: String, Codable, CaseIterable, Sendable {
        case free, wide = "16:9", classic = "4:3", square = "1:1"
        public var ratio: Double? {
            switch self { case .free: nil; case .wide: 16.0 / 9; case .classic: 4.0 / 3; case .square: 1 }
        }
    }
    public var colors: [RGBAColor]
    public var angle: Double = 135
    public var padding: Double = 64
    public var cornerRadius: Double = 12
    public var shadowRadius: Double = 30
    public var shadowOpacity: Double = 0.35
    public var shadowOffsetY: Double = 12
    public var aspect: Aspect = .free

    public init(colors: [RGBAColor]) { self.colors = colors }

    public static let presets: [Backdrop] = [
        Backdrop(colors: [RGBAColor(0.99, 0.55, 0.42), RGBAColor(0.55, 0.32, 0.93)]),
        Backdrop(colors: [RGBAColor(0.16, 0.73, 0.94), RGBAColor(0.25, 0.32, 0.86)]),
        Backdrop(colors: [RGBAColor(0.43, 0.87, 0.56), RGBAColor(0.08, 0.55, 0.62)]),
        Backdrop(colors: [RGBAColor(0.98, 0.83, 0.45), RGBAColor(0.96, 0.45, 0.45)]),
        Backdrop(colors: [RGBAColor(0.22, 0.24, 0.29), RGBAColor(0.07, 0.08, 0.10)]),
        Backdrop(colors: [RGBAColor(0.95, 0.95, 0.97), RGBAColor(0.84, 0.86, 0.90)]),
    ]

    /// Outer canvas size for an image of `size` (padding on all sides, then widened to the aspect ratio).
    public func canvasSize(for size: CGSize) -> CGSize {
        var w = size.width + 2 * padding, h = size.height + 2 * padding
        if let r = aspect.ratio {
            if w / h > r { h = w / r } else { w = h * r }
        }
        return CGSize(width: w.rounded(), height: h.rounded())
    }
}

/// Everything about a shot except its pixels. Annotations live apart from the bitmap so they stay
/// editable after rotation and when restored from history.
public struct ShotDocument: Codable, Sendable {
    public var id = UUID()
    public var created = Date()
    public var pixelsPerPoint: Double
    public var colorSpaceName: String
    public var imageSize: CGSize
    public var backdrop: Backdrop?
    public var annotations: [Annotation] = []
    public var counterNext = 1
    public var sourceApp = ""
    public var sourceWindow = ""
    public var mode = "area"

    /// Drawing past the image edge grows the canvas up to this many points on each side.
    public static let maxExtensionPoints: Double = 6000

    public init(pixelsPerPoint: Double, colorSpaceName: String, imageSize: CGSize) {
        self.pixelsPerPoint = pixelsPerPoint
        self.colorSpaceName = colorSpaceName
        self.imageSize = imageSize
    }

    public var imageRect: CGRect { CGRect(origin: .zero, size: imageSize) }

    /// Image rect grown to include annotations (capped at the maximum extension), integral.
    public var contentRect: CGRect {
        var r = imageRect
        let limit = Self.maxExtensionPoints * pixelsPerPoint
        let maxRect = imageRect.insetBy(dx: -limit, dy: -limit)
        for a in annotations where !a.bounds.isNull {
            if case .spotlight = a.kind { continue }
            r = r.union(a.bounds.intersection(maxRect))
        }
        return r.integral
    }
}
