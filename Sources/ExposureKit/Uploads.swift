import AppKit
import ExposureCore
import Security

enum Keychain {
    private static let service = "Exposure"

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }
}

/// Where uploads go. `custom` refers to an entry in `UploadService.uploaders`.
enum Destination: Codable, Hashable {
    case s3
    case custom(UUID)
}

struct UploadRecord: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var fileName: String
    var url: String
    var deletionURL: String?
    var destination: String
    var historyID: UUID?
}

@MainActor
final class UploadService: ObservableObject {
    static let shared = UploadService()

    @Published var uploaders: [CustomUploader] = [] { didSet { saveUploaders() } }
    @Published var destination: Destination? { didSet { saveDestination() } }
    @Published private(set) var records: [UploadRecord] = []
    @Published private(set) var inFlight = 0

    private let dir: URL
    private var uploadersURL: URL { dir.appendingPathComponent("uploaders.json") }
    private var recordsURL: URL { dir.appendingPathComponent("uploads.json") }

    enum AfterUpload: String, CaseIterable { case copyURL, openURL, notify }

    static func after(_ a: AfterUpload) -> Bool {
        let d = UserDefaults.standard
        if d.object(forKey: "afterUpload.\(a.rawValue)") == nil { return a != .openURL }
        return d.bool(forKey: "afterUpload.\(a.rawValue)")
    }

    init() {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Exposure", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: uploadersURL), let u = try? JSONDecoder().decode([CustomUploader].self, from: d) { uploaders = u }
        if let d = try? Data(contentsOf: recordsURL), let r = try? JSONDecoder().decode([UploadRecord].self, from: d) { records = r }
        if let d = UserDefaults.standard.data(forKey: "upload.destination") { destination = try? JSONDecoder().decode(Destination.self, from: d) }
    }

    private func saveUploaders() { try? JSONEncoder().encode(uploaders).write(to: uploadersURL, options: .atomic) }
    private func saveRecords() { try? JSONEncoder().encode(records).write(to: recordsURL, options: .atomic) }
    private func saveDestination() {
        if let d = destination { UserDefaults.standard.set(try? JSONEncoder().encode(d), forKey: "upload.destination") } else {
            UserDefaults.standard.removeObject(forKey: "upload.destination")
        }
    }

    var s3Secret: String {
        get { Keychain.get("s3.secret") }
        set { Keychain.set(newValue, for: "s3.secret"); objectWillChange.send() }
    }

    var isConfigured: Bool {
        switch destination {
        case .s3: let c = Prefs.s3; return !c.bucket.isEmpty && !c.accessKey.isEmpty && !s3Secret.isEmpty
        case let .custom(id): return uploaders.contains { $0.id == id }
        case nil: return false
        }
    }

    func name(of d: Destination?) -> String {
        switch d {
        case .s3: return "Amazon S3 or compatible"
        case let .custom(id): return uploaders.first { $0.id == id }?.displayName ?? "Missing uploader"
        case nil: return "None"
        }
    }

    func importSXCU(_ url: URL) throws -> CustomUploader {
        let u = try CustomUploader.load(sxcu: Data(contentsOf: url))
        uploaders.append(u)
        return u
    }

    // MARK: Upload

    func upload(_ data: Data, fileName: String, mimeType: String, historyID: UUID? = nil) async throws -> UploadRecord {
        guard let dest = destination else { throw CustomUploader.UploadError.server("Choose an upload destination in Settings first.") }
        inFlight += 1
        defer { inFlight -= 1 }
        let result: CustomUploader.Result
        switch dest {
        case .s3: result = try await uploadS3(data, fileName: fileName, mimeType: mimeType)
        case let .custom(id):
            guard let u = uploaders.first(where: { $0.id == id }) else { throw CustomUploader.UploadError.server("The selected uploader no longer exists.") }
            result = try await uploadCustom(u, data, fileName: fileName, mimeType: mimeType)
        }
        let rec = UploadRecord(fileName: fileName, url: result.url, deletionURL: result.deletionURL, destination: name(of: dest), historyID: historyID)
        records.insert(rec, at: 0)
        saveRecords()
        return rec
    }

    private func uploadCustom(_ u: CustomUploader, _ data: Data, fileName: String, mimeType: String) async throws -> CustomUploader.Result {
        var ctx = TemplateContext()
        ctx.ask = { kind, args in
            DispatchQueue.main.sync { MainActor.assumeIsolated { UploadService.prompt(kind: kind, args: args) } }
        }
        let req = try u.makeRequest(file: data, fileName: fileName, mimeType: mimeType, context: ctx)
        let (body, resp) = try await URLSession.shared.data(for: req)
        let http = resp as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (k, v) in http?.allHeaderFields ?? [:] { headers["\(k)"] = "\(v)" }
        return try u.parse(response: body, status: http?.statusCode ?? 0, headers: headers, responseURL: http?.url?.absoluteString,
                           fileName: fileName, context: ctx)
    }

    private func uploadS3(_ data: Data, fileName: String, mimeType: String) async throws -> CustomUploader.Result {
        let c = Prefs.s3
        let key = c.objectKey(for: fileName)
        guard let url = c.objectURL(key: key) else { throw CustomUploader.UploadError.invalidURL(c.endpoint) }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        SigV4.sign(&req, body: data, accessKey: c.accessKey, secretKey: s3Secret, region: c.region)
        let (body, resp) = try await URLSession.shared.upload(for: req, from: data)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let msg = String(data: body, encoding: .utf8).flatMap { UploaderTemplate.regexValue($0, pattern: "<Message>(.*?)</Message>", group: "1") }
            throw CustomUploader.UploadError.server(msg ?? "S3 answered with status \(status).")
        }
        return CustomUploader.Result(url: c.publicURL(key: key)?.absoluteString ?? url.absoluteString, thumbnailURL: nil,
                                     deletionURL: url.absoluteString)
    }

    /// Removes the file from the server when possible (S3 or a deletion URL), then from the list.
    func delete(_ r: UploadRecord) async {
        if let del = r.deletionURL, let url = URL(string: del) {
            if r.destination == name(of: .s3) {
                var req = URLRequest(url: url)
                req.httpMethod = "DELETE"
                let c = Prefs.s3
                SigV4.sign(&req, body: Data(), accessKey: c.accessKey, secretKey: s3Secret, region: c.region)
                _ = try? await URLSession.shared.data(for: req)
            } else {
                NSWorkspace.shared.open(url)
            }
        }
        records.removeAll { $0.id == r.id }
        saveRecords()
    }

    func forget(_ r: UploadRecord) {
        records.removeAll { $0.id == r.id }
        saveRecords()
    }

    private static func prompt(kind: String, args: [String]) -> String? {
        let alert = NSAlert()
        if kind == "select" {
            alert.messageText = "Choose a value"
            for a in args { alert.addButton(withTitle: a) }
            let r = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            return args.indices.contains(r) ? args[r] : nil
        }
        alert.messageText = args.first.flatMap { $0.isEmpty ? nil : $0 } ?? "Input"
        let field = NSTextField(string: args.count > 1 ? args[1] : "")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
}
