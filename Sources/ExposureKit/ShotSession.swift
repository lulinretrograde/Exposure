import AppKit
import ExposureCore

/// One open shot: the document (annotations, backdrop…) plus the pixels it refers to, with undo.
/// Tools change only this object; every output re-renders it at full resolution.
final class ShotSession {
    struct State {
        var document: ShotDocument
        var base: CGImage
        var overlays: [UUID: CGImage]
        var baseID: UUID
    }

    var document: ShotDocument
    private(set) var base: CGImage
    /// Changes with the base pixels. History uses it to skip encoding pixels it already has.
    private(set) var baseID = UUID()
    var overlays: [UUID: CGImage] = [:]
    let colorSpace: CGColorSpace
    private var pixelCache: PixelBuffer?
    private var undoStack: [State] = []
    private var redoStack: [State] = []
    /// Redo steps set aside by `checkpoint()`, given back when the gesture turns out to change nothing.
    private var redoBeforeCheckpoint: [State] = []
    var onChange: (() -> Void)?

    init(image: CGImage, scale: CGFloat, colorSpace: CGColorSpace? = nil, mode: String = "area", app: String = "") {
        base = image
        self.colorSpace = colorSpace ?? image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        document = ShotDocument(pixelsPerPoint: Double(scale), colorSpaceName: (self.colorSpace.name as String?) ?? "sRGB",
                                imageSize: CGSize(width: image.width, height: image.height))
        document.mode = mode
        document.sourceApp = app
    }

    convenience init(capture c: Capture) {
        self.init(image: c.image, scale: c.scale, colorSpace: c.colorSpace, mode: c.mode, app: c.sourceApp)
        document.sourceWindow = c.sourceWindow
    }

    init(document: ShotDocument, base: CGImage, overlays: [UUID: CGImage], colorSpace: CGColorSpace? = nil) {
        self.document = document
        self.base = base
        self.overlays = overlays
        self.colorSpace = colorSpace ?? base.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// An independent copy without undo steps, safe to render on another thread while editing goes on.
    func snapshot() -> ShotSession {
        let s = ShotSession(document: document, base: base, overlays: overlays, colorSpace: colorSpace)
        s.baseID = baseID
        return s
    }

    /// Pixels of the base image in the capture's colour space (lazy; invalidated by raster ops).
    var pixels: PixelBuffer {
        if let p = pixelCache { return p }
        let p = PixelBuffer(cgImage: base, colorSpace: colorSpace) ?? PixelBuffer(width: base.width, height: base.height)
        pixelCache = p
        return p
    }

    var imageSize: CGSize { CGSize(width: base.width, height: base.height) }

    // MARK: Undo

    var state: State { State(document: document, base: base, overlays: overlays, baseID: baseID) }

    /// Records the current state, then applies `change`.
    func edit(_ change: (ShotSession) -> Void) {
        let before = state
        change(self)
        undoStack.append(before)
        redoStack.removeAll()
        trimUndo()
        onChange?()
    }

    /// For drags: call `checkpoint()` at mouse-down, mutate freely, nothing else needed.
    func checkpoint() {
        undoStack.append(state)
        redoBeforeCheckpoint = redoStack
        redoStack.removeAll()
        trimUndo()
    }

    static let maxUndoSteps = 200
    static let maxUndoBytes = 1 << 30

    /// Drawing steps share one base image and cost nothing; each crop or pixelate keeps a full copy (60 MB at 5K).
    private func trimUndo() {
        var seen: Set<UUID> = [baseID]
        var bytes = 0, keep = 0
        for s in undoStack.reversed() {
            if seen.insert(s.baseID).inserted { bytes += s.base.bytesPerRow * s.base.height }
            if keep >= Self.maxUndoSteps || (bytes > Self.maxUndoBytes && keep > 0) { break }
            keep += 1
        }
        undoStack.removeFirst(undoStack.count - keep)
    }

    var undoCount: Int { undoStack.count }

    /// Drops the last checkpoint when a gesture changed nothing.
    func discardCheckpointIfUnchanged() {
        guard let last = undoStack.last else { return }
        if last.base === base, last.document.annotations == document.annotations, last.document.backdrop == document.backdrop {
            undoStack.removeLast()
            redoStack = redoBeforeCheckpoint
        }
        redoBeforeCheckpoint = []
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(state)
        restore(s)
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(state)
        restore(s)
    }

    private func restore(_ s: State) {
        let baseChanged = s.base !== base
        document = s.document
        base = s.base
        baseID = s.baseID
        overlays = s.overlays
        if baseChanged { pixelCache = nil }
        onChange?()
    }

    // MARK: Raster operations (destructive on purpose: hidden content must not survive in the file)

    func setBase(_ image: CGImage) {
        base = image
        baseID = UUID()
        document.imageSize = CGSize(width: image.width, height: image.height)
        pixelCache = nil
    }

    func applyPixels(_ body: (inout PixelBuffer) -> Void) {
        var p = pixels
        body(&p)
        if let img = p.makeImage(colorSpace: colorSpace) {
            base = img
            baseID = UUID()
            pixelCache = p
        }
    }

    func crop(to r: IntRect) {
        let rr = r.clamped(width: base.width, height: base.height)
        guard !rr.isEmpty, let img = base.cropping(to: rr.cgRect) else { return }
        setBase(img)
        for i in document.annotations.indices { document.annotations[i].translate(dx: CGFloat(-rr.x), dy: CGFloat(-rr.y)) }
    }

    func rotate(clockwise: Bool) {
        guard let img = ImageUtil.rotated(base, clockwise: clockwise) else { return }
        let w = CGFloat(base.width), h = CGFloat(base.height)
        // y-down image coordinates: clockwise (x, y) -> (h - y, x); counter-clockwise (x, y) -> (y, w - x).
        let t = clockwise ? CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
                          : CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        setBase(img)
        for i in document.annotations.indices {
            let sw = document.annotations[i].strokeWidth
            document.annotations[i].apply(t)
            document.annotations[i].strokeWidth = sw
        }
    }

    func resize(to size: CGSize) {
        guard size.width >= 1, size.height >= 1, let img = ImageUtil.scaled(base, to: size) else { return }
        let sx = size.width / CGFloat(base.width), sy = size.height / CGFloat(base.height)
        setBase(img)
        for i in document.annotations.indices { document.annotations[i].apply(CGAffineTransform(scaleX: sx, y: sy)) }
    }

    /// Merges overlays and annotations into the base image (the content rect becomes the new image).
    func rasterize() {
        guard let img = Renderer.render(self, includeBackdrop: false) else { return }
        setBase(img)
        document.annotations.removeAll()
        overlays.removeAll()
    }

    /// Adds `image` below the current picture as an overlay object (Add Capture).
    func append(image: CGImage, scale: CGFloat) {
        let id = UUID()
        overlays[id] = image
        let factor = CGFloat(document.pixelsPerPoint) / max(scale, 0.01)
        let size = CGSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
        let top = document.contentRect.maxY + 16
        let frame = CGRect(x: 0, y: top, width: size.width, height: size.height)
        document.annotations.append(Annotation(kind: .overlay(imageID: id, frame: frame, opacity: 1), color: .palette[6], strokeWidth: 0))
    }

    var hasOverlays: Bool {
        document.annotations.contains { if case .overlay = $0.kind { return true } else { return false } }
    }
}
