import CoreGraphics
import Foundation

public struct CubicSegment: Equatable, Sendable {
    public var p0: CGPoint, c1: CGPoint, c2: CGPoint, p3: CGPoint
}

public enum Geometry {
    public static func distance(_ p: CGPoint, segment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    public static func quadSamples(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, count: Int) -> [CGPoint] {
        (0...count).map { i in
            let t = CGFloat(i) / CGFloat(count), u = 1 - t
            return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
        }
    }

    /// Quadratic control point such that the curve passes through `mid` at t = 0.5 (the dragged bend handle).
    public static func quadControl(through mid: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: 2 * mid.x - (a.x + b.x) / 2, y: 2 * mid.y - (a.y + b.y) / 2)
    }

    /// Ramer–Douglas–Peucker simplification.
    public static func simplify(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        var maxD: CGFloat = 0, idx = 0
        for i in 1..<(pts.count - 1) {
            let d = distance(pts[i], segment: pts[0], pts[pts.count - 1])
            if d > maxD { maxD = d; idx = i }
        }
        if maxD > epsilon {
            let left = simplify(Array(pts[0...idx]), epsilon: epsilon)
            let right = simplify(Array(pts[idx...]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        }
        return [pts[0], pts[pts.count - 1]]
    }

    /// Catmull-Rom spline through `pts` as cubic Bézier segments.
    public static func catmullRom(_ pts: [CGPoint], tension: CGFloat = 0.5) -> [CubicSegment] {
        guard pts.count > 1 else { return [] }
        var out: [CubicSegment] = []
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            let k = tension / 3
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) * k, y: p1.y + (p2.y - p0.y) * k)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) * k, y: p2.y - (p3.y - p1.y) * k)
            out.append(CubicSegment(p0: p1, c1: c1, c2: c2, p3: p2))
        }
        return out
    }

    /// Snaps the direction from `a` to `b` to the nearest 45°.
    public static func snap45(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        let ang = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        return CGPoint(x: a.x + cos(ang) * len, y: a.y + sin(ang) * len)
    }
}

/// Hand-drawn ("sketchy") strokes, after the Rough.js approach: each edge is drawn twice as slightly
/// offset Bézier curves with seeded jitter, so the same seed always gives the same drawing.
public enum Rough {
    public static func line(_ a: CGPoint, _ b: CGPoint, seed: UInt64, roughness: CGFloat = 1) -> [CubicSegment] {
        var rng = SeededRandom(seed: seed ^ UInt64(bitPattern: Int64(a.x * 31 + a.y * 17 + b.x * 13 + b.y * 7)))
        let len = hypot(b.x - a.x, b.y - a.y)
        let offset = min(len * 0.05, 4) * roughness + 0.5
        func j() -> CGFloat { CGFloat(rng.signedUnit()) * offset }
        return (0..<2).map { pass in
            let k = pass == 0 ? 1 : 0.6
            let p0 = CGPoint(x: a.x + j() * k, y: a.y + j() * k)
            let p3 = CGPoint(x: b.x + j() * k, y: b.y + j() * k)
            let c1 = CGPoint(x: a.x + (b.x - a.x) * 0.35 + j() * 1.5, y: a.y + (b.y - a.y) * 0.35 + j() * 1.5)
            let c2 = CGPoint(x: a.x + (b.x - a.x) * 0.70 + j() * 1.5, y: a.y + (b.y - a.y) * 0.70 + j() * 1.5)
            return CubicSegment(p0: p0, c1: c1, c2: c2, p3: p3)
        }
    }

    public static func rect(_ r: CGRect, seed: UInt64) -> [CubicSegment] {
        let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        return (0..<4).flatMap { line(c[$0], c[($0 + 1) % 4], seed: seed &+ UInt64($0)) }
    }

    /// A wobbly ellipse that overshoots its start a little, drawn twice.
    public static func ellipse(_ r: CGRect, seed: UInt64) -> [[CGPoint]] {
        var rng = SeededRandom(seed: seed)
        return (0..<2).map { _ in
            let n = 28
            let start = CGFloat(rng.signedUnit()) * .pi
            let overshoot = 0.15 + CGFloat(abs(rng.signedUnit())) * 0.25
            return (0...n).map { i in
                let t = start + (2 * .pi + overshoot) * CGFloat(i) / CGFloat(n)
                let wob = 1 + CGFloat(rng.signedUnit()) * 0.025
                return CGPoint(x: r.midX + cos(t) * r.width / 2 * wob, y: r.midY + sin(t) * r.height / 2 * wob)
            }
        }
    }
}
