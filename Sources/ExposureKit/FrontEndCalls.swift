import AppKit
import ExposureCore
import ServiceManagement
import UniformTypeIdentifiers

/// The capture shown in the other front end's thumbnail.
@MainActor
enum ThumbnailLink {
    private(set) static var session: ShotSession?
    private static var monitors: [Any] = []
    private static var file: URL?

    static func show(_ s: ShotSession) {
        dismiss()
        guard let image = Renderer.export(s) else { return }
        let fit = min(220 / CGFloat(image.width), 160 / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
        // Twice the points for Retina; a full size file would take longer to encode than the capture itself.
        let w = max(1, Int(size.width * 2)), h = max(1, Int(size.height * 2))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Exposure thumbnail \(UUID().uuidString).png")
        guard let small = ctx.makeImage(), let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(out, small, nil)
        guard CGImageDestinationFinalize(out) else { return }
        session = s
        file = url
        monitors = ThumbnailPanel.closeMonitors { dismiss() }
        FrontEnd.shared?.send("thumbnail", json: ["path": url.path, "w": size.width, "h": size.height])
    }

    static func dismiss() {
        guard session != nil else { return }
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        session = nil
        if let f = file { try? FileManager.default.removeItem(at: f) }
        file = nil
        FrontEnd.shared?.send("thumbnail-hide")
    }
}

/// Everything another front end can ask for by name. Answers are JSON unless noted.
@MainActor
enum FrontEndCalls {
    static func run(_ name: String, _ arg: String) -> String? {
        let ids = arg.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        let editor = EditorWindowController.shared, history = HistoryStore.shared, uploads = UploadService.shared
        func sessions() -> [ShotSession] { ids.compactMap(history.load) }
        func records() -> [UploadRecord] { uploads.records.filter { ids.contains($0.id) } }

        switch name {
        case "perform": if let a = HotkeyAction(rawValue: arg) { CaptureCoordinator.shared.perform(a) }
        case "open-file": CaptureCoordinator.shared.open(file: URL(fileURLWithPath: arg))
        case "open-url": if let u = URL(string: arg) { AppActions.open(u) }
        case "started":
            Signposts.launched()
            Permissions.askAtLaunch()
        case "palette": return json(RGBAColor.palette.map(EditorWindowController.hex))
        case "quit": AppActions.whenReadyToQuit { FrontEnd.shared?.send("quit-ready") }
        case "window-opened": Activation.windowOpened()
        case "window-closed": Activation.windowClosed()
        case "about": NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        case "reveal": NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: arg)])
        case "screen": return json(screen())
        case "menu": return json(menu())
        case "choose-destination": uploads.destination = destination(arg)

        case "editor-shown": editor.windowShown()
        case "editor-hide": editor.hideAdopted()
        case "reopen": editor.reopen()
        case "tool":
            if let t = Tool(rawValue: arg) { editor.canvas.selectedID = nil; editor.canvas.tool = t }
        case "color": editor.setColor(hex: arg)
        case "width": if let w = Double(arg) { editor.setWidth(w) }
        case "fill": if let f = FillMode(rawValue: arg) { editor.canvas.applyStyle(fill: f) }
        case "dashed": editor.toggleDashed(nil)
        case "hand": editor.toggleHandDrawn(nil)
        case "command": if let c = commands[arg] { c(editor) }

        case "toast-action": Toast.runAction()
        case "thumbnail":
            if let s = ThumbnailLink.session { ThumbnailPanel.run(arg, on: s) { ThumbnailLink.dismiss() } }
        case "thumbnail-drag": if let s = ThumbnailLink.session { drag([s]) }

        case "history": return json(historyList(arg))
        case "history-open": if let s = sessions().first { editor.open(s) }
        case "history-copy": if let s = sessions().first { Output.copyWithToast(s) }
        case "history-pin": sessions().forEach { PinWindow.show($0) }
        case "history-upload": sessions().forEach { Output.upload($0) }
        case "history-remove": history.remove(Set(ids))
        case "history-drag": drag(sessions())
        case "history-copy-text":
            if let t = history.entries.first(where: { ids.contains($0.id) })?.text { copy(t, "Text copied") }
        case "history-clear": history.clear(); history.measureDiskUsage()

        case "uploads": return json(uploadList(arg))
        case "uploads-copy": copy(records().map(\.url).joined(separator: "\n"), "Link copied")
        case "uploads-open": for r in records() { if let u = URL(string: r.url) { NSWorkspace.shared.open(u) } }
        case "uploads-delete": let r = records(); Task { for r in r { await uploads.delete(r) } }
        case "uploads-forget": records().forEach(uploads.forget)
        case "copy-link": copy(arg, "Link copied")

        case "settings": return json(SettingsLink.values())
        case "set": SettingsLink.set(arg)
        case "measure": history.measureDiskUsage()
        case "secret": return uploads.s3Secret  // plain text
        case "choose-folder": SettingsLink.chooseFolder()
        case "keyboard-settings": NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
        case "uploader-add": SettingsLink.addUploader(arg)
        case "uploader-edit": if let u = uploads.uploaders.first(where: { ids.contains($0.id) }) { UploaderEditorWindow.show(u) }
        case "uploader-export": if let u = uploads.uploaders.first(where: { ids.contains($0.id) }) { DestinationActions.export(u) }
        case "uploader-remove": for u in uploads.uploaders where ids.contains(u.id) { DestinationActions.remove(u) }
        case "uploader-import": DestinationActions.importFiles()
        default: NSLog("Exposure: unknown call \(name)")
        }
        return nil
    }

    private static let commands: [String: (EditorWindowController) -> Void] = [
        "ocr": { $0.ocr(nil) }, "pin": { $0.pin(nil) }, "upload": { $0.upload(nil) }, "copy": { $0.copyImage(nil) }, "save": { $0.save(nil) },
        "share": { $0.share(nil) }, "background": { $0.showBackdrop(nil) }, "resize": { $0.resizeImage(nil) }, "contrast": { $0.toggleContrast() },
    ]

    static func json(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    private static func copy(_ s: String, _ title: String) {
        Output.copyString(s)
        Toast.show(title, detail: String(s.prefix(160)))
    }

    static var credits: NSAttributedString {
        let s = NSMutableAttributedString(string: "Made with Coffee", attributes: [.link: URL(string: "https://instant.coffee")!, .font: NSFont.systemFont(ofSize: 11)])
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
        return s
    }

    /// The usable part of the screen under the pointer, measured from the top left of the main screen.
    private static func screen() -> [String: Any] {
        let f = CaptureService.screenUnderCursor().visibleFrame
        let top = NSScreen.screens.first?.frame.maxY ?? f.maxY
        return ["x": f.minX, "y": top - f.maxY, "w": f.width, "h": f.height]
    }

    // MARK: Menu bar item

    static func destination(_ id: String) -> Destination? {
        id == "s3" ? .s3 : UUID(uuidString: id).map { .custom($0) }
    }

    static func destinations() -> [[String: Any]] {
        let svc = UploadService.shared
        func row(_ id: String, _ title: String, _ d: Destination?) -> [String: Any] { ["id": id, "title": title, "on": svc.destination == d] }
        return [row("", "None", nil), row("s3", svc.name(of: .s3), .s3)] + svc.uploaders.map { row($0.id.uuidString, $0.displayName, .custom($0.id)) }
    }

    private static func menu() -> [String: Any] {
        ["hidden": Prefs.hideMenuIcon, "destinations": destinations(),
         "rows": AppActions.captureRows.map { r -> [String: Any] in
             guard let r else { return [:] }
             return ["title": r.title, "id": r.action.rawValue, "chord": r.action.shortcut?.chord ?? ""]
         }]
    }

    // MARK: Lists

    private static func historyList(_ arg: String) -> [String: Any] {
        let q = (try? JSONSerialization.jsonObject(with: Data(arg.utf8))) as? [String: String] ?? [:]
        let store = HistoryStore.shared
        let shown = store.entries.filter { $0.matches(search: q["search"] ?? "", app: q["app"] ?? "", mode: q["mode"] ?? "") }
        return [
            "total": store.entries.count,
            "apps": Set(store.entries.map(\.app)).subtracting([""]).sorted(),
            "modes": Set(store.entries.map(\.mode)).sorted().map { [$0, HistoryEntry.modeTitle($0)] },
            "entries": shown.map { e -> [String: Any] in
                // Image caches go by path. An extra "./" names the same file anew after it was replaced.
                let again = String(repeating: "./", count: store.thumbnailVersions[e.id] ?? 0)
                return [
                    "id": e.id.uuidString, "title": e.app.isEmpty ? HistoryEntry.modeTitle(e.mode) : e.app,
                    "detail": "\(e.date.formatted(date: .abbreviated, time: .shortened))  \(Int(e.size.width)) × \(Int(e.size.height))",
                    "thumb": store.folder(e.id).path + "/" + again + "thumb.png", "link": e.uploadURL ?? "", "hasText": !(e.text ?? "").isEmpty,
                    "saved": e.savedPath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil } ?? "",
                ]
            },
        ]
    }

    private static func uploadList(_ search: String) -> [[String: Any]] {
        UploadService.shared.records
            .filter { search.isEmpty || "\($0.fileName) \($0.url)".localizedCaseInsensitiveContains(search) }
            .map { ["id": $0.id.uuidString, "name": $0.fileName, "url": $0.url, "destination": $0.destination,
                    "date": $0.date.formatted(date: .abbreviated, time: .shortened), "deletable": $0.deletionURL != nil] }
    }

    // MARK: Dragging out

    private final class DragSource: NSObject, NSDraggingSource {
        func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
    }
    private static let dragSource = DragSource()

    /// Has to be called while the mouse event that starts the drag is being handled.
    private static func drag(_ sessions: [ShotSession]) {
        guard let event = NSApp.currentEvent, let view = event.window?.contentView else { return }
        let at = view.convert(event.locationInWindow, from: nil)
        let items = sessions.enumerated().compactMap { i, s -> NSDraggingItem? in
            guard let url = Output.temporaryFile(s) else { return nil }
            let k = min(1, 120 / CGFloat(max(s.base.width, s.base.height)))
            let size = NSSize(width: CGFloat(s.base.width) * k, height: CGFloat(s.base.height) * k)
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(NSRect(x: at.x - size.width / 2 + CGFloat(i * 6), y: at.y - size.height / 2, width: size.width, height: size.height),
                                  contents: NSImage(cgImage: s.base, size: size))
            return item
        }
        if !items.isEmpty { view.beginDraggingSession(with: items, event: event, source: dragSource) }
    }
}

/// Preferences for a front end that has no UserDefaults of its own.
@MainActor
enum SettingsLink {
    private static let plain = [
        Prefs.Key.afterEditor, Prefs.Key.afterThumbnail, Prefs.Key.afterCopy, Prefs.Key.afterSave, "after.upload", Prefs.Key.thumbnailClose,
        Prefs.Key.windowBackground, Prefs.Key.windowSolidColor, Prefs.Key.legacyArea, Prefs.Key.adjustArea, Prefs.Key.defaultZoom,
        Prefs.Key.hideMenuIcon, Prefs.Key.saveFormat, Prefs.Key.downscaleRetina, Prefs.Key.fileTemplate, "afterUpload.copyURL",
        "afterUpload.openURL", "afterUpload.notify", Prefs.Key.scrollMode, Prefs.Key.scrollSpeed, Prefs.Key.scrollMaxHeight,
        Prefs.Key.scrollReverse, Prefs.Key.urlAPI, Prefs.Key.escAction, Prefs.Key.ocrRemoveBreaks, Prefs.Key.historyLimit, Prefs.Key.historyText,
    ]
    /// The upload tasks have defaults that only the settings views know.
    private static let onUnlessSet: Set = ["afterUpload.copyURL", "afterUpload.notify"]

    static func values() -> [String: Any] {
        var v: [String: Any] = [:]
        for k in plain { v[k] = Prefs.d.object(forKey: k) ?? onUnlessSet.contains(k) }
        let s3 = Prefs.s3, history = HistoryStore.shared
        v["s3"] = ["endpoint": s3.endpoint, "region": s3.region, "bucket": s3.bucket, "accessKey": s3.accessKey, "pathPrefix": s3.pathPrefix,
                   "publicBaseURL": s3.publicBaseURL, "pathStyle": s3.pathStyle] as [String: Any]
        v["login"] = SMAppService.mainApp.status == .enabled
        v["folder"] = ((Prefs.saveFolder?.path ?? "Not chosen") as NSString).abbreviatingWithTildeInPath
        v["example"] = SavingModel.example(template: Prefs.fileTemplate, format: Prefs.saveFormat)
        v["tokens"] = FileNaming.tokens
        v["destinations"] = FrontEndCalls.destinations()
        v["uploaders"] = UploadService.shared.uploaders.map { ["id": $0.id.uuidString, "title": $0.displayName, "url": $0.requestURL] }
        v["presets"] = CustomUploader.presets.map(\.displayName)
        v["hotkeys"] = HotkeyAction.allCases.map { [$0.rawValue, $0.title] }
        v["stored"] = "\(history.entries.count) captures, \(ByteCountFormatter.string(fromByteCount: history.diskUsage, countStyle: .file))"
        v["options"] = [
            Prefs.Key.thumbnailClose: ThumbnailClose.allCases.map { [$0.rawValue, $0.title] },
            Prefs.Key.windowBackground: WindowBackground.allCases.map { [$0.rawValue, $0.title] },
            Prefs.Key.defaultZoom: DefaultZoom.allCases.map { [$0.rawValue, $0.title] },
            Prefs.Key.saveFormat: SaveFormat.allCases.map { [$0.rawValue, $0.title] },
            Prefs.Key.escAction: EscAction.allCases.map { [$0.rawValue, $0.title] },
            Prefs.Key.scrollMode: [[ScrollMode.automatic.rawValue, "Automatic"], [ScrollMode.manual.rawValue, "Manual, I scroll myself"]],
        ]
        return v
    }

    /// `{"key": ..., "value": ...}`
    static func set(_ arg: String) {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(arg.utf8))) as? [String: Any], let key = o["key"] as? String, let value = o["value"] else { return }
        if key == "login" {
            GeneralModel.shared.loginItem = value as? Bool ?? false
        } else if key == "secret" {
            UploadService.shared.s3Secret = value as? String ?? ""
        } else if key == "destination" {
            UploadService.shared.destination = FrontEndCalls.destination(value as? String ?? "")
        } else if key.hasPrefix("s3.") {
            var c = Prefs.s3
            let text = value as? String ?? ""
            switch key.dropFirst(3) {
            case "endpoint": c.endpoint = text
            case "region": c.region = text
            case "bucket": c.bucket = text
            case "accessKey": c.accessKey = text
            case "pathPrefix": c.pathPrefix = text
            case "publicBaseURL": c.publicBaseURL = text
            case "pathStyle": c.pathStyle = value as? Bool ?? false
            default: return
            }
            Prefs.s3 = c
        } else if plain.contains(key) {
            // Whole numbers stay whole, whichever way the other side writes them.
            if key == Prefs.Key.historyLimit || key == Prefs.Key.scrollMaxHeight { Prefs.d.set((value as? NSNumber)?.intValue ?? 0, forKey: key) } else { Prefs.d.set(value, forKey: key) }
            switch key {
            case Prefs.Key.hideMenuIcon: FrontEnd.shared?.send("menu")
            case Prefs.Key.historyLimit: HistoryStore.shared.trim(); HistoryStore.shared.measureDiskUsage()
            case Prefs.Key.historyText: Prefs.historyText ? HistoryTextIndexer.shared.wake() : HistoryTextIndexer.shared.forget()
            default: break
            }
        }
    }

    static func chooseFolder() {
        SavingModel.shared.choose()
        FrontEnd.shared?.send("changed")
    }

    static func addUploader(_ name: String) {
        var n = CustomUploader.presets.first { $0.displayName == name } ?? CustomUploader(name: "New Uploader", requestURL: "https://")
        n.id = UUID()
        UploadService.shared.uploaders.append(n)
        if name.isEmpty || name == "Imgur" { UploaderEditorWindow.show(n) }
    }
}
