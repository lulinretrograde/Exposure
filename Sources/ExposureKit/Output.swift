import AppKit
import ExposureCore
import UniformTypeIdentifiers

@MainActor
enum Output {
    static func copyString(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }

    /// Rendering and encoding run here, one at a time and in the order they were asked for.
    private static let queue = DispatchQueue(label: "Exposure.output", qos: .userInitiated)
    private static var running = 0

    /// True while a copy, save or export is not finished; quitting waits for it.
    static var isBusy: Bool { running > 0 }

    private static func background<T>(_ work: @escaping () -> T) async -> T {
        running += 1
        defer { running -= 1 }
        return await withCheckedContinuation { cont in queue.async { cont.resume(returning: autoreleasepool(invoking: work)) } }
    }

    /// PNG data (not TIFF, not a file reference). The source marker lets clipboard managers attribute it.
    private static func putOnPasteboard(png: Data) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setString(Bundle.main.bundleIdentifier ?? "Exposure", forType: NSPasteboard.PasteboardType("org.nspasteboard.source"))
        pb.writeObjects([item])
    }

    /// Renders and copies. Returns false when there was nothing to copy, or when something else was copied meanwhile.
    @discardableResult
    static func copy(_ s: ShotSession) async -> Bool {
        let snap = s.snapshot(), before = NSPasteboard.general.changeCount
        let png = await background { Renderer.export(snap).flatMap(ImageUtil.pngData) }
        guard let png, NSPasteboard.general.changeCount == before else { return false }
        putOnPasteboard(png: png)
        return true
    }

    /// Copies and says so.
    static func copyWithToast(_ s: ShotSession, message: String = "Copied") {
        Task { if await copy(s) { Toast.show(message, detail: nil) } }
    }

    private static func namingContext(_ s: ShotSession) -> FileNaming.Context {
        var ctx = FileNaming.Context()
        ctx.date = s.document.created
        ctx.app = s.document.sourceApp
        ctx.window = s.document.sourceWindow
        ctx.mode = s.document.mode
        // Taken once per file: a name collision must not use up another number.
        if Prefs.fileTemplate.contains("{counter}") { ctx.counter = Prefs.nextCounter() }
        return ctx
    }

    private nonisolated static func name(_ template: String, _ ctx: FileNaming.Context, _ image: CGImage) -> String {
        var c = ctx
        c.width = image.width
        c.height = image.height
        return FileNaming.name(template: template, context: c)
    }

    /// The folder for saving. Asks the first time; nil when the user cancels.
    static func chooseFolderIfNeeded() -> URL? {
        if let u = Prefs.saveFolder { return u }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Choose"
        p.message = "Choose where Exposure saves screenshots. You can change this later in Settings."
        p.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url else { return nil }
        Prefs.saveFolder = u
        return u
    }

    /// Saves to `folder`. Returns the written file, or nil after showing the error.
    static func save(_ s: ShotSession, to folder: URL) async -> URL? {
        let snap = s.snapshot(), ctx = namingContext(s), template = Prefs.fileTemplate
        let format = Prefs.saveFormat, downscale = Prefs.downscaleRetina
        let result = await background { () -> Result<URL, Error> in
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            guard let image = Renderer.export(snap, downscale: downscale), let data = ImageUtil.encoded(image, format: format) else {
                return .failure(CocoaError(.fileWriteUnknown))
            }
            let file = FileNaming.available(name(template, ctx, image), extension: format.fileExtension) {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
            }
            let url = folder.appendingPathComponent(file)
            return Result { try data.write(to: url, options: .atomic); return url }
        }
        return finishSaving(s, result)
    }

    private static func finishSaving(_ s: ShotSession, _ result: Result<URL, Error>) -> URL? {
        switch result {
        case let .success(url):
            HistoryStore.shared.update(s.document.id) { $0.savedPath = url.path }
            return url
        case let .failure(error):
            NSApp.activate(ignoringOtherApps: true)
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// Save panel; the typed extension decides the format. Nil when the user cancels.
    static func chooseFile(for s: ShotSession) -> URL? {
        let p = NSSavePanel()
        p.allowedContentTypes = SaveFormat.allCases.map(\.type)
        p.allowsOtherFileTypes = false
        p.isExtensionHidden = false
        let size = Renderer.outputRect(s, includeBackdrop: true).size
        var ctx = namingContext(s)
        ctx.width = Int(size.width)
        ctx.height = Int(size.height)
        p.nameFieldStringValue = FileNaming.name(template: Prefs.fileTemplate, context: ctx) + "." + Prefs.saveFormat.fileExtension
        p.directoryURL = Prefs.saveFolder
        return p.runModal() == .OK ? p.url : nil
    }

    static func save(_ s: ShotSession, as url: URL) async -> URL? {
        let snap = s.snapshot(), format = SaveFormat(fileExtension: url.pathExtension) ?? .png, downscale = Prefs.downscaleRetina
        let result = await background { () -> Result<URL, Error> in
            guard let image = Renderer.export(snap, downscale: downscale), let data = ImageUtil.encoded(image, format: format) else {
                return .failure(CocoaError(.fileWriteUnknown))
            }
            return Result { try data.write(to: url, options: .atomic); return url }
        }
        return finishSaving(s, result)
    }

    /// Writes a temporary PNG (for drag-out, sharing and open with). These need the file before they can start.
    static func temporaryFile(_ s: ShotSession) -> URL? {
        guard let image = Renderer.export(s, downscale: Prefs.downscaleRetina), let png = ImageUtil.pngData(image) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Exposure", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name(Prefs.fileTemplate, namingContext(s), image)).appendingPathExtension("png")
        return (try? png.write(to: url, options: .atomic)) == nil ? nil : url
    }

    static func print(_ s: ShotSession) {
        guard let img = Renderer.export(s) else { return }
        let ppp = CGFloat(s.document.pixelsPerPoint)
        let size = NSSize(width: CGFloat(img.width) / ppp, height: CGFloat(img.height) / ppp)
        let view = NSImageView(frame: NSRect(origin: .zero, size: size))
        view.image = NSImage(cgImage: img, size: size)
        view.imageScaling = .scaleProportionallyDown
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.orientation = size.width > size.height ? .landscape : .portrait
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        NSPrintOperation(view: view, printInfo: info).run()
    }

    static func openWith(_ s: ShotSession) {
        guard let file = temporaryFile(s) else { return }
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.prompt = "Open"
        p.message = "Choose an app to open the image with."
        guard p.runModal() == .OK, let app = p.url else { return }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Uploads the rendered image and runs the after-upload actions. The toast shows progress and can cancel.
    static func upload(_ s: ShotSession) {
        let svc = UploadService.shared
        guard svc.isConfigured else {
            Toast.show("No upload destination", detail: "Choose one in Settings, Destinations.", action: ("Open Settings", { SettingsWindow.show(tab: .destinations) }))
            return
        }
        let snap = s.snapshot(), format = Prefs.saveFormat, downscale = Prefs.downscaleRetina
        let ctx = namingContext(s), template = Prefs.fileTemplate
        HistoryStore.shared.store(s)
        Task {
            let file = await background { () -> (Data, String)? in
                guard let image = Renderer.export(snap, downscale: downscale), let data = ImageUtil.encoded(image, format: format) else { return nil }
                return (data, name(template, ctx, image) + "." + format.fileExtension)
            }
            guard let (data, fileName) = file else { Toast.show("Upload failed", detail: "The image could not be encoded."); return }
            send(data, fileName: fileName, mimeType: format.mimeType, historyID: snap.document.id)
        }
    }

    private static func send(_ data: Data, fileName: String, mimeType: String, historyID: UUID) {
        let svc = UploadService.shared, target = svc.name(of: svc.destination)
        var job: Task<Void, Never>?
        Toast.show("Uploading…", detail: target, action: ("Cancel", { job?.cancel() }), sticky: true)
        let toast = Toast.current
        job = Task {
            do {
                let rec = try await svc.upload(data, fileName: fileName, mimeType: mimeType, historyID: historyID) { fraction in
                    // Everything is sent at 100 %, but the server still has to answer.
                    Toast.update(toast, detail: fraction < 1 ? "\(target), \(Int(fraction * 100)) %" : "\(target), waiting for the link")
                }
                HistoryStore.shared.update(historyID) { $0.uploadURL = rec.url }
                if UploadService.after(.copyURL) { copyString(rec.url) }
                if UploadService.after(.openURL), let u = URL(string: rec.url) { NSWorkspace.shared.open(u) }
                if UploadService.after(.notify) {
                    Toast.show(UploadService.after(.copyURL) ? "Link copied" : "Uploaded", detail: rec.url, action: ("Open", {
                        if let u = URL(string: rec.url) { NSWorkspace.shared.open(u) }
                    }))
                } else { Toast.hide(toast) }
            } catch is CancellationError {
                Toast.show("Upload cancelled", detail: nil)
            } catch let e as URLError where e.code == .cancelled {
                Toast.show("Upload cancelled", detail: nil)
            } catch {
                Toast.show("Upload failed", detail: error.localizedDescription, action: ("Try Again", {
                    send(data, fileName: fileName, mimeType: mimeType, historyID: historyID)
                }))
            }
        }
    }
}
