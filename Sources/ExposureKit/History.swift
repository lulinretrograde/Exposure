import AppKit
import ExposureCore

struct HistoryEntry: Codable, Identifiable, Hashable {
    var id: UUID
    var date: Date
    var mode: String
    var app: String
    var size: CGSize
    var savedPath: String?
    var uploadURL: String?
    /// Text recognised in the image, for search. Nil until it was read; empty when there is none.
    var text: String?

    func hash(into h: inout Hasher) { h.combine(id) }

    /// Every word has to appear somewhere; empty filters match everything.
    func matches(search: String, app wantedApp: String = "", mode wantedMode: String = "") -> Bool {
        guard wantedApp.isEmpty || app == wantedApp, wantedMode.isEmpty || mode == wantedMode else { return false }
        let words = search.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack = [app, mode, uploadURL ?? "", savedPath ?? "", text ?? ""].joined(separator: "\n")
        return words.allSatisfy { haystack.localizedStandardContains($0) }
    }

    static func modeTitle(_ mode: String) -> String {
        switch mode {
        case "area": "Area"; case "window": "Window"; case "fullscreen": "Fullscreen"; case "scrolling": "Scrolling"
        case "delayed": "Delayed"; case "clipboard": "Clipboard"; case "file": "File"
        default: mode.capitalized
        }
    }
}

/// Every shot is kept on disk as its document plus base pixels, so annotations stay editable when reopened.
/// Ring buffer: the oldest entries go once the count limit is reached.
///
/// `entries` changes at once on the main thread. Encoding and file access happen in order on `queue`;
/// a session that is still being written is served from `pending`, so nobody ever waits for the disk.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore(root: AppFolders.support.appendingPathComponent("History", isDirectory: true))

    @Published private(set) var entries: [HistoryEntry] = []
    /// Goes up when an entry's thumbnail file was replaced.
    @Published private(set) var thumbnailVersions: [UUID: Int] = [:]
    @Published private(set) var diskUsage: Int64 = 0
    let root: URL

    private let queue = DispatchQueue(label: "Exposure.history", qos: .utility)
    private var pending: [UUID: (session: ShotSession, ticket: Int)] = [:]
    private var ticket = 0
    /// Which base pixels are already on disk, so storing again after a copy or save does not encode them again.
    private var writtenBase: [UUID: UUID] = [:]
    private var revisions: [UUID: Int] = [:]
    private var reportedFailure = false

    init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        entries = Self.readIndex(root: root)
    }

    private nonisolated static func indexURL(_ root: URL) -> URL { root.appendingPathComponent("index.json") }
    private nonisolated static func thumb(_ dir: URL) -> URL { dir.appendingPathComponent("thumb.png") }
    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func thumbnailURL(_ id: UUID) -> URL { Self.thumb(folder(id)) }

    // MARK: Index

    /// A damaged index must not look like an empty history: the next save would make that permanent.
    /// The bad file is kept and the list is rebuilt from the capture folders.
    private static func readIndex(root: URL) -> [HistoryEntry] {
        let url = indexURL(root)
        let data = try? Data(contentsOf: url)
        if let data, let e = try? JSONDecoder().decode([HistoryEntry].self, from: data) { return e }
        if data != nil {
            let stamp = Int(Date().timeIntervalSince1970)
            try? FileManager.default.moveItem(at: url, to: root.appendingPathComponent("index-unreadable-\(stamp).json"))
        }
        let rebuilt = rebuildIndex(root: root)
        if !rebuilt.isEmpty { try? JSONEncoder().encode(rebuilt).write(to: url, options: .atomic) }
        return rebuilt
    }

    private static func rebuildIndex(root: URL) -> [HistoryEntry] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir -> HistoryEntry? in
            guard let id = UUID(uuidString: dir.lastPathComponent),
                  let d = try? Data(contentsOf: dir.appendingPathComponent("document.json")),
                  let doc = try? JSONDecoder().decode(ShotDocument.self, from: d), doc.id == id,
                  FileManager.default.fileExists(atPath: dir.appendingPathComponent("base.png").path) else { return nil }
            return HistoryEntry(id: id, date: doc.created, mode: doc.mode, app: doc.sourceApp, size: doc.imageSize)
        }.sorted { $0.date > $1.date }
    }

    private func saveIndex() {
        let snapshot = entries, url = Self.indexURL(root)
        queue.async { [weak self] in
            do { try JSONEncoder().encode(snapshot).write(to: url, options: .atomic) } catch {
                DispatchQueue.main.async { self?.report(error) }
            }
        }
    }

    // MARK: Writing

    /// Records the session as it is now and writes it in the background.
    func store(_ s: ShotSession) {
        let id = s.document.id, dir = folder(id)
        let snap = s.snapshot()
        let writeBase = writtenBase[id] != s.baseID
        writtenBase[id] = s.baseID
        if writeBase { revisions[id, default: 0] += 1 }
        ticket += 1
        let mine = ticket
        pending[id] = (snap, mine)

        var e = entry(id) ?? HistoryEntry(id: id, date: s.document.created, mode: s.document.mode, app: s.document.sourceApp, size: .zero)
        e.size = CGSize(width: s.base.width, height: s.base.height)
        // The old text may contain something that has just been redacted.
        if writeBase { e.text = nil }
        if let i = entries.firstIndex(where: { $0.id == id }) { entries[i] = e } else { entries.insert(e, at: 0) }

        queue.async { [weak self] in
            var failure: Error?
            do { try Self.write(snap, to: dir, base: writeBase) } catch { failure = error }
            DispatchQueue.main.async {
                guard let self else { return }
                if self.pending[id]?.ticket == mine { self.pending[id] = nil }
                self.thumbnailVersions[id, default: 0] += 1
                if let failure { self.writtenBase[id] = nil; self.report(failure) }
            }
        }
        trim()
        saveIndex()
    }

    /// Changes whenever the pixels of an entry do.
    func revision(_ id: UUID) -> Int { revisions[id, default: 0] }

    func forgetText() {
        for i in entries.indices { entries[i].text = nil }
        saveIndex()
    }

    private nonisolated static func write(_ s: ShotSession, to dir: URL, base: Bool) throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("overlays"), withIntermediateDirectories: true)
        // Pixels before the document: a crash in between leaves the older, matching pair or a complete new one.
        if base || !FileManager.default.fileExists(atPath: dir.appendingPathComponent("base.png").path) {
            guard let png = ImageUtil.pngData(s.base) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: dir.appendingPathComponent("base.png"), options: .atomic)
        }
        for (oid, img) in s.overlays {
            let u = dir.appendingPathComponent("overlays/\(oid.uuidString).png")
            if !FileManager.default.fileExists(atPath: u.path) { try ImageUtil.pngData(img)?.write(to: u, options: .atomic) }
        }
        try JSONEncoder().encode(s.document).write(to: dir.appendingPathComponent("document.json"), options: .atomic)
        if let full = Renderer.render(s) {
            let scale = min(1, 480 / Double(max(full.width, 1)))
            let size = CGSize(width: max(1, Double(full.width) * scale), height: max(1, Double(full.height) * scale))
            if let t = ImageUtil.scaled(full, to: size) { try ImageUtil.pngData(t)?.write(to: thumb(dir), options: .atomic) }
        }
    }

    /// One message per launch is enough: a full disk fails on every capture.
    private func report(_ error: Error) {
        guard !reportedFailure else { return }
        reportedFailure = true
        Toast.show("History could not be saved", detail: error.localizedDescription)
    }

    /// Calls `done` on the main thread once everything queued so far is on disk.
    func whenIdle(_ done: @escaping () -> Void) { queue.async { DispatchQueue.main.async(execute: done) } }

    // MARK: Entries

    func entry(_ id: UUID) -> HistoryEntry? { entries.first { $0.id == id } }

    func update(_ id: UUID, _ body: (inout HistoryEntry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        body(&entries[i])
        saveIndex()
    }

    func load(_ id: UUID) -> ShotSession? {
        if let p = pending[id] { return p.session.snapshot() }
        guard let s = Self.read(folder(id)) else { return nil }
        writtenBase[id] = s.baseID
        return s
    }

    nonisolated static func read(_ dir: URL) -> ShotSession? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("document.json")),
              let doc = try? JSONDecoder().decode(ShotDocument.self, from: d),
              let img = NSImage(contentsOf: dir.appendingPathComponent("base.png")).flatMap(ImageUtil.cgImage(from:)) else { return nil }
        var overlays: [UUID: CGImage] = [:]
        for a in doc.annotations {
            if case let .overlay(oid, _, _) = a.kind,
               let o = NSImage(contentsOf: dir.appendingPathComponent("overlays/\(oid.uuidString).png")).flatMap(ImageUtil.cgImage(from:)) {
                overlays[oid] = o
            }
        }
        return ShotSession(document: doc, base: img, overlays: overlays)
    }

    func remove(_ id: UUID) { remove([id]) }

    func remove(_ ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
        ids.forEach(deleteFiles)
        saveIndex()
    }

    func clear() { remove(Set(entries.map(\.id))) }

    /// Drops the oldest entries over the limit chosen in Settings.
    func trim() {
        let limit = max(1, Prefs.historyLimit)
        guard entries.count > limit else { return }
        let extra = entries[limit...].map(\.id)
        entries.removeLast(entries.count - limit)
        extra.forEach(deleteFiles)
        saveIndex()
    }

    private func deleteFiles(_ id: UUID) {
        pending[id] = nil
        writtenBase[id] = nil
        thumbnailVersions[id] = nil
        revisions[id, default: 0] += 1
        let dir = folder(id)
        queue.async { try? FileManager.default.removeItem(at: dir) }
    }

    func measureDiskUsage() {
        let root = root
        queue.async { [weak self] in
            let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
            var total: Int64 = 0
            for case let u as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) ?? .init() {
                total += Int64((try? u.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
            }
            DispatchQueue.main.async { self?.diskUsage = total }
        }
    }

    /// Steps through history from the newest entry: -1 = previous (older), +1 = next (newer).
    func step(_ dir: Int, from current: UUID?) -> ShotSession? {
        guard !entries.isEmpty else { return nil }
        let i = current.flatMap { id in entries.firstIndex { $0.id == id } }
        let next: Int
        if let i { next = i - dir } else { next = dir < 0 ? 0 : entries.count - 1 }
        guard entries.indices.contains(next) else { return nil }
        return load(entries[next].id)
    }
}
