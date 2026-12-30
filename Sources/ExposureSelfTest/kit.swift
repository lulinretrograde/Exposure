import AppKit
import Carbon.HIToolbox
import Network
import ExposureCore
@testable import ExposureKit

/// Checks for the app library. They run on the main thread with throwaway folders and never touch real data.
@MainActor
enum KitChecks {
    static func expectEqual<T: Equatable>(_ a: T, _ b: T) throws { try expect(a == b, "\(a) is not \(b)") }

    static func tempFolder() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("ExposureSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func session(_ w: Int = 60, _ h: Int = 40, _ c: RGB8 = RGB8(200, 30, 30)) -> ShotSession {
        ShotSession(image: PixelBuffer(width: w, height: h, fill: c).makeImage()!, scale: 1)
    }

    /// Lets queued main-thread work run until `done` or five seconds have passed.
    static func wait(_ done: () -> Bool) throws {
        let end = Date().addingTimeInterval(5)
        while !done() {
            try expect(Date() < end, "timed out")
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    /// Runs async work to its end from this synchronous test.
    static func wait<T>(_ work: @escaping @MainActor () async -> T?) throws -> T? {
        var out: T?, finished = false
        Task { @MainActor in out = await work(); finished = true }
        try wait { finished }
        return out
    }

    static func flush(_ h: HistoryStore) throws {
        var idle = false
        h.whenIdle { idle = true }
        try wait { idle }
    }

    static func shots(_ dir: URL) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let h = HistoryStore.shared
        for (i, app) in ["Safari", "Mail", "Xcode", "Safari", "Notes"].enumerated() {
            let s = session(640, 400 + i * 40, RGB8(UInt8(60 + i * 40), 120, UInt8(220 - i * 40)))
            s.document.sourceApp = app
            h.store(s)
        }
        try? flush(h)
        HistoryWindow.show()
        SettingsWindow.show(tab: .advanced)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        for w in NSApp.windows where w.isVisible {
            guard let v = w.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(w.title).png"))
            w.orderOut(nil)
        }
        h.clear()
    }

    static func run() {
        AppFolders.override = tempFolder()
        defer { try? FileManager.default.removeItem(at: AppFolders.support) }
        Prefs.registerDefaults()
        check("history: a stored session loads before and after it is written") {
            let root = tempFolder()
            defer { try? FileManager.default.removeItem(at: root) }
            let h = HistoryStore(root: root), s = session()
            h.store(s)
            try expect(h.load(s.document.id)?.base === s.base, "not served from memory")
            try flush(h)
            let back = HistoryStore(root: root).load(s.document.id)
            try expect(back?.base.width == 60 && back?.pixels.pixel(5, 5) == RGB8(200, 30, 30))
            try expect(FileManager.default.fileExists(atPath: h.thumbnailURL(s.document.id).path), "no thumbnail")
        }
        check("history: redacted pixels replace the old ones on disk") {
            let root = tempFolder()
            defer { try? FileManager.default.removeItem(at: root) }
            let h = HistoryStore(root: root), s = session()
            h.store(s)
            h.update(s.document.id) { $0.text = "secret" }
            s.edit { $0.applyPixels { $0.fillRect(IntRect(x: 0, y: 0, width: 60, height: 40), with: RGB8(1, 2, 3)) } }
            h.store(s)
            try expect(h.entry(s.document.id)?.text == nil, "recognised text survived")
            try flush(h)
            try expect(HistoryStore(root: root).load(s.document.id)?.pixels.pixel(5, 5) == RGB8(1, 2, 3))
        }
        check("history: a damaged index is kept and rebuilt") {
            let root = tempFolder()
            defer { try? FileManager.default.removeItem(at: root) }
            let h = HistoryStore(root: root)
            let made = (0..<3).map { _ in session() }
            made.forEach(h.store)
            try flush(h)
            try Data("{ broken".utf8).write(to: root.appendingPathComponent("index.json"))
            let again = HistoryStore(root: root)
            try expect(Set(again.entries.map(\.id)) == Set(made.map(\.document.id)), "\(again.entries.count) entries")
            let kept = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("index-unreadable") }
            try expect(kept.count == 1, "damaged file is gone")
        }
        check("history: removing beats a write that is still queued") {
            let root = tempFolder()
            defer { try? FileManager.default.removeItem(at: root) }
            let h = HistoryStore(root: root), s = session()
            h.store(s)
            h.remove(s.document.id)
            try flush(h)
            try expect(h.load(s.document.id) == nil && !FileManager.default.fileExists(atPath: h.folder(s.document.id).path))
            h.store(s)
            try flush(h)
            try expect(HistoryStore(root: root).load(s.document.id) != nil, "storing again lost the pixels")
        }
        check("saving: formats, collisions and one counter number per file") {
            let dir = tempFolder(), d = UserDefaults.standard
            defer {
                try? FileManager.default.removeItem(at: dir)
                for k in [Prefs.Key.fileTemplate, Prefs.Key.saveFormat, Prefs.Key.counter] { d.removeObject(forKey: k) }
            }
            d.set("shot", forKey: Prefs.Key.fileTemplate)
            var names: [String] = []
            for f in [SaveFormat.png, .png, .jpeg, .heic] {
                d.set(f.rawValue, forKey: Prefs.Key.saveFormat)
                names.append(try wait { await Output.save(session(), to: dir)?.lastPathComponent } ?? "nothing")
            }
            try expect(names == ["shot.png", "shot 2.png", "shot.jpg", "shot.heic"], "\(names)")
            for n in names { try expect(NSImage(contentsOf: dir.appendingPathComponent(n))?.size.width == 60, "\(n) is not readable") }
            d.set("{counter}", forKey: Prefs.Key.fileTemplate)
            d.set("png", forKey: Prefs.Key.saveFormat)
            d.set(7, forKey: Prefs.Key.counter)
            try Data().write(to: dir.appendingPathComponent("7.png"))
            _ = try wait { await Output.save(session(), to: dir) }
            try expect(d.integer(forKey: Prefs.Key.counter) == 8, "used \(d.integer(forKey: Prefs.Key.counter) - 7) numbers")
        }
        check("uploads: a prompt while building the request does not lock up") {
            let server = try LocalServer { _ in (200, "{\"link\":\"https://example.com/a.png\"}") }
            defer { server.stop() }
            let svc = UploadService.shared
            var u = CustomUploader(name: "Local", requestURL: "http://127.0.0.1:\(server.port)/up", fileFormName: "file")
            u.arguments = ["title": "{inputbox:Title|none}"]
            u.url = "{json:link}"
            svc.uploaders = [u]
            svc.destination = .custom(u.id)
            defer { svc.destination = nil }
            UploadService.ask = { _, _ in "typed" }
            var last = 0.0
            let rec = try wait { try? await svc.upload(Data(count: 300_000), fileName: "a.png", mimeType: "image/png") { last = $0 } }
            try expect(rec?.url == "https://example.com/a.png", "\(String(describing: rec))")
            try wait { last == 1 }
            try expect(server.lastRequest.contains("typed"), "the answer was not sent")
        }
        check("uploads: a refused S3 delete keeps the record") {
            var status = 403
            let server = try LocalServer { _ in (status, "") }
            defer { server.stop(); Prefs.d.removeObject(forKey: Prefs.Key.s3) }
            var c = S3Config()
            c.accessKey = "a"; c.bucket = "b"
            Prefs.s3 = c
            let svc = UploadService.shared
            let r = UploadRecord(fileName: "a.png", url: "x", deletionURL: "http://127.0.0.1:\(server.port)/b/a.png", destination: svc.name(of: .s3))
            svc.add(r)
            _ = try wait { await svc.delete(r) as Void? }
            try expect(svc.records.contains(r), "record lost although the file is still there")
            status = 204
            _ = try wait { await svc.delete(r) as Void? }
            try expect(!svc.records.contains(r), "record kept")
        }
        check("selector: the picture is upright and only the selection is undimmed") {
            var b = PixelBuffer(width: 400, height: 300, fill: RGB8(200, 200, 200))
            b.fillRect(IntRect(x: 0, y: 0, width: 400, height: 60), with: RGB8(250, 0, 0))
            let v = SelectorArt(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.contentView = v
            v.setImage(b.makeImage())
            var st = SelectorArt.State()
            st.imageFrame = v.bounds
            st.hole = CGRect(x: 200, y: 150, width: 100, height: 80)
            st.label = "100 × 80"
            st.loupe = (b, 30, 200, NSPoint(x: 30, y: 200))
            v.show(st)
            v.layoutSubtreeIfNeeded()
            let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            w.displayIfNeeded()
            CATransaction.flush()
            // A flipped view renders upside down into a y-up bitmap.
            ctx.translateBy(x: 0, y: 300)
            ctx.scaleBy(x: 1, y: -1)
            v.layer!.render(in: ctx)
            let img = ctx.makeImage()!
            if let p = ProcessInfo.processInfo.environment["SELECTOR_PNG"] { try ImageUtil.pngData(img)!.write(to: URL(fileURLWithPath: p)) }
            let px = PixelBuffer(cgImage: img)!
            try expect(px.pixel(350, 20).r > 150 && px.pixel(350, 20).g < 20, "top is \(px.pixel(350, 20))")
            try expect(px.pixel(250, 190) == RGB8(200, 200, 200), "selection is \(px.pixel(250, 190))")
            try expect(px.pixel(350, 280).r < 160, "outside is \(px.pixel(350, 280))")
        }
        check("history: search needs every word, filters combine") {
            var e = HistoryEntry(id: UUID(), date: Date(), mode: "area", app: "Safari", size: .zero)
            e.text = "Invoice 2026\nTotal 48 EUR"
            try expect(e.matches(search: ""))
            try expect(e.matches(search: "invoice safari"))
            try expect(!e.matches(search: "invoice paid"))
            try expect(e.matches(search: "total", app: "Safari", mode: "area"))
            try expect(!e.matches(search: "total", app: "Mail"))
        }
        check("history: the limit drops the oldest captures and their files") {
            let root = tempFolder()
            defer { try? FileManager.default.removeItem(at: root); Prefs.d.removeObject(forKey: Prefs.Key.historyLimit) }
            Prefs.d.set(2, forKey: Prefs.Key.historyLimit)
            let h = HistoryStore(root: root), made = (0..<4).map { _ in session() }
            made.forEach(h.store)
            try flush(h)
            try expect(h.entries.map(\.id) == [made[3].document.id, made[2].document.id])
            let dirs = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { UUID(uuidString: $0) != nil }
            try expect(dirs.count == 2, "\(dirs.count) folders left")
        }
        check("history: click, Command-click and Shift-click select like Finder") {
            let m = HistoryModel(), ids = (0..<5).map { _ in UUID() }
            m.click(ids[1], in: ids, modifiers: [])
            m.click(ids[3], in: ids, modifiers: .shift)
            try expect(m.picked == Set(ids[1...3]))
            m.click(ids[2], in: ids, modifiers: .command)
            try expect(m.picked == [ids[1], ids[3]])
        }
        // Not a check by itself: EXPOSURE_UI_SHOTS=<folder> writes pictures of the windows to look at.
        if let dir = ProcessInfo.processInfo.environment["EXPOSURE_UI_SHOTS"] { shots(URL(fileURLWithPath: dir)) }
        check("front end: every capture row has a chord Coffee can read") {
            let cs = UInt32(cmdKey | shiftKey)
            try expectEqual(Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: cs).chord, "shift-cmd-2")
            try expectEqual(Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)).chord, "ctrl-alt-space")
            try expectEqual(Shortcut(keyCode: UInt32(kVK_F5), modifiers: 0).chord, "f5")
            try expectEqual(Shortcut(keyCode: UInt32(kVK_F13), modifiers: 0).chord, "")
        }
        check("front end: settings arrive whole and changes are stored") {
            @MainActor func values() throws -> [String: Any] {
                let text = FrontEndCalls.run("settings", "") ?? ""
                return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
            }
            let before = Prefs.d.object(forKey: Prefs.Key.saveFormat), limit = Prefs.d.object(forKey: Prefs.Key.historyLimit)
            defer { Prefs.d.set(before, forKey: Prefs.Key.saveFormat); Prefs.d.set(limit, forKey: Prefs.Key.historyLimit) }
            _ = FrontEndCalls.run("set", #"{"key":"save.format","value":"heic"}"#)
            _ = FrontEndCalls.run("set", #"{"key":"history.limit","value":250.0}"#)
            _ = FrontEndCalls.run("set", #"{"key":"not.a.setting","value":1}"#)
            let v = try values()
            try expectEqual(v["save.format"] as? String, "heic")
            try expect((v["example"] as? String)?.hasSuffix(".heic") == true, "the example follows the format")
            try expectEqual(Prefs.historyLimit, 250)
            try expect(Prefs.d.object(forKey: "not.a.setting") == nil, "unknown keys are not written")
        }
        check("front end: the history list filters and names a replaced thumbnail anew") {
            let h = HistoryStore.shared
            h.clear()
            defer { h.clear() }
            let s = session()
            s.document.sourceApp = "Safari"
            h.store(s)
            try flush(h)
            @MainActor func entries(_ q: String) throws -> [[String: Any]] {
                let o = try JSONSerialization.jsonObject(with: Data((FrontEndCalls.run("history", q) ?? "").utf8)) as? [String: Any]
                return o?["entries"] as? [[String: Any]] ?? []
            }
            let first = try entries("{}").first?["thumb"] as? String ?? ""
            try expect(FileManager.default.fileExists(atPath: first), "the thumbnail exists")
            try expectEqual(try entries(#"{"app":"Mail"}"#).count, 0)
            s.edit { $0.applyPixels { Redaction.pixelate(&$0, IntRect(x: 0, y: 0, width: 20, height: 20)) } }
            h.store(s)
            try flush(h)
            let second = try entries(#"{"search":"safari"}"#).first?["thumb"] as? String ?? ""
            try expect(second != first && FileManager.default.fileExists(atPath: second), "another path to the same file")
        }
        check("undo: raster steps are capped by memory, drawing steps by count") {
            let s = session()
            for i in 0..<300 { s.edit { $0.document.sourceWindow = "\(i)" } }
            try expect(s.undoCount == ShotSession.maxUndoSteps, "\(s.undoCount)")
            for _ in 0..<50 { s.checkpoint(); s.document.sourceWindow += "x" }
            try expect(s.undoCount == ShotSession.maxUndoSteps, "drags are not capped")
            let big = session(6000, 6000)
            for _ in 0..<12 { big.edit { $0.applyPixels { $0.setPixel(0, 0, RGB8(0, 0, 0)) } } }
            try expect(big.undoCount < 9 && big.undoCount > 3, "\(big.undoCount) copies kept")
        }
        check("undo: a click that changes nothing keeps redo") {
            let s = session()
            s.edit { $0.document.sourceWindow = "a" }
            s.undo()
            s.checkpoint()
            s.discardCheckpointIfUnchanged()
            try expect(s.canRedo && !s.canUndo)
        }
    }
}

/// Just enough HTTP on 127.0.0.1 to answer one upload at a time.
final class LocalServer {
    private let listener: NWListener
    private(set) var lastRequest = ""
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(_ answer: @escaping (String) -> (Int, String)) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] c in
            c.start(queue: .global())
            self?.read(c, Data(), answer)
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success else { throw Failure(description: "server did not start") }
    }

    func stop() { listener.cancel() }

    private func read(_ c: NWConnection, _ sofar: Data, _ answer: @escaping (String) -> (Int, String)) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, end, error in
            let data = sofar + (d ?? Data()), text = String(decoding: data, as: UTF8.self)
            let head = text.components(separatedBy: "\r\n\r\n")[0]
            let length = head.lowercased().components(separatedBy: "content-length: ").dropFirst().first.flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            let headBytes = data.range(of: Data("\r\n\r\n".utf8))?.upperBound
            guard let headBytes, data.count - headBytes >= length else {
                if !end, error == nil { self?.read(c, data, answer) }
                return
            }
            let (status, body) = answer(text)
            let reply = "HTTP/1.1 \(status) X\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            DispatchQueue.main.async { self?.lastRequest = text }
            c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }
}
