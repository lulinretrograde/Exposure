import Foundation

/// Luminance rows of a frame, horizontally downsampled by 4 (vertical resolution stays exact: dy must be pixel-accurate).
public struct GrayFrame: Sendable {
    public let width: Int
    public let height: Int
    public let values: [Float]       // width * height
    static let bins = 16
    let signatures: [Float]          // per-row horizontal profile, `bins` values per row

    public init(_ buf: PixelBuffer, downsample: Int = 4) {
        let w = max(1, buf.width / downsample)
        width = w
        height = buf.height
        let bins = Self.bins, srcW = buf.width, rows = buf.height
        var v = [Float](repeating: 0, count: w * rows)
        var sig = [Float](repeating: 0, count: bins * rows)
        buf.data.withUnsafeBufferPointer { px in
            v.withUnsafeMutableBufferPointer { v in
                sig.withUnsafeMutableBufferPointer { sig in
                    for y in 0..<rows {
                        for gx in 0..<w {
                            var s: Float = 0
                            for k in 0..<downsample {
                                let i = (y * srcW + min(srcW - 1, gx * downsample + k)) * 4
                                s += 0.299 * Float(px[i]) + 0.587 * Float(px[i + 1]) + 0.114 * Float(px[i + 2])
                            }
                            v[y * w + gx] = s / Float(downsample)
                        }
                        for b in 0..<bins {
                            let a = b * w / bins, e = min(max(a + 1, (b + 1) * w / bins), w)
                            var s: Float = 0
                            for x in a..<e { s += v[y * w + x] }
                            sig[y * bins + b] = s / Float(max(1, e - a))
                        }
                    }
                }
            }
        }
        values = v
        signatures = sig
    }

    @inline(__always) func rowDiff(_ y: Int, _ other: GrayFrame, _ oy: Int) -> Float {
        var s: Float = 0
        let a = y * width, b = oy * other.width
        for x in 0..<width { s += abs(values[a + x] - other.values[b + x]) }
        return s / Float(width)
    }

    @inline(__always) func sigDiff(_ y: Int, _ other: GrayFrame, _ oy: Int) -> Float {
        var s: Float = 0
        let a = y * Self.bins, b = oy * Self.bins
        for i in 0..<Self.bins { s += abs(signatures[a + i] - other.signatures[b + i]) }
        return s / Float(Self.bins)
    }

    /// Horizontal detail in row `y` (rows without detail match anything and carry no evidence).
    func rowDetail(_ y: Int) -> Float {
        var s: Float = 0
        let a = y * width
        for x in 1..<max(2, width) where x < width { s += abs(values[a + x] - values[a + x - 1]) }
        return s / Float(max(1, width - 1))
    }
}

public struct StitchOffset: Equatable, Sendable {
    /// Rows the content moved up between the frames (0 = no movement / end of page).
    public var dy: Int
    public var staticTop: Int     // sticky header rows
    public var staticBottom: Int  // sticky footer rows
    public var score: Float       // mean abs difference of the overlap, lower is better
    public var ambiguous: Bool
}

public enum Stitcher {
    static let identicalRow: Float = 0.5

    /// Finds how far the content of `next` moved up compared with `prev`:
    /// `next` row r shows what `prev` showed at row r + dy (inside the non-static content band).
    /// `expected` is the distance actually scrolled; it breaks ties for repetitive content like tables.
    public static func findOffset(prev: GrayFrame, next: GrayFrame, expected: Int? = nil,
                                  minOverlapFraction: Double = 0.12) -> StitchOffset? {
        guard prev.width == next.width, prev.height == next.height, prev.height > 8 else { return nil }
        let h = prev.height
        var top = 0
        while top < h, prev.rowDiff(top, next, top) < identicalRow { top += 1 }
        if top == h { return StitchOffset(dy: 0, staticTop: 0, staticBottom: 0, score: 0, ambiguous: false) }
        var bottom = 0
        while bottom < h - top, prev.rowDiff(h - 1 - bottom, next, h - 1 - bottom) < identicalRow { bottom += 1 }
        // A plain band at the edge looks static even when it scrolls; cap sticky zones at 30 %.
        top = min(top, Int(Double(h) * 0.3))
        bottom = min(bottom, Int(Double(h) * 0.3))

        let c0 = top, c1 = h - bottom  // content band [c0, c1)
        let band = c1 - c0
        let minOverlap = max(4, Int(Double(band) * minOverlapFraction))
        guard band > minOverlap + 1 else { return nil }

        let detail = (0..<h).map { next.rowDetail($0) }
        // Coarse pass on row signatures.
        var coarse: [(dy: Int, score: Float)] = []
        for dy in 1...(band - minOverlap) {
            var s: Float = 0, wsum: Float = 0
            let stride = max(1, (band - dy) / 160)
            var r = c0
            while r + dy < c1 {
                let w = 0.2 + min(detail[r], 8)
                s += next.sigDiff(r, prev, r + dy) * w
                wsum += w
                r += stride
            }
            coarse.append((dy, s / max(wsum, 1e-3)))
        }
        coarse.sort { $0.score < $1.score }

        // Refine the best candidates with full-row SAD.
        func sad(_ dy: Int) -> Float {
            var s: Float = 0, wsum: Float = 0
            for r in c0..<(c1 - dy) {
                let w = 0.2 + min(detail[r], 8)
                s += next.rowDiff(r, prev, r + dy) * w
                wsum += w
            }
            return s / max(wsum, 1e-3)
        }
        var refined = coarse.prefix(5).map { (dy: $0.dy, score: sad($0.dy)) }
        if let e = expected, e > 0, e <= band - minOverlap, !refined.contains(where: { $0.dy == e }) {
            refined.append((e, sad(e)))
        }
        refined.sort { $0.score < $1.score }
        guard var best = refined.first else { return nil }
        var ambiguous = false
        if refined.count > 1 {
            let second = refined[1]
            ambiguous = second.score - best.score < 0.5
            if ambiguous, let e = expected {
                let near = refined.filter { $0.score - best.score < 0.5 }.min { abs($0.dy - e) < abs($1.dy - e) }!
                best = near
            }
        }
        return StitchOffset(dy: best.dy, staticTop: top, staticBottom: bottom, score: best.score, ambiguous: ambiguous)
    }
}

/// Accumulates scroll frames into one tall image as strips (no reallocation per step).
public struct StitchAccumulator: Sendable {
    public enum Direction: Sendable { case down, up }
    public let direction: Direction
    public private(set) var strips: [PixelBuffer] = []
    public private(set) var header = PixelBuffer(width: 0, height: 0)
    public private(set) var footer = PixelBuffer(width: 0, height: 0)
    public private(set) var lastFrame: PixelBuffer?
    var staticTop = 0, staticBottom = 0
    public private(set) var height = 0
    public let maxHeight: Int

    public init(direction: Direction = .down, maxHeight: Int = 400_000) {
        self.direction = direction
        self.maxHeight = maxHeight
    }

    public var reachedLimit: Bool { height >= maxHeight }

    public mutating func start(with frame: PixelBuffer) {
        lastFrame = frame
        strips = [frame]
        height = frame.height
    }

    /// Adds `frame`, given the offset found against the previous frame.
    /// For `.up`, the offset must be computed with the roles swapped (`findOffset(prev: frame, next: previous)`).
    public mutating func append(_ frame: PixelBuffer, offset: StitchOffset) {
        guard let last = lastFrame, offset.dy > 0 else { return }
        if strips.count == 1, header.height == 0, footer.height == 0 {
            // First pair: split the first frame into sticky header, body and footer.
            staticTop = offset.staticTop
            staticBottom = offset.staticBottom
            header = last.rows(0, staticTop)
            footer = last.rows(last.height - staticBottom, last.height)
            strips = [last.rows(staticTop, last.height - staticBottom)]
        }
        let h = frame.height
        let band0 = staticTop, band1 = h - staticBottom
        let dy = min(offset.dy, band1 - band0)
        switch direction {
        case .down: strips.append(frame.rows(band1 - dy, band1))
        case .up: strips.insert(frame.rows(band0, band0 + dy), at: 0)
        }
        if direction == .down { footer = frame.rows(band1, h) } else { header = frame.rows(0, band0) }
        height += dy
        lastFrame = frame
    }

    public func assemble() -> PixelBuffer? {
        var parts: [PixelBuffer] = []
        if header.height > 0 { parts.append(header) }
        parts += strips.filter { $0.height > 0 }
        if footer.height > 0 { parts.append(footer) }
        guard var out = PixelBuffer.vstack(parts) else { return nil }
        if out.height > maxHeight { out = out.rows(0, maxHeight) }
        return out
    }
}
