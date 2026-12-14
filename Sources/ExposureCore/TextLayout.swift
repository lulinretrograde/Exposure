import CoreGraphics
import Foundation

/// One recognised text fragment; `box` is in image pixels, top-left origin.
public struct TextFragment: Sendable {
    public var text: String
    public var box: CGRect
    public init(text: String, box: CGRect) { self.text = text; self.box = box }
}

/// Turns OCR fragments into text with lines, indentation and paragraphs preserved.
public enum TextLayout {
    public static func compose(_ fragments: [TextFragment]) -> String {
        let frags = fragments.filter { !$0.text.isEmpty }
        guard !frags.isEmpty else { return "" }

        // 1. Group into lines: sorted by vertical centre, boxes whose heights overlap form one line.
        var lines: [[TextFragment]] = []
        for f in frags.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let last = lines.last, let ref = last.first {
                let overlap = min(ref.box.maxY, f.box.maxY) - max(ref.box.minY, f.box.minY)
                if overlap > 0.5 * min(ref.box.height, f.box.height) {
                    lines[lines.count - 1].append(f)
                    continue
                }
            }
            lines.append([f])
        }
        lines = lines.map { $0.sorted { $0.box.minX < $1.box.minX } }

        // Average character width across everything.
        let totalChars = frags.reduce(0) { $0 + $1.text.count }
        let charWidth = max(1, frags.reduce(0) { $0 + $1.box.width } / CGFloat(max(1, totalChars)))
        let left = frags.map(\.box.minX).min() ?? 0

        // Median line pitch for paragraph detection.
        let tops = lines.map { $0.map(\.box.minY).min() ?? 0 }
        let pitches = zip(tops.dropFirst(), tops).map { $0 - $1 }.sorted()
        let medianPitch = pitches.isEmpty ? 0 : pitches[(pitches.count - 1) / 2]

        var out: [String] = []
        for (i, line) in lines.enumerated() {
            if i > 0, medianPitch > 0, tops[i] - tops[i - 1] > medianPitch * 1.6 { out.append("") }
            var s = String(repeating: " ", count: max(0, Int(((line[0].box.minX - left) / charWidth).rounded())))
            for (j, f) in line.enumerated() {
                if j > 0 {
                    let gap = f.box.minX - line[j - 1].box.maxX
                    s += String(repeating: " ", count: max(1, Int((gap / charWidth).rounded())))
                }
                s += f.text
            }
            out.append(s)
        }
        return out.joined(separator: "\n")
    }

    /// Joins lines within paragraphs (blank lines separate paragraphs) and repairs hyphenation.
    public static func removeLineBreaks(_ text: String) -> String {
        let paragraphs = text.components(separatedBy: "\n").split(whereSeparator: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
        return paragraphs.map { lines in
            var s = ""
            for raw in lines {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if s.isEmpty { s = line; continue }
                if s.hasSuffix("-"), let f = line.first, f.isLowercase {
                    s.removeLast(); s += line
                } else {
                    s += " " + line
                }
            }
            return s
        }.joined(separator: "\n\n")
    }
}
