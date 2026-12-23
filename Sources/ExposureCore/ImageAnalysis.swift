import Foundation

public enum Edge: CaseIterable, Sendable { case top, bottom, left, right }
public enum Axis: Sendable { case vertical, horizontal }

/// Selection snapping, object picking, ruler and pipette. All coordinates are image pixels, top-left origin.
public enum ImageAnalysis {
    public static let defaultTolerance = 6

    // MARK: Auto-adjust (A)

    /// Snaps every edge of `rect` to content. The background is the dominant colour of the selection's
    /// 1-px border, fixed for the whole operation: edges lying on background shrink inwards onto the
    /// content; edges that cut through content grow outwards until they reach a background line.
    public static func autoAdjust(_ buf: PixelBuffer, _ rect: IntRect, tolerance: Int = defaultTolerance) -> IntRect {
        var r = rect.clamped(width: buf.width, height: buf.height)
        guard r.width > 1, r.height > 1, !isUniform(buf, r, tolerance: tolerance),
              let bg = borderBackground(buf, r) else { return r }
        for _ in 0..<4 {
            let before = r
            for e in Edge.allCases { r = adjustEdge(buf, r, edge: e, tolerance: tolerance, background: bg) }
            if r == before { break }
        }
        return r
    }

    /// Adjusts one edge only (click on a single marquee edge).
    public static func adjustEdge(_ buf: PixelBuffer, _ rect: IntRect, edge: Edge, tolerance: Int = defaultTolerance,
                                  background: RGB8? = nil) -> IntRect {
        var r = rect.clamped(width: buf.width, height: buf.height)
        guard r.width > 0, r.height > 0, let bg = background ?? borderBackground(buf, r) else { return r }

        func isBackground(_ pos: Int) -> Bool { lineMatches(buf, line: pos, edge: edge, span: r, color: bg, tolerance: tolerance) }

        let edgeLine: Int
        switch edge {
        case .top: edgeLine = r.minY
        case .bottom: edgeLine = r.maxY - 1
        case .left: edgeLine = r.minX
        case .right: edgeLine = r.maxX - 1
        }
        let inward = (edge == .top || edge == .left) ? 1 : -1

        if isBackground(edgeLine) {
            // Shrink: walk inwards while lines stay background.
            var p = edgeLine
            let limit = (edge == .top || edge == .bottom) ? r.height : r.width
            var steps = 0
            while steps < limit - 1, isBackground(p + inward) { p += inward; steps += 1 }
            if steps == limit - 1 { return r }  // all background
            set(&r, edge: edge, line: p + inward)
        } else {
            // Grow: walk outwards until a background line (or the image border).
            var p = edgeLine - inward
            let maxPos = (edge == .top || edge == .bottom) ? buf.height : buf.width
            while p >= 0, p < maxPos, !isBackground(p) { p -= inward }
            set(&r, edge: edge, line: min(max(p + inward, 0), maxPos - 1))
        }
        return r
    }

    /// Most frequent colour on the 1-px border of `r`.
    static func borderBackground(_ buf: PixelBuffer, _ r: IntRect) -> RGB8? {
        guard !r.isEmpty else { return nil }
        var counts: [RGB8: Int] = [:]
        for x in r.minX..<r.maxX { counts[buf.pixel(x, r.minY), default: 0] += 1; counts[buf.pixel(x, r.maxY - 1), default: 0] += 1 }
        for y in r.minY..<r.maxY { counts[buf.pixel(r.minX, y), default: 0] += 1; counts[buf.pixel(r.maxX - 1, y), default: 0] += 1 }
        return counts.max(by: { $0.value < $1.value })?.key
    }

    /// True if every pixel of row/column `pos` inside `span` matches `color`.
    static func lineMatches(_ buf: PixelBuffer, line pos: Int, edge: Edge, span: IntRect, color: RGB8, tolerance: Int) -> Bool {
        if edge == .top || edge == .bottom {
            guard pos >= 0, pos < buf.height else { return false }
            for x in span.minX..<span.maxX where !buf.pixel(x, pos).matches(color, tolerance: tolerance) { return false }
        } else {
            guard pos >= 0, pos < buf.width else { return false }
            for y in span.minY..<span.maxY where !buf.pixel(pos, y).matches(color, tolerance: tolerance) { return false }
        }
        return true
    }

    /// Sets the first (top/left) or last (bottom/right) content line of `r`.
    private static func set(_ r: inout IntRect, edge: Edge, line: Int) {
        switch edge {
        case .top: r = IntRect(x: r.x, y: line, width: r.width, height: r.maxY - line)
        case .bottom: r.height = line - r.y + 1
        case .left: r = IntRect(x: line, y: r.y, width: r.maxX - line, height: r.height)
        case .right: r.width = line - r.x + 1
        }
    }

    public static func isUniform(_ buf: PixelBuffer, _ r: IntRect, tolerance: Int) -> Bool {
        let rr = r.clamped(width: buf.width, height: buf.height)
        guard !rr.isEmpty else { return true }
        let first = buf.pixel(rr.minX, rr.minY)
        for y in rr.minY..<rr.maxY { for x in rr.minX..<rr.maxX where !buf.pixel(x, y).matches(first, tolerance: tolerance) { return false } }
        return true
    }

    /// Grows `rect` by `padding` on all sides, clamped to the image.
    public static func pad(_ rect: IntRect, by padding: Int, width: Int, height: Int) -> IntRect {
        rect.insetBy(-padding).clamped(width: width, height: height)
    }

    /// "Smart select": snaps to content, then gives all four sides the same margin (the largest of
    /// the original margins), so the subject sits centred.
    public static func balanced(_ buf: PixelBuffer, _ rect: IntRect, tolerance: Int = defaultTolerance) -> IntRect {
        let r = rect.clamped(width: buf.width, height: buf.height)
        let content = autoAdjust(buf, r, tolerance: tolerance)
        let margin = max(content.minX - r.minX, content.minY - r.minY, r.maxX - content.maxX, r.maxY - content.maxY, 0)
        return pad(content, by: margin, width: buf.width, height: buf.height)
    }

    // MARK: Object pick (Cmd+click)

    /// Flood-fills from `(x, y)` across similar colours and returns the bounding box of the region.
    /// Works on horizontal runs: a pixel-by-pixel stack needs hundreds of megabytes on a 5K screen.
    public static func objectBounds(_ buf: PixelBuffer, x: Int, y: Int, tolerance: Int = defaultTolerance) -> IntRect? {
        guard buf.contains(x, y) else { return nil }
        let seed = buf.pixel(x, y)
        let w = buf.width, h = buf.height
        var minX = x, maxX = x, minY = y, maxY = y
        var visited = [Bool](repeating: false, count: w * h)
        buf.data.withUnsafeBufferPointer { px in
            visited.withUnsafeMutableBufferPointer { seen in
                func open(_ i: Int) -> Bool {
                    !seen[i] && RGB8(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]).matches(seed, tolerance: tolerance)
                }
                var stack = [(x, y)]
                while let (sx, sy) = stack.popLast() {
                    let row = sy * w
                    guard open(row + sx) else { continue }
                    var a = sx, b = sx
                    while a > 0, open(row + a - 1) { a -= 1 }
                    while b < w - 1, open(row + b + 1) { b += 1 }
                    for i in a...b { seen[row + i] = true }
                    minX = min(minX, a); maxX = max(maxX, b); minY = min(minY, sy); maxY = max(maxY, sy)
                    for ny in [sy - 1, sy + 1] where ny >= 0 && ny < h {
                        var inRun = false
                        for i in a...b {
                            let o = open(ny * w + i)
                            if o, !inRun { stack.append((i, ny)) }
                            inRun = o
                        }
                    }
                }
            }
        }
        return IntRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    // MARK: Ruler (1 / 2)

    public struct Measurement: Equatable, Sendable {
        public var start: Int  // first pixel inside the span
        public var end: Int    // exclusive
        public var length: Int { end - start }
        public init(start: Int, end: Int) { self.start = start; self.end = end }
    }

    /// Measures from the cursor to the nearest colour edge in both directions along `axis`.
    /// `outer` keeps walking past the first edge to the next one (outer dimension).
    public static func measure(_ buf: PixelBuffer, x: Int, y: Int, axis: Axis, threshold: Int, outer: Bool = false) -> Measurement? {
        guard buf.contains(x, y) else { return nil }
        let len = axis == .vertical ? buf.height : buf.width
        let pos = axis == .vertical ? y : x
        func px(_ p: Int) -> RGB8 { axis == .vertical ? buf.pixel(x, p) : buf.pixel(p, y) }

        func walk(from p0: Int, dir: Int) -> Int {
            // Returns the last position still matching the colour at p0.
            let base = px(p0)
            var p = p0
            while p + dir >= 0, p + dir < len, px(p + dir).matches(base, tolerance: threshold) { p += dir }
            return p
        }
        var lo = walk(from: pos, dir: -1)
        var hi = walk(from: pos, dir: 1)
        if outer {
            if lo > 0 { lo = walk(from: lo - 1, dir: -1) }
            if hi < len - 1 { hi = walk(from: hi + 1, dir: 1) }
        }
        return Measurement(start: lo, end: hi + 1)
    }

    // MARK: Pipette

    /// The darkest pixel in a (2r+1)² window: the text colour under antialiased glyphs.
    public static func darkestNear(_ buf: PixelBuffer, x: Int, y: Int, radius: Int = 4) -> RGB8? {
        guard buf.contains(x, y) else { return nil }
        var best = buf.pixel(x, y), bestL = ColorMath.relativeLuminance(best)
        for yy in max(0, y - radius)...min(buf.height - 1, y + radius) {
            for xx in max(0, x - radius)...min(buf.width - 1, x + radius) {
                let c = buf.pixel(xx, yy), l = ColorMath.relativeLuminance(c)
                if l < bestL { best = c; bestL = l }
            }
        }
        return best
    }

    /// Shared, because pixelating averages thousands of small cells.
    private static let linearLUT: [Double] = (0..<256).map { ColorMath.srgbToLinear(Double($0) / 255) }

    /// Average colour of `rect`, averaged in linear light.
    public static func averageColor(_ buf: PixelBuffer, _ rect: IntRect) -> RGB8? {
        let r = rect.clamped(width: buf.width, height: buf.height)
        guard !r.isEmpty else { return nil }
        var sr = 0.0, sg = 0.0, sb = 0.0
        buf.data.withUnsafeBufferPointer { px in
            linearLUT.withUnsafeBufferPointer { lut in
                for y in r.minY..<r.maxY {
                    var i = (y * buf.width + r.minX) * 4
                    for _ in 0..<r.width {
                        sr += lut[Int(px[i])]; sg += lut[Int(px[i + 1])]; sb += lut[Int(px[i + 2])]
                        i += 4
                    }
                }
            }
        }
        let n = Double(r.width * r.height)
        func back(_ v: Double) -> UInt8 { UInt8((ColorMath.linearToSrgb(v / n) * 255).rounded()) }
        return RGB8(back(sr), back(sg), back(sb))
    }

    /// Most frequent colour in `rect` (sampled for large rects).
    public static func dominantColor(_ buf: PixelBuffer, _ rect: IntRect) -> RGB8? {
        let r = rect.clamped(width: buf.width, height: buf.height)
        guard !r.isEmpty else { return nil }
        let step = max(1, Int((Double(r.width * r.height) / 250_000).squareRoot()))
        var counts: [UInt32: Int] = [:]
        for y in stride(from: r.minY, to: r.maxY, by: step) {
            for x in stride(from: r.minX, to: r.maxX, by: step) { counts[buf.pixel(x, y).packed, default: 0] += 1 }
        }
        guard let top = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        return RGB8(UInt8(top >> 16 & 0xFF), UInt8(top >> 8 & 0xFF), UInt8(top & 0xFF))
    }

    /// Text/background pair used for the contrast readout over the marquee: background = dominant colour,
    /// text = the colour that differs most from it in luminance.
    public static func contrastPair(_ buf: PixelBuffer, _ rect: IntRect) -> (text: RGB8, background: RGB8)? {
        let r = rect.clamped(width: buf.width, height: buf.height)
        guard let bg = dominantColor(buf, r) else { return nil }
        let bgL = ColorMath.relativeLuminance(bg)
        let step = max(1, Int((Double(r.width * r.height) / 250_000).squareRoot()))
        var best = bg, bestD = 0.0
        for y in stride(from: r.minY, to: r.maxY, by: step) {
            for x in stride(from: r.minX, to: r.maxX, by: step) {
                let c = buf.pixel(x, y), d = abs(ColorMath.relativeLuminance(c) - bgL)
                if d > bestD { best = c; bestD = d }
            }
        }
        return bestD == 0 ? nil : (best, bg)
    }
}
