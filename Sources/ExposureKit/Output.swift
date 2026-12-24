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

    /// PNG data (not TIFF, not a file reference). The source marker lets clipboard managers attribute it.
    static func copyImage(_ image: CGImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        if let png = ImageUtil.pngData(image) { item.setData(png, forType: .png) }
        item.setString(Bundle.main.bundleIdentifier ?? "Exposure", forType: NSPasteboard.PasteboardType("org.nspasteboard.source"))
        pb.writeObjects([item])
    }

    static func fileName(for s: ShotSession, image: CGImage) -> String {
        var ctx = FileNaming.Context()
        ctx.date = s.document.created
        ctx.app = s.document.sourceApp
        ctx.window = s.document.sourceWindow
        ctx.mode = s.document.mode
        ctx.width = image.width
        ctx.height = image.height
        if Prefs.fileTemplate.contains("{counter}") { ctx.counter = Prefs.nextCounter() }
        return FileNaming.name(template: Prefs.fileTemplate, context: ctx)
    }

    static func encoded(_ image: CGImage, format: SaveFormat) -> Data? {
        format == .jpeg ? ImageUtil.jpegData(image) : ImageUtil.pngData(image)
    }

    /// Saves to the default folder (asks once). Returns the written file.
    @discardableResult
    static func save(_ s: ShotSession) -> URL? {
        guard let image = Renderer.export(s, downscale: Prefs.downscaleRetina) else { return nil }
        var folder = Prefs.saveFolder
        if folder == nil {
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
            folder = u
        }
        guard let dir = folder else { return nil }
        let access = dir.startAccessingSecurityScopedResource()
        defer { if access { dir.stopAccessingSecurityScopedResource() } }
        let ext = Prefs.saveFormat == .jpeg ? "jpg" : "png"
        var url = dir.appendingPathComponent(fileName(for: s, image: image)).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(fileName(for: s, image: image) + " \(n)").appendingPathExtension(ext)
            n += 1
        }
        do {
            try encoded(image, format: Prefs.saveFormat)?.write(to: url, options: .atomic)
            HistoryStore.shared.update(s.document.id) { $0.savedPath = url.path }
            return url
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// Save panel; a typed extension (.jpg/.png) decides the format.
    @discardableResult
    static func saveAs(_ s: ShotSession, window: NSWindow?) -> URL? {
        guard let image = Renderer.export(s, downscale: Prefs.downscaleRetina) else { return nil }
        let p = NSSavePanel()
        p.allowedContentTypes = [.png, .jpeg]
        p.allowsOtherFileTypes = false
        p.isExtensionHidden = false
        p.nameFieldStringValue = fileName(for: s, image: image) + (Prefs.saveFormat == .jpeg ? ".jpg" : ".png")
        p.directoryURL = Prefs.saveFolder
        guard p.runModal() == .OK, let url = p.url else { return nil }
        let fmt: SaveFormat = ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) ? .jpeg : .png
        do {
            try encoded(image, format: fmt)?.write(to: url, options: .atomic)
            HistoryStore.shared.update(s.document.id) { $0.savedPath = url.path }
            return url
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// Writes a temporary PNG (for drag-out, open with, upload of an unsaved image).
    static func temporaryFile(_ s: ShotSession) -> URL? {
        guard let image = Renderer.export(s, downscale: Prefs.downscaleRetina) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Exposure", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName(for: s, image: image)).appendingPathExtension("png")
        guard (try? ImageUtil.pngData(image)?.write(to: url, options: .atomic)) != nil else { return nil }
        return url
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

    /// Uploads the rendered image and runs the after-upload actions.
    static func upload(_ s: ShotSession) {
        let svc = UploadService.shared
        guard svc.isConfigured else {
            Toast.show("No upload destination", detail: "Choose one in Settings, Destinations.", action: ("Open Settings", { SettingsWindow.show(tab: .destinations) }))
            return
        }
        guard let image = Renderer.export(s, downscale: Prefs.downscaleRetina), let data = encoded(image, format: Prefs.saveFormat) else { return }
        let ext = Prefs.saveFormat == .jpeg ? "jpg" : "png"
        let name = fileName(for: s, image: image) + "." + ext
        let mime = Prefs.saveFormat == .jpeg ? "image/jpeg" : "image/png"
        HistoryStore.shared.store(s)
        let hid = s.document.id
        Toast.show("Uploading…", detail: svc.name(of: svc.destination), sticky: true)
        Task { @MainActor in
            do {
                let rec = try await svc.upload(data, fileName: name, mimeType: mime, historyID: hid)
                HistoryStore.shared.update(hid) { $0.uploadURL = rec.url }
                if UploadService.after(.copyURL) { copyString(rec.url) }
                if UploadService.after(.openURL), let u = URL(string: rec.url) { NSWorkspace.shared.open(u) }
                if UploadService.after(.notify) {
                    Toast.show(UploadService.after(.copyURL) ? "Link copied" : "Uploaded", detail: rec.url, action: ("Open", {
                        if let u = URL(string: rec.url) { NSWorkspace.shared.open(u) }
                    }))
                } else { Toast.hide() }
            } catch {
                Toast.show("Upload failed", detail: error.localizedDescription)
            }
        }
    }
}
