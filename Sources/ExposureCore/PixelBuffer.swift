import CoreGraphics
import Foundation

/// An 8-bit RGB colour (alpha is ignored by the analysis code: screenshots are opaque).
public struct RGB8: Hashable, Codable, Sendable {
    public var r: UInt8, g: UInt8, b: UInt8
    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) { self.r = r; self.g = g; self.b = b }

    /// Largest per-channel difference.
    @inline(__always)
    public func distance(to o: RGB8) -> Int {
        max(abs(Int(r) - Int(o.r)), abs(Int(g) - Int(o.g)), abs(Int(b) - Int(o.b)))
    }

    @inline(__always)
    public func matches(_ o: RGB8, tolerance: Int) -> Bool { distance(to: o) <= tolerance }

    var packed: UInt32 { UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b) }
}

/// Integer rectangle in image pixels, top-left origin (rows grow downwards).
public struct IntRect: Hashable, Codable, Sendable {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public init(_ r: CGRect) {
        let s = r.standardized
        let x0 = Int(s.minX.rounded()), y0 = Int(s.minY.rounded())
        self.init(x: x0, y: y0, width: Int(s.maxX.rounded()) - x0, height: Int(s.maxY.rounded()) - y0)
    }
    public var minX: Int { x }
    public var minY: Int { y }
    public var maxX: Int { x + width }   // exclusive
    public var maxY: Int { y + height }  // exclusive
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    public func clamped(width w: Int, height h: Int) -> IntRect {
        let x0 = min(max(x, 0), w), y0 = min(max(y, 0), h)
        let x1 = min(max(maxX, 0), w), y1 = min(max(maxY, 0), h)
        return IntRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
    public func insetBy(_ d: Int) -> IntRect {
        IntRect(x: x + d, y: y + d, width: width - 2 * d, height: height - 2 * d)
    }
}

/// RGBA8 bitmap (premultiplied-last) used by every pixel algorithm in the core.
public struct PixelBuffer: Sendable {
    public let width: Int
    public let height: Int
    public var data: [UInt8]

    public init(width: Int, height: Int, fill: RGB8 = RGB8(255, 255, 255)) {
        self.width = width
        self.height = height
        data = [UInt8](repeating: 255, count: width * height * 4)
        if fill != RGB8(255, 255, 255) { fillRect(IntRect(x: 0, y: 0, width: width, height: height), with: fill) }
    }

    private init(width: Int, height: Int, data: [UInt8]) {
        self.width = width
        self.height = height
        self.data = data
    }

    /// Draws `image` into an RGBA8 buffer in `colorSpace` (defaults to the image's own RGB space, so the
    /// pipette reports the captured values, e.g. Display P3, rather than converted ones).
    public init?(cgImage: CGImage, colorSpace: CGColorSpace? = nil) {
        let space = colorSpace
            ?? (cgImage.colorSpace?.model == .rgb ? cgImage.colorSpace : nil)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        width = cgImage.width
        height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: cgImage.width, height: cgImage.height,
                                      bitsPerComponent: 8, bytesPerRow: cgImage.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            return true
        }
        guard ok else { return nil }
        data = bytes
    }

    public func makeImage(colorSpace: CGColorSpace? = nil) -> CGImage? {
        let space = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    @inline(__always)
    public func pixel(_ x: Int, _ y: Int) -> RGB8 {
        let i = (y * width + x) * 4
        return RGB8(data[i], data[i + 1], data[i + 2])
    }

    @inline(__always)
    public mutating func setPixel(_ x: Int, _ y: Int, _ c: RGB8) {
        let i = (y * width + x) * 4
        data[i] = c.r; data[i + 1] = c.g; data[i + 2] = c.b; data[i + 3] = 255
    }

    public func contains(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height }

    public mutating func fillRect(_ rect: IntRect, with c: RGB8) {
        let r = rect.clamped(width: width, height: height)
        guard !r.isEmpty else { return }
        let w = width
        data.withUnsafeMutableBufferPointer { px in
            for y in r.minY..<r.maxY {
                var i = (y * w + r.minX) * 4
                for _ in 0..<r.width {
                    px[i] = c.r; px[i + 1] = c.g; px[i + 2] = c.b; px[i + 3] = 255
                    i += 4
                }
            }
        }
    }

    /// Copies rows `[from, to)` into a new buffer.
    public func rows(_ from: Int, _ to: Int) -> PixelBuffer {
        let a = max(0, from), b = min(height, to)
        guard b > a else { return PixelBuffer(width: width, height: 0, data: []) }
        return PixelBuffer(width: width, height: b - a, data: Array(data[(a * width * 4)..<(b * width * 4)]))
    }

    public func cropped(_ rect: IntRect) -> PixelBuffer {
        let r = rect.clamped(width: width, height: height)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(r.width * r.height * 4)
        for y in r.minY..<r.maxY {
            let src = (y * width + r.minX) * 4
            bytes.append(contentsOf: data[src..<(src + r.width * 4)])
        }
        return PixelBuffer(width: r.width, height: r.height, data: bytes)
    }

    /// Stacks buffers of equal width vertically.
    public static func vstack(_ parts: [PixelBuffer]) -> PixelBuffer? {
        guard let w = parts.first?.width, parts.allSatisfy({ $0.width == w }) else { return nil }
        let height = parts.reduce(0) { $0 + $1.height }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(w * height * 4)
        for p in parts { bytes.append(contentsOf: p.data) }
        return PixelBuffer(width: w, height: height, data: bytes)
    }
}
