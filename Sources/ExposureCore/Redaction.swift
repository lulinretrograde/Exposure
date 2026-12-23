import Foundation

/// Deterministic RNG (SplitMix64) so hand-drawn shapes and pixelation noise are reproducible.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in [-1, 1].
    public mutating func signedUnit() -> Double { Double(next() >> 11) / Double(1 << 53) * 2 - 1 }
}

/// Destructive hide operations: they change the base pixels so nothing can be recovered from the file.
public enum Redaction {
    /// Block size used when the user does not pick one: at least 8 px, about a sixth of the height.
    public static func defaultBlockSize(for rect: IntRect) -> Int { max(8, min(rect.height, rect.width) / 6) }

    /// Pixelates `rect`. Noise is mixed into each block so the mosaic cannot be brute-forced back to text.
    public static func pixelate(_ buf: inout PixelBuffer, _ rect: IntRect, block: Int? = nil, seed: UInt64 = 0x5EED) {
        let r = rect.clamped(width: buf.width, height: buf.height)
        guard !r.isEmpty else { return }
        let b = max(2, block ?? defaultBlockSize(for: r))
        var rng = SeededRandom(seed: seed)
        var y = r.minY
        while y < r.maxY {
            var x = r.minX
            let bh = min(b, r.maxY - y)
            while x < r.maxX {
                let bw = min(b, r.maxX - x)
                let cell = IntRect(x: x, y: y, width: bw, height: bh)
                if let avg = ImageAnalysis.averageColor(buf, cell) {
                    func jitter(_ v: UInt8) -> UInt8 { UInt8(clamping: Int(v) + Int(rng.signedUnit() * 10)) }
                    buf.fillRect(cell, with: RGB8(jitter(avg.r), jitter(avg.g), jitter(avg.b)))
                }
                x += b
            }
            y += b
        }
    }

    /// Removes the content of `rect` by filling it from its surroundings:
    /// uniform border → flat fill; smooth gradient → linear interpolation; otherwise onion-peel inpainting.
    public static func erase(_ buf: inout PixelBuffer, _ rect: IntRect, tolerance: Int = 6) {
        let r = rect.clamped(width: buf.width, height: buf.height)
        guard !r.isEmpty else { return }
        let ring = borderRing(buf, r)
        guard !ring.isEmpty else { return }

        if let first = ring.first, ring.allSatisfy({ $0.matches(first, tolerance: tolerance) }) {
            buf.fillRect(r, with: mode(ring))
            return
        }

        let hasLeft = r.minX > 0, hasRight = r.maxX < buf.width
        let hasTop = r.minY > 0, hasBottom = r.maxY < buf.height

        // Error of each interpolation direction, measured on the other pair of borders.
        func lerp(_ a: RGB8, _ b: RGB8, _ t: Double) -> RGB8 {
            RGB8(UInt8((Double(a.r) * (1 - t) + Double(b.r) * t).rounded()),
                 UInt8((Double(a.g) * (1 - t) + Double(b.g) * t).rounded()),
                 UInt8((Double(a.b) * (1 - t) + Double(b.b) * t).rounded()))
        }
        func horizontalError() -> Int? {
            guard hasLeft, hasRight, hasTop || hasBottom else { return nil }
            var err = 0
            for y in [r.minY - 1, r.maxY].filter({ $0 >= 0 && $0 < buf.height }) {
                let a = buf.pixel(r.minX - 1, y), b = buf.pixel(r.maxX, y)
                for x in r.minX..<r.maxX {
                    err = max(err, lerp(a, b, Double(x - r.minX + 1) / Double(r.width + 1)).distance(to: buf.pixel(x, y)))
                }
            }
            return err
        }
        func verticalError() -> Int? {
            guard hasTop, hasBottom, hasLeft || hasRight else { return nil }
            var err = 0
            for x in [r.minX - 1, r.maxX].filter({ $0 >= 0 && $0 < buf.width }) {
                let a = buf.pixel(x, r.minY - 1), b = buf.pixel(x, r.maxY)
                for y in r.minY..<r.maxY {
                    err = max(err, lerp(a, b, Double(y - r.minY + 1) / Double(r.height + 1)).distance(to: buf.pixel(x, y)))
                }
            }
            return err
        }
        let he = horizontalError(), ve = verticalError()
        let smooth = 3 * tolerance
        if let he, he <= smooth, he <= (ve ?? .max) {
            for y in r.minY..<r.maxY {
                let a = buf.pixel(r.minX - 1, y), b = buf.pixel(r.maxX, y)
                for x in r.minX..<r.maxX { buf.setPixel(x, y, lerp(a, b, Double(x - r.minX + 1) / Double(r.width + 1))) }
            }
            return
        }
        if let ve, ve <= smooth {
            for x in r.minX..<r.maxX {
                let a = buf.pixel(x, r.minY - 1), b = buf.pixel(x, r.maxY)
                for y in r.minY..<r.maxY { buf.setPixel(x, y, lerp(a, b, Double(y - r.minY + 1) / Double(r.height + 1))) }
            }
            return
        }
        inpaint(&buf, r)
    }

    /// Fills `rect` with the most frequent colour of its 3-px surrounding (used for "erase text only").
    public static func fillWithSurrounding(_ buf: inout PixelBuffer, _ rect: IntRect) {
        let r = rect.clamped(width: buf.width, height: buf.height)
        guard !r.isEmpty else { return }
        var ring: [RGB8] = []
        let outer = r.insetBy(-3).clamped(width: buf.width, height: buf.height)
        for y in outer.minY..<outer.maxY {
            for x in outer.minX..<outer.maxX where !(x >= r.minX && x < r.maxX && y >= r.minY && y < r.maxY) {
                ring.append(buf.pixel(x, y))
            }
        }
        guard !ring.isEmpty else { return }
        buf.fillRect(r, with: mode(ring))
    }

    /// Telea-like onion peel: each unknown pixel becomes the mean of its known 8-neighbours, outside in.
    static func inpaint(_ buf: inout PixelBuffer, _ r: IntRect) {
        let w = buf.width, h = buf.height
        var known = [Bool](repeating: true, count: w * h)
        for y in r.minY..<r.maxY { for x in r.minX..<r.maxX { known[y * w + x] = false } }
        // Every pixel may enter the frontier once. Without this mark, neighbours queue each other over and
        // over and the frontier grows exponentially until the app hangs.
        var queued = [Bool](repeating: false, count: w * h)
        var frontier: [(Int, Int)] = []

        func neighbours(_ x: Int, _ y: Int, _ body: (Int, Int, Int) -> Void) {
            for ny in max(0, y - 1)...min(h - 1, y + 1) {
                for nx in max(0, x - 1)...min(w - 1, x + 1) where nx != x || ny != y { body(nx, ny, ny * w + nx) }
            }
        }
        for y in r.minY..<r.maxY {
            for x in r.minX..<r.maxX {
                var touches = false
                neighbours(x, y) { _, _, i in if known[i] { touches = true } }
                if touches { frontier.append((x, y)); queued[y * w + x] = true }
            }
        }
        while !frontier.isEmpty {
            // Colours of one ring are all computed before any is written, so the order inside a ring does not matter.
            var fills: [(Int, Int, RGB8)] = []
            fills.reserveCapacity(frontier.count)
            for (x, y) in frontier {
                var sr = 0, sg = 0, sb = 0, n = 0
                neighbours(x, y) { nx, ny, i in
                    guard known[i] else { return }
                    let c = buf.pixel(nx, ny)
                    sr += Int(c.r); sg += Int(c.g); sb += Int(c.b); n += 1
                }
                if n > 0 { fills.append((x, y, RGB8(UInt8(sr / n), UInt8(sg / n), UInt8(sb / n)))) }
            }
            for (x, y, c) in fills { buf.setPixel(x, y, c); known[y * w + x] = true }
            frontier.removeAll(keepingCapacity: true)
            for (x, y, _) in fills {
                neighbours(x, y) { nx, ny, i in
                    if !known[i], !queued[i] { queued[i] = true; frontier.append((nx, ny)) }
                }
            }
        }
    }

    static func borderRing(_ buf: PixelBuffer, _ r: IntRect) -> [RGB8] {
        var out: [RGB8] = []
        for x in (r.minX - 1)...r.maxX {
            if buf.contains(x, r.minY - 1) { out.append(buf.pixel(x, r.minY - 1)) }
            if buf.contains(x, r.maxY) { out.append(buf.pixel(x, r.maxY)) }
        }
        for y in r.minY..<r.maxY {
            if buf.contains(r.minX - 1, y) { out.append(buf.pixel(r.minX - 1, y)) }
            if buf.contains(r.maxX, y) { out.append(buf.pixel(r.maxX, y)) }
        }
        return out
    }

    static func mode(_ colors: [RGB8]) -> RGB8 {
        var counts: [RGB8: Int] = [:]
        for c in colors { counts[c, default: 0] += 1 }
        return counts.max(by: { $0.value < $1.value })!.key
    }
}
