import AppKit
import ExposureCore
import UniformTypeIdentifiers

enum EscAction: String, CaseIterable, Identifiable {
    case copy, save, copyAndSave, close
    var id: String { rawValue }
    var title: String {
        switch self { case .copy: "Copy"; case .save: "Save"; case .copyAndSave: "Copy and save"; case .close: "Just close" }
    }
}

enum ThumbnailClose: String, CaseIterable, Identifiable {
    case clickOutside, esc, closeButton
    var id: String { rawValue }
    var title: String {
        switch self { case .clickOutside: "Click outside or Esc"; case .esc: "Esc only"; case .closeButton: "Only the × button" }
    }
}

enum WindowBackground: String, CaseIterable, Identifiable {
    case trimShadow, wallpaper, solid, transparent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .trimShadow: "No shadow"; case .wallpaper: "Wallpaper"; case .solid: "Solid colour"; case .transparent: "Shadow on transparent"
        }
    }
}

enum ScrollMode: String, CaseIterable, Identifiable {
    case automatic, manual
    var id: String { rawValue }
}

enum DefaultZoom: String, CaseIterable, Identifiable {
    case fit, actual
    var id: String { rawValue }
    var title: String { self == .fit ? "Fit to window" : "Prefer 100 %" }
}

enum SaveFormat: String, CaseIterable, Identifiable {
    case png, jpeg, heic
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var type: UTType { switch self { case .png: .png; case .jpeg: .jpeg; case .heic: .heic } }
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    var mimeType: String { "image/\(rawValue)" }

    init?(fileExtension ext: String) {
        switch ext.lowercased() {
        case "png": self = .png
        case "jpg", "jpeg": self = .jpeg
        case "heic": self = .heic
        default: return nil
        }
    }
}

/// UserDefaults-backed preferences. SwiftUI settings bind to the same keys with @AppStorage,
/// so changes apply immediately while the app runs.
enum Prefs {
    enum Key {
        static let afterEditor = "after.editor"
        static let afterThumbnail = "after.thumbnail"
        static let afterCopy = "after.copy"
        static let afterSave = "after.save"
        static let thumbnailClose = "thumbnail.close"
        static let windowBackground = "window.background"
        static let windowSolidColor = "window.solidColor"
        static let scrollSpeed = "scroll.speed"
        static let scrollMaxHeight = "scroll.maxHeight"
        static let scrollMode = "scroll.mode"
        static let scrollReverse = "scroll.reverse"
        static let legacyArea = "area.legacy"
        static let defaultZoom = "editor.defaultZoom"
        static let saveFolder = "save.folderBookmark"
        static let saveFormat = "save.format"
        static let downscaleRetina = "save.downscaleRetina"
        static let fileTemplate = "save.template"
        static let urlAPI = "advanced.urlAPI"
        static let escAction = "advanced.escAction"
        static let hideMenuIcon = "advanced.hideMenuIcon"
        static let ocrRemoveBreaks = "advanced.ocrRemoveBreaks"
        static let snapping = "draw.snapping"
        static let handDrawn = "draw.handDrawn"
        static let colorIndex = "draw.colorIndex"
        static let strokeWidth = "draw.strokeWidth"
        static let contrastMode = "inspector.contrast"
        static let showPoints = "inspector.points"
        static let rulerSensitivity = "ruler.sensitivity"
        static let repeatRect = "repeat.rect"
        static let repeatDisplay = "repeat.display"
        static let s3 = "upload.s3"
        static let uploads = "upload.list"
        static let counter = "save.counter"
        static let adjustArea = "area.adjust"
        static let historyText = "history.text"
        static let historyLimit = "history.limit"
    }

    static let d = UserDefaults.standard

    static func registerDefaults() {
        d.register(defaults: [
            Key.afterEditor: true,
            Key.afterThumbnail: false,
            Key.afterCopy: false,
            Key.afterSave: false,
            Key.thumbnailClose: ThumbnailClose.clickOutside.rawValue,
            Key.windowBackground: WindowBackground.wallpaper.rawValue,
            Key.windowSolidColor: "#3B82F6",
            Key.scrollSpeed: 1.0,
            Key.scrollMaxHeight: 30_000,
            Key.scrollMode: ScrollMode.automatic.rawValue,
            Key.scrollReverse: false,
            Key.legacyArea: false,
            Key.defaultZoom: DefaultZoom.fit.rawValue,
            Key.saveFormat: SaveFormat.png.rawValue,
            Key.downscaleRetina: false,
            Key.fileTemplate: FileNaming.defaultTemplate,
            Key.urlAPI: false,
            Key.escAction: EscAction.copy.rawValue,
            Key.hideMenuIcon: false,
            Key.ocrRemoveBreaks: false,
            Key.snapping: true,
            Key.handDrawn: false,
            Key.colorIndex: 0,
            Key.strokeWidth: 4.0,
            Key.contrastMode: ContrastMode.wcag.rawValue,
            Key.showPoints: false,
            Key.rulerSensitivity: 8,
            Key.counter: 1,
            Key.adjustArea: false,
            Key.historyLimit: 100,
            Key.historyText: true,
        ])
    }

    static var afterEditor: Bool { d.bool(forKey: Key.afterEditor) }
    static var afterThumbnail: Bool { d.bool(forKey: Key.afterThumbnail) }
    static var afterCopy: Bool { d.bool(forKey: Key.afterCopy) }
    static var afterSave: Bool { d.bool(forKey: Key.afterSave) }
    static var thumbnailClose: ThumbnailClose { ThumbnailClose(rawValue: d.string(forKey: Key.thumbnailClose) ?? "") ?? .clickOutside }
    static var windowBackground: WindowBackground { WindowBackground(rawValue: d.string(forKey: Key.windowBackground) ?? "") ?? .wallpaper }
    static var windowSolidColor: RGB8 { ColorMath.parseHex(d.string(forKey: Key.windowSolidColor) ?? "") ?? RGB8(59, 130, 246) }
    static var scrollSpeed: Double { max(0.25, d.double(forKey: Key.scrollSpeed)) }
    static var scrollMaxHeight: Int { min(400_000, max(1000, d.integer(forKey: Key.scrollMaxHeight))) }
    static var scrollMode: ScrollMode { ScrollMode(rawValue: d.string(forKey: Key.scrollMode) ?? "") ?? .automatic }
    static var scrollReverse: Bool { d.bool(forKey: Key.scrollReverse) }
    static var legacyArea: Bool { d.bool(forKey: Key.legacyArea) }
    static var defaultZoom: DefaultZoom { DefaultZoom(rawValue: d.string(forKey: Key.defaultZoom) ?? "") ?? .fit }
    static var saveFormat: SaveFormat { SaveFormat(rawValue: d.string(forKey: Key.saveFormat) ?? "") ?? .png }
    static var downscaleRetina: Bool { d.bool(forKey: Key.downscaleRetina) }
    static var fileTemplate: String { d.string(forKey: Key.fileTemplate) ?? FileNaming.defaultTemplate }
    static var urlAPI: Bool { d.bool(forKey: Key.urlAPI) }
    static var escAction: EscAction { EscAction(rawValue: d.string(forKey: Key.escAction) ?? "") ?? .copy }
    static var hideMenuIcon: Bool { d.bool(forKey: Key.hideMenuIcon) }
    static var adjustArea: Bool { d.bool(forKey: Key.adjustArea) }
    static var historyText: Bool { d.bool(forKey: Key.historyText) }
    static var historyLimit: Int { d.integer(forKey: Key.historyLimit) }
    static var ocrRemoveBreaks: Bool { d.bool(forKey: Key.ocrRemoveBreaks) }

    static var snapping: Bool {
        get { d.bool(forKey: Key.snapping) }
        set { d.set(newValue, forKey: Key.snapping) }
    }
    static var handDrawn: Bool {
        get { d.bool(forKey: Key.handDrawn) }
        set { d.set(newValue, forKey: Key.handDrawn) }
    }
    static var colorIndex: Int {
        get { d.integer(forKey: Key.colorIndex) }
        set { d.set(newValue, forKey: Key.colorIndex) }
    }
    static var strokeWidth: Double {
        get { d.double(forKey: Key.strokeWidth) }
        set { d.set(newValue, forKey: Key.strokeWidth) }
    }
    static var contrastMode: ContrastMode {
        get { ContrastMode(rawValue: d.string(forKey: Key.contrastMode) ?? "") ?? .wcag }
        set { d.set(newValue.rawValue, forKey: Key.contrastMode) }
    }
    static var showPoints: Bool {
        get { d.bool(forKey: Key.showPoints) }
        set { d.set(newValue, forKey: Key.showPoints) }
    }
    static var rulerSensitivity: Int {
        get { d.integer(forKey: Key.rulerSensitivity) }
        set { d.set(min(64, max(0, newValue)), forKey: Key.rulerSensitivity) }
    }

    static func nextCounter() -> Int {
        let v = d.integer(forKey: Key.counter)
        d.set(v + 1, forKey: Key.counter)
        return v
    }

    // MARK: Save folder (security-scoped bookmark, works sandboxed or not)

    static var saveFolder: URL? {
        get {
            guard let data = d.data(forKey: Key.saveFolder) else { return nil }
            var stale = false
            return try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        set {
            if let url = newValue, let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                d.set(data, forKey: Key.saveFolder)
            } else {
                d.removeObject(forKey: Key.saveFolder)
            }
        }
    }

    static var s3: S3Config {
        get { (d.data(forKey: Key.s3)).flatMap { try? JSONDecoder().decode(S3Config.self, from: $0) } ?? S3Config() }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: Key.s3) }
    }

    // MARK: Repeat area

    static func storeRepeat(rect: CGRect, displayID: CGDirectDisplayID) {
        d.set(NSStringFromRect(rect), forKey: Key.repeatRect)
        d.set(Int(displayID), forKey: Key.repeatDisplay)
    }

    static var repeatArea: (CGRect, CGDirectDisplayID)? {
        guard let s = d.string(forKey: Key.repeatRect) else { return nil }
        return (NSRectFromString(s), CGDirectDisplayID(d.integer(forKey: Key.repeatDisplay)))
    }
}
