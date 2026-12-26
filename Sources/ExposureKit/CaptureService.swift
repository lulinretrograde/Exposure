import AppKit
import ExposureCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// A raw capture plus the metadata the editor needs (scale for px/pt, colour space for the pipette, origin for repeat).
struct Capture {
    var image: CGImage
    var scale: CGFloat
    var colorSpace: CGColorSpace
    var displayID: CGDirectDisplayID
    /// Captured rect in display-local points, top-left origin.
    var rect: CGRect
    var mode: String
    var sourceApp = ""
    var sourceWindow = ""
}

enum CaptureError: LocalizedError {
    case noPermission, noDisplay, failed(String)
    var errorDescription: String? {
        switch self {
        case .noPermission: "Exposure needs the Screen Recording permission."
        case .noDisplay: "No display found under the cursor."
        case let .failed(s): s
        }
    }
}

/// ScreenCaptureKit only (CGWindowListCreateImage is gone in macOS 15). Shareable content is cached so a
/// hotkey press goes straight to the capture call.
@MainActor
final class CaptureService {
    static let shared = CaptureService()
    private(set) var content: SCShareableContent?

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await CaptureService.shared.refresh() }
        }
    }

    func refresh() async {
        content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    static func screenUnderCursor() -> NSScreen {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { Self.displayID(of: $0) == displayID }
    }

    private func display(for id: CGDirectDisplayID) async throws -> SCDisplay {
        if content == nil || !(content!.displays.contains { $0.displayID == id }) { await refresh() }
        guard let d = content?.displays.first(where: { $0.displayID == id }) else { throw CaptureError.noDisplay }
        return d
    }

    private var ownApp: [SCRunningApplication] {
        (content?.applications ?? []).filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
    }

    /// Captures `rect` (display-local points, top-left origin; nil = whole display) at full backing resolution.
    func capture(screen: NSScreen, rect: CGRect? = nil, mode: String) async throws -> Capture {
        guard CGPreflightScreenCaptureAccess() else { throw CaptureError.noPermission }
        let id = Self.displayID(of: screen)
        // The cache may predate our first window; without this a toast or pin could end up in the picture.
        if ownApp.isEmpty, NSApp.windows.contains(where: \.isVisible) { await refresh() }
        let display = try await display(for: id)
        // Exclude our own windows (thumbnail, pins, toasts) from every capture.
        let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
        let scale = screen.backingScaleFactor
        let r = (rect ?? CGRect(origin: .zero, size: screen.frame.size)).integral
        let config = SCStreamConfiguration()
        config.sourceRect = r
        config.width = Int(r.width * scale)
        config.height = Int(r.height * scale)
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let space = screen.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        if let name = space.name { config.colorSpaceName = name }
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let front = NSWorkspace.shared.frontmostApplication
        return Capture(image: image, scale: scale, colorSpace: image.colorSpace ?? space, displayID: id, rect: r, mode: mode,
                       sourceApp: front?.localizedName ?? "")
    }

    /// Visible normal-level windows of other apps, front to back.
    func windows(on screen: NSScreen) async -> [SCWindow] {
        await refresh()
        let pid = ProcessInfo.processInfo.processIdentifier
        let id = Self.displayID(of: screen)
        guard let disp = content?.displays.first(where: { $0.displayID == id }) else { return [] }
        return (content?.windows ?? []).filter {
            $0.windowLayer == 0 && $0.isOnScreen && $0.frame.width > 40 && $0.frame.height > 40
                && $0.owningApplication?.processID != pid && $0.frame.intersects(disp.frame)
        }
    }

    /// Captures a single window independent of what covers it. `trimShadow` drops the system shadow.
    func capture(window: SCWindow, scale: CGFloat, trimShadow: Bool) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = trimShadow
        config.captureResolution = .best
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // With shadows the content rect is larger than the window frame; let SCK size it.
        if !trimShadow {
            let info = filter.contentRect
            let s = CGFloat(filter.pointPixelScale)
            config.width = Int(info.width * s)
            config.height = Int(info.height * s)
        }
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    func displayFrame(_ id: CGDirectDisplayID) -> CGRect? { content?.displays.first { $0.displayID == id }?.frame }
}

enum ImageUtil {
    static func crop(_ image: CGImage, to r: CGRect) -> CGImage? {
        image.cropping(to: r.integral)
    }

    static func cgImage(from ns: NSImage) -> CGImage? {
        var rect = CGRect(origin: .zero, size: ns.size)
        if let rep = ns.representations.compactMap({ $0 as? NSBitmapImageRep }).max(by: { $0.pixelsWide < $1.pixelsWide }) {
            return rep.cgImage
        }
        return ns.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    static func pngData(_ image: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])
    }

    static func jpegData(_ image: CGImage, quality: Double = 0.9) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    static func heicData(_ image: CGImage, quality: Double = 0.9) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    static func encoded(_ image: CGImage, format: SaveFormat) -> Data? {
        switch format {
        case .png: pngData(image)
        case .jpeg: jpegData(image)
        case .heic: heicData(image)
        }
    }

    /// New bitmap context in `space`, flipped so y grows downwards like image rows.
    static func flippedContext(width: Int, height: Int, space: CGColorSpace) -> CGContext? {
        let s = space.model == .rgb ? space : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: max(1, width), height: max(1, height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: s, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        return ctx
    }

    /// Draws `image` into `rect` of a y-down context without turning it upside down.
    static func draw(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    static func scaled(_ image: CGImage, to size: CGSize) -> CGImage? {
        guard let ctx = flippedContext(width: Int(size.width), height: Int(size.height), space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        ctx.interpolationQuality = .high
        draw(image, in: CGRect(origin: .zero, size: size), ctx: ctx)
        return ctx.makeImage()
    }

    /// Rotates by 90° steps; clockwise when `clockwise`.
    static func rotated(_ image: CGImage, clockwise: Bool) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Bitmap space is y-up: clockwise on screen = rotate by -90° here.
        if clockwise {
            ctx.translateBy(x: 0, y: CGFloat(w))
            ctx.rotate(by: -.pi / 2)
        } else {
            ctx.translateBy(x: CGFloat(h), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}
