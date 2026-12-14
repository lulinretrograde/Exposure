import Foundation

public struct OKLCH: Equatable, Sendable {
    public var l: Double  // 0…1
    public var c: Double
    public var h: Double  // degrees 0…360
    /// CSS notation, e.g. `oklch(62.8% 0.258 29.2)`.
    public var css: String {
        String(format: "oklch(%.1f%% %.3f %.1f)", l * 100, c, h)
    }
}

public enum ContrastMode: String, Codable, Sendable { case wcag, apca }

public enum ColorMath {
    @inline(__always)
    public static func srgbToLinear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    public static func linearToSrgb(_ c: Double) -> Double {
        let v = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
        return min(max(v, 0), 1)
    }

    public static func linear(_ c: RGB8) -> (Double, Double, Double) {
        (srgbToLinear(Double(c.r) / 255), srgbToLinear(Double(c.g) / 255), srgbToLinear(Double(c.b) / 255))
    }

    /// WCAG relative luminance.
    public static func relativeLuminance(_ c: RGB8) -> Double {
        let (r, g, b) = linear(c)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// WCAG 2.0 contrast ratio, 1…21.
    public static func wcagContrast(_ a: RGB8, _ b: RGB8) -> Double {
        let la = relativeLuminance(a), lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// APCA lightness contrast Lc (APCA-W3 0.1.9 constants). Positive for dark text on light background.
    public static func apcaContrast(text: RGB8, background: RGB8) -> Double {
        func y(_ c: RGB8) -> Double {
            0.2126729 * pow(Double(c.r) / 255, 2.4) + 0.7151522 * pow(Double(c.g) / 255, 2.4)
                + 0.0721750 * pow(Double(c.b) / 255, 2.4)
        }
        let blkThrs = 0.022, blkClmp = 1.414
        func clampBlack(_ v: Double) -> Double { v > blkThrs ? v : v + pow(blkThrs - v, blkClmp) }
        let txt = clampBlack(y(text)), bg = clampBlack(y(background))
        guard abs(bg - txt) >= 0.0005 else { return 0 }
        let out: Double
        if bg > txt {
            let s = (pow(bg, 0.56) - pow(txt, 0.57)) * 1.14
            out = s < 0.1 ? 0 : s - 0.027
        } else {
            let s = (pow(bg, 0.65) - pow(txt, 0.62)) * 1.14
            out = s > -0.1 ? 0 : s + 0.027
        }
        return out * 100
    }

    public static func contrastLabel(text: RGB8, background: RGB8, mode: ContrastMode) -> String {
        switch mode {
        case .wcag:
            let cr = wcagContrast(text, background)
            let grade = cr >= 7 ? "AAA" : cr >= 4.5 ? "AA" : cr >= 3 ? "AA large" : "fail"
            return String(format: "%.1f:1 %@", cr, grade)
        case .apca:
            return String(format: "Lc %.0f", apcaContrast(text: text, background: background))
        }
    }

    public static func oklab(_ c: RGB8) -> (l: Double, a: Double, b: Double) {
        let (r, g, b) = linear(c)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    public static func oklch(_ c: RGB8) -> OKLCH {
        let lab = oklab(c)
        let chroma = (lab.a * lab.a + lab.b * lab.b).squareRoot()
        var h = atan2(lab.b, lab.a) * 180 / .pi
        if h < 0 { h += 360 }
        return OKLCH(l: lab.l, c: chroma, h: chroma < 1e-4 ? 0 : h)
    }

    public static func hex(_ c: RGB8) -> String { String(format: "#%02X%02X%02X", c.r, c.g, c.b) }

    public static func parseHex(_ s: String) -> RGB8? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") { t.removeFirst() }
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        return RGB8(UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF))
    }

    /// True if black text reads better than white on `background` (OKLab lightness threshold).
    public static func prefersDarkText(on background: RGB8) -> Bool { oklab(background).l > 0.62 }
}
