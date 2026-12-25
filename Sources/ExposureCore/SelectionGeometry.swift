import CoreGraphics

/// Moving and resizing a selection rectangle, in any y-down coordinate space.
public enum SelectionGeometry {
    public enum Aspect: String, CaseIterable, Sendable {
        case free, square, standard, photo, wide
        public var ratio: CGFloat? {
            switch self { case .free: nil; case .square: 1; case .standard: 4 / 3; case .photo: 3 / 2; case .wide: 16 / 9 }
        }
        public var label: String {
            switch self { case .free: "Free"; case .square: "1:1"; case .standard: "4:3"; case .photo: "3:2"; case .wide: "16:9" }
        }
        public var next: Aspect {
            let all = Self.allCases
            return all[(all.firstIndex(of: self)! + 1) % all.count]
        }
    }

    /// Which part of the rectangle a point grabs. `dx`/`dy`: -1 = left/top side, 1 = right/bottom side, 0 = neither.
    public enum Grip: Equatable, Sendable { case inside, edge(dx: Int, dy: Int) }

    public static func grip(at p: CGPoint, of r: CGRect, slop: CGFloat) -> Grip? {
        guard r.insetBy(dx: -slop, dy: -slop).contains(p) else { return nil }
        // On a tiny rectangle the grips would cover everything; keep a middle to move it by.
        let sx = min(slop, r.width / 4), sy = min(slop, r.height / 4)
        let dx = p.x <= r.minX + sx ? -1 : p.x >= r.maxX - sx ? 1 : 0
        let dy = p.y <= r.minY + sy ? -1 : p.y >= r.maxY - sy ? 1 : 0
        return dx == 0 && dy == 0 ? .inside : .edge(dx: dx, dy: dy)
    }

    /// Rectangle from a fixed corner to `p`, inside `bounds`. With a ratio, the longer side leads and the
    /// result shrinks until it fits, so the ratio always holds.
    public static func rect(from a: CGPoint, to p: CGPoint, ratio: CGFloat?, in bounds: CGRect) -> CGRect {
        let q = CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
        let left = p.x < a.x, up = p.y < a.y
        var w = abs(q.x - a.x), h = abs(q.y - a.y)
        if let ratio {
            // Portrait drags get the portrait version of the ratio.
            let k = abs(p.y - a.y) > abs(p.x - a.x) ? 1 / ratio : ratio
            if w / k >= h { h = w / k } else { w = h * k }
            let roomX = left ? a.x - bounds.minX : bounds.maxX - a.x, roomY = up ? a.y - bounds.minY : bounds.maxY - a.y
            let fit = min(1, w > 0 ? roomX / w : 1, h > 0 ? roomY / h : 1)
            w *= fit; h *= fit
        }
        return CGRect(x: left ? a.x - w : a.x, y: up ? a.y - h : a.y, width: w, height: h)
    }

    /// Moves without leaving `bounds` and without changing the size.
    public static func move(_ r: CGRect, dx: CGFloat, dy: CGFloat, in bounds: CGRect) -> CGRect {
        CGRect(x: max(bounds.minX, min(r.minX + dx, bounds.maxX - r.width)),
               y: max(bounds.minY, min(r.minY + dy, bounds.maxY - r.height)), width: r.width, height: r.height)
    }

    /// Drags one side or corner to `p`. Dragging past the opposite side flips the rectangle.
    public static func resize(_ r: CGRect, dx: Int, dy: Int, to p: CGPoint, ratio: CGFloat?, in bounds: CGRect) -> CGRect {
        if dx != 0, dy != 0 {
            let fixed = CGPoint(x: dx < 0 ? r.maxX : r.minX, y: dy < 0 ? r.maxY : r.minY)
            return rect(from: fixed, to: p, ratio: ratio, in: bounds)
        }
        let q = CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
        if dx != 0 {
            let fixed = dx < 0 ? r.maxX : r.minX
            return CGRect(x: min(fixed, q.x), y: r.minY, width: abs(q.x - fixed), height: r.height)
        }
        let fixed = dy < 0 ? r.maxY : r.minY
        return CGRect(x: r.minX, y: min(fixed, q.y), width: r.width, height: abs(q.y - fixed))
    }
}
