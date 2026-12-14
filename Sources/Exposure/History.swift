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

    func hash(into h: inout Hasher) { h.combine(id) }
}

/// Every shot is kept on disk as its document plus base pixels, so annotations stay editable when reopened.
/// Ring buffer: the oldest entries go once the count limit is reached.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    static let limit = 100

    @Published private(set) var entries: [HistoryEntry] = []
    let root: URL

    init() {
        root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Exposure/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: indexURL), let e = try? JSONDecoder().decode([HistoryEntry].self, from: d) { entries = e }
    }

    private var indexURL: URL { root.appendingPathComponent("index.json") }
    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func thumbnailURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("thumb.png") }

    private func saveIndex() { try? JSONEncoder().encode(entries).write(to: indexURL, options: .atomic) }

    /// Writes (or rewrites) the session. Cheap enough to call after every copy, save or upload.
    func store(_ s: ShotSession) {
        let id = s.document.id
        let dir = folder(id)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("overlays"), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(s.document) { try? d.write(to: dir.appendingPathComponent("document.json"), options: .atomic) }
        try? ImageUtil.pngData(s.base)?.write(to: dir.appendingPathComponent("base.png"), options: .atomic)
        for (oid, img) in s.overlays {
            let u = dir.appendingPathComponent("overlays/\(oid.uuidString).png")
            if !FileManager.default.fileExists(atPath: u.path) { try? ImageUtil.pngData(img)?.write(to: u, options: .atomic) }
        }
        if let full = Renderer.render(s) {
            let w = 320.0, scale = min(1, w / Double(full.width))
            if let t = ImageUtil.scaled(full, to: CGSize(width: Double(full.width) * scale, height: Double(full.height) * scale)) {
                try? ImageUtil.pngData(t)?.write(to: thumbnailURL(id), options: .atomic)
            }
        }
        var e = entry(id) ?? HistoryEntry(id: id, date: s.document.created, mode: s.document.mode, app: s.document.sourceApp, size: .zero)
        e.size = CGSize(width: s.base.width, height: s.base.height)
        if let i = entries.firstIndex(where: { $0.id == id }) { entries[i] = e } else { entries.insert(e, at: 0) }
        while entries.count > Self.limit, let last = entries.popLast() { try? FileManager.default.removeItem(at: folder(last.id)) }
        saveIndex()
    }

    func entry(_ id: UUID) -> HistoryEntry? { entries.first { $0.id == id } }

    func update(_ id: UUID, _ body: (inout HistoryEntry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        body(&entries[i])
        saveIndex()
    }

    func load(_ id: UUID) -> ShotSession? {
        let dir = folder(id)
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

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: folder(id))
        saveIndex()
    }

    func clear() {
        for e in entries { try? FileManager.default.removeItem(at: folder(e.id)) }
        entries.removeAll()
        saveIndex()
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
