import Foundation

enum AppFolders {
    /// History, uploaders and upload records. Development bundles set `ExposureDataFolder` in Info.plist, and
    /// a bare executable (`swift run`, `cargo run`) has no app ID, so neither touches the real history.
    /// The self test points this at a throwaway folder before anything reads it.
    static var override: URL?

    static let support: URL = {
        if let override { return override }
        let name = Bundle.main.object(forInfoDictionaryKey: "ExposureDataFolder") as? String
            ?? (Bundle.main.bundleIdentifier == nil ? "Exposure Development" : "Exposure")
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}
