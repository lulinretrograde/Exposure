import AppKit
import ExposureCore

/// Reads the text in captures for the history search. On this Mac only, one image at a time, and only
/// while nobody is using the computer. Once every entry was read there is no timer left running.
@MainActor
final class HistoryTextIndexer {
    static let shared = HistoryTextIndexer()
    private var timer: Timer?
    private var working = false
    private static let quietSeconds = 5.0

    /// Call when there may be something new to read. Cheap when there is not.
    func wake() {
        guard timer == nil, !working, Prefs.historyText, nextEntry() != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.quietSeconds, repeats: false) { _ in
            MainActor.assumeIsolated { HistoryTextIndexer.shared.tick() }
        }
        timer?.tolerance = 2
    }

    /// Switched off in Settings: also forget what was read.
    func forget() {
        timer?.invalidate()
        timer = nil
        HistoryStore.shared.forgetText()
    }

    private func nextEntry() -> UUID? { HistoryStore.shared.entries.first { $0.text == nil }?.id }

    private func tick() {
        timer = nil
        guard Prefs.historyText, let id = nextEntry() else { return }
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        guard idle >= Self.quietSeconds, !ProcessInfo.processInfo.isLowPowerModeEnabled else { wake(); return }
        working = true
        let store = HistoryStore.shared, revision = store.revision(id)
        let session = store.load(id)
        Task {
            var text = ""
            if let image = session?.base {
                switch await TextRecognition.recognize(image, qos: .background) {
                case let .qr(s), let .text(s): text = String(s.prefix(20_000))
                case .nothing: break
                }
            }
            // The image may have been redacted while it was being read.
            if Prefs.historyText, store.revision(id) == revision { store.update(id) { $0.text = text } }
            working = false
            wake()
        }
    }
}
