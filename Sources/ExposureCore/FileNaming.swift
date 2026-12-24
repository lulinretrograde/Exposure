import Foundation

/// File names like `EXP-20220718-fna`: date plus an alphabetic time code that sorts correctly by name.
public enum FileNaming {
    public static let defaultTemplate = "EXP-{date}-{timecode}"
    public static let tokens = ["{date}", "{time}", "{timecode}", "{app}", "{window}", "{mode}", "{counter}", "{width}", "{height}"]

    /// Seconds of the day (0…86 399) as three base-26 letters (26³ = 17 576 → 5-second resolution).
    /// Fixed length, so lexical order equals chronological order within a day.
    public static func timecode(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.hour, .minute, .second], from: date)
        let seconds = (c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0)
        var v = seconds * 17_576 / 86_400
        var chars: [Character] = []
        for _ in 0..<3 {
            chars.append(Character(UnicodeScalar(UInt8(97 + v % 26))))
            v /= 26
        }
        return String(chars.reversed())
    }

    public struct Context: Sendable {
        public var date = Date()
        public var app = ""
        public var window = ""
        public var mode = "area"
        public var counter = 1
        public var width = 0
        public var height = 0
        public init() {}
    }

    public static func name(template: String = defaultTemplate, context: Context, calendar: Calendar = .current) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        let df = DateFormatter()
        df.locale = posix
        df.calendar = Calendar(identifier: .gregorian)
        df.timeZone = calendar.timeZone
        df.dateFormat = "yyyyMMdd"
        let tf = DateFormatter()
        tf.locale = posix
        tf.calendar = df.calendar
        tf.timeZone = calendar.timeZone
        tf.dateFormat = "HHmmss"
        var s = template
        let values: [String: String] = [
            "{date}": df.string(from: context.date),
            "{time}": tf.string(from: context.date),
            "{timecode}": timecode(context.date, calendar: calendar),
            "{app}": context.app,
            "{window}": context.window,
            "{mode}": context.mode,
            "{counter}": String(context.counter),
            "{width}": String(context.width),
            "{height}": String(context.height),
        ]
        for (k, v) in values { s = s.replacingOccurrences(of: k, with: v) }
        let illegal = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.newlines).union(.controlCharacters)
        s = s.components(separatedBy: illegal).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Exposure" : s
    }

    /// First free name in a folder: `name.png`, then `name 2.png`, `name 3.png`.
    public static func available(_ name: String, extension ext: String, exists: (String) -> Bool) -> String {
        var candidate = "\(name).\(ext)", n = 2
        while exists(candidate) { candidate = "\(name) \(n).\(ext)"; n += 1 }
        return candidate
    }
}
