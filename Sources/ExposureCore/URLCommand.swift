import Foundation

/// The `exposure://` automation API (must be enabled in Settings → Advanced).
public enum CaptureMode: String, Codable, CaseIterable, Sendable {
    case fullscreen, area, window, repeatArea = "repeat", scrolling, scrollingReverse, delayed, append, ocr
}

public enum AfterAction: String, Codable, CaseIterable, Sendable { case copy, save, edit, pin, thumbnail, upload }

public enum URLCommand: Equatable, Sendable {
    case show
    case grab(CaptureMode, delay: Int?, then: [AfterAction])
    case ocr
    case loadClipboard
    case loadFile
    case uploads
    case settings

    public static let scheme = "exposure"

    public static func parse(_ url: URL) -> URLCommand? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = (url.host ?? "").lowercased()
        let parts = url.path.split(separator: "/").map { $0.lowercased() }
        let then = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "then" })?.value?
            .split(separator: ",").compactMap { AfterAction(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? []
        switch host {
        case "show": return .show
        case "ocr": return .ocr
        case "uploads": return .uploads
        case "settings": return .settings
        case "load":
            switch parts.first {
            case "clipboard": return .loadClipboard
            case "file": return .loadFile
            default: return nil
            }
        case "grab":
            guard let first = parts.first else { return nil }
            if first.hasPrefix("delayed") {
                let n = first.split(separator: "=").dropFirst().first.flatMap { Int($0) }
                return .grab(.delayed, delay: n.map { min(max($0, 0), 3600) } ?? 3, then: then)
            }
            switch first {
            case "fullscreen": return .grab(.fullscreen, delay: nil, then: then)
            case "area": return .grab(.area, delay: nil, then: then)
            case "window": return .grab(.window, delay: nil, then: then)
            case "repeat": return .grab(.repeatArea, delay: nil, then: then)
            case "append": return .grab(.append, delay: nil, then: then)
            case "scrolling":
                return .grab(parts.dropFirst().first == "reverse" ? .scrollingReverse : .scrolling, delay: nil, then: then)
            default: return nil
            }
        default: return nil
        }
    }
}
