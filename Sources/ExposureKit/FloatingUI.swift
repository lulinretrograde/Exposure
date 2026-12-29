import AppKit
import ExposureCore

/// Non-activating panel that floats above everything, including full-screen apps.
class FloatingPanel: NSPanel {
    init(rect: NSRect, level: NSWindow.Level = .floating) {
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isMovableByWindowBackground = true
    }
    override var canBecomeKey: Bool { true }
}

/// Short status message at the top of the screen under the cursor, with an optional action button.
@MainActor
enum Toast {
    private static var panel: FloatingPanel?
    private static var timer: Timer?
    private static var action: (() -> Void)?
    private static var detailField: NSTextField?
    /// Identifies the toast on screen, so slow work only updates or hides its own.
    private(set) static var current = 0

    static func show(_ title: String, detail: String?, action: (String, () -> Void)? = nil, sticky: Bool = false) {
        timer?.invalidate()
        panel?.orderOut(nil)
        Self.action = action?.1
        detailField = nil
        current += 1
        if !sticky {
            timer = Timer.scheduledTimer(withTimeInterval: action == nil ? 2.2 : 5, repeats: false) { _ in MainActor.assumeIsolated { hide() } }
        }
        if let f = FrontEnd.shared {
            f.send("toast", json: ["title": title, "detail": detail ?? "", "action": action?.0 ?? "", "sticky": sticky])
            return
        }

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10

        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        let stack = NSStackView(views: [titleField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        if let detail, !detail.isEmpty {
            let d = NSTextField(wrappingLabelWithString: detail)
            d.font = .systemFont(ofSize: 12)
            d.textColor = .secondaryLabelColor
            d.maximumNumberOfLines = 3
            d.preferredMaxLayoutWidth = 320
            d.lineBreakMode = .byTruncatingTail
            stack.addArrangedSubview(d)
            detailField = d
            // Room for progress text to change without resizing the panel.
            if sticky { d.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true }
        }
        let row = NSStackView(views: [stack])
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 12)
        if let action {
            let b = NSButton(title: action.0, target: ToastTarget.shared, action: #selector(ToastTarget.run))
            b.bezelStyle = .rounded
            b.controlSize = .small
            row.addArrangedSubview(b)
        }
        effect.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: effect.leadingAnchor), row.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                                     row.topAnchor.constraint(equalTo: effect.topAnchor), row.bottomAnchor.constraint(equalTo: effect.bottomAnchor)])
        let size = row.fittingSize
        let screen = CaptureService.screenUnderCursor().visibleFrame
        let p = FloatingPanel(rect: NSRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 12, width: size.width, height: size.height), level: .statusBar)
        p.contentView = effect
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        panel = p
    }

    static func update(_ id: Int, detail: String) {
        if id == current, let f = FrontEnd.shared { f.send("toast-detail", detail); return }
        guard id == current, panel != nil, detailField?.stringValue != detail else { return }
        detailField?.stringValue = detail
    }

    static func hide(_ id: Int? = nil) {
        if id == nil || id == current, let f = FrontEnd.shared { f.send("toast-hide"); return }
        guard let p = panel, id == nil || id == current else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
    }

    static func runAction() {
        let a = action
        hide()
        a?()
    }
}

private final class ToastTarget: NSObject {
    static let shared = ToastTarget()
    @MainActor @objc func run() { Toast.runAction() }
}

// MARK: Thumbnail

/// Floating preview after a capture, bottom right, with quick actions.
@MainActor
final class ThumbnailPanel: FloatingPanel {
    static var current: ThumbnailPanel?
    let session: ShotSession
    private var monitors: [Any] = []

    static func show(_ s: ShotSession) {
        if FrontEnd.shared != nil { ThumbnailLink.show(s); return }
        current?.dismiss()
        let p = ThumbnailPanel(session: s)
        current = p
        p.orderFrontRegardless()
    }

    init(session: ShotSession) {
        self.session = session
        let img = Renderer.export(session) ?? session.base
        let maxW: CGFloat = 220, maxH: CGFloat = 160
        let ratio = CGFloat(img.width) / CGFloat(max(img.height, 1))
        var w = maxW, h = maxW / ratio
        if h > maxH { h = maxH; w = maxH * ratio }
        let screen = CaptureService.screenUnderCursor().visibleFrame
        let barH: CGFloat = 34
        super.init(rect: NSRect(x: screen.maxX - w - 20, y: screen.minY + 20, width: w, height: h + barH))

        let root = NSView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 10
        root.layer?.masksToBounds = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        root.layer?.borderColor = NSColor.separatorColor.cgColor
        root.layer?.borderWidth = 1

        let iv = DraggableImageView(session: session)
        iv.image = NSImage(cgImage: img, size: NSSize(width: w, height: h))
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.frame = NSRect(x: 0, y: barH, width: w, height: h)
        iv.autoresizingMask = [.width, .height]
        iv.toolTip = "Drag to another app, or click to edit"
        root.addSubview(iv)

        let buttons: [(String, String, Selector)] = [
            ("doc.on.doc", "Copy", #selector(copyImage)), ("square.and.arrow.down", "Save", #selector(save)),
            ("text.viewfinder", "Copy text", #selector(ocr)), ("pin", "Pin", #selector(pin)),
            ("icloud.and.arrow.up", "Upload", #selector(upload)), ("pencil", "Edit", #selector(edit)),
            ("xmark", "Close", #selector(close_)),
        ]
        let bar = NSStackView()
        bar.distribution = .fillEqually
        bar.frame = NSRect(x: 0, y: 0, width: w, height: barH)
        bar.autoresizingMask = [.width]
        for (sym, tip, sel) in buttons {
            let b = NSButton(image: NSImage(systemSymbolName: sym, accessibilityDescription: tip)!, target: self, action: sel)
            b.isBordered = false
            b.toolTip = tip
            b.contentTintColor = .secondaryLabelColor
            bar.addArrangedSubview(b)
        }
        root.addSubview(bar)
        contentView = root
        iv.onClick = { [weak self] in self?.edit() }

        monitors = Self.closeMonitors { [weak self] in self?.dismiss() }
    }

    /// Watches for the click or key that closes the thumbnail, as chosen in Settings.
    static func closeMonitors(_ close: @escaping @MainActor () -> Void) -> [Any] {
        var monitors: [Any?] = []
        switch Prefs.thumbnailClose {
        case .clickOutside:
            monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { _ in MainActor.assumeIsolated { close() } })
            fallthrough
        case .esc:
            monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { e in
                if e.keyCode == 53 { MainActor.assumeIsolated { close() } }
            })
        case .closeButton: break
        }
        return monitors.compactMap { $0 }
    }

    func dismiss() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        orderOut(nil)
        if ThumbnailPanel.current === self { ThumbnailPanel.current = nil }
    }

    static func run(_ action: String, on s: ShotSession, dismiss: () -> Void) {
        switch action {
        case "copy": Output.copyWithToast(s)
        case "save":
            guard let folder = Output.chooseFolderIfNeeded() else { return }
            Task { if let u = await Output.save(s, to: folder) { Toast.show("Saved", detail: u.lastPathComponent) } }
        case "ocr": Task { if let i = Renderer.export(s) { await TextRecognition.copyText(from: i) } }
        case "pin": PinWindow.show(s)
        case "upload": Output.upload(s)
        case "edit": EditorWindowController.shared.open(s)
        default: break
        }
        dismiss()
    }

    private func run(_ action: String) { Self.run(action, on: session) { dismiss() } }
    @objc private func copyImage() { run("copy") }
    @objc private func save() { run("save") }
    @objc private func ocr() { run("ocr") }
    @objc private func pin() { run("pin") }
    @objc private func upload() { run("upload") }
    @objc private func edit() { run("edit") }
    @objc private func close_() { run("close") }
}

/// Image view that starts a file drag (PNG written on demand) and reports plain clicks.
final class DraggableImageView: NSImageView, NSDraggingSource {
    let session: ShotSession
    var onClick: (() -> Void)?
    private var downAt: NSPoint?

    init(session: ShotSession) {
        self.session = session
        super.init(frame: .zero)
        isEditable = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) { downAt = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard let d = downAt, hypot(event.locationInWindow.x - d.x, event.locationInWindow.y - d.y) > 4 else { return }
        downAt = nil
        guard let url = MainActor.assumeIsolated({ Output.temporaryFile(session) }) else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if downAt != nil { onClick?() }
        downAt = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

// MARK: Pin

/// Always-on-top image window. Scroll or pinch to resize; the scale snaps to round values.
@MainActor
final class PinWindow: NSPanel {
    private static var all: [PinWindow] = []
    let session: ShotSession
    private let image: CGImage
    private var scale: CGFloat = 1
    private let label = NSTextField(labelWithString: "")
    private var labelTimer: Timer?

    static func show(_ s: ShotSession, image: CGImage? = nil) {
        guard let img = image ?? Renderer.export(s) else { return }
        let w = PinWindow(session: s, image: img)
        all.append(w)
        w.makeKeyAndOrderFront(nil)
    }

    init(session: ShotSession, image: CGImage) {
        self.session = session
        self.image = image
        let ppp = CGFloat(session.document.pixelsPerPoint)
        let size = NSSize(width: CGFloat(image.width) / ppp, height: CGFloat(image.height) / ppp)
        let screen = CaptureService.screenUnderCursor().visibleFrame
        super.init(contentRect: NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height),
                   styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        level = .floating
        isMovableByWindowBackground = true
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        contentAspectRatio = size

        let root = PinContentView(frame: NSRect(origin: .zero, size: size))
        root.pin = self
        let iv = NSImageView(frame: root.bounds)
        iv.image = NSImage(cgImage: image, size: size)
        iv.imageScaling = .scaleAxesIndependently
        iv.autoresizingMask = [.width, .height]
        iv.unregisterDraggedTypes()
        root.addSubview(iv)

        let close = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")!, target: self, action: #selector(closePin))
        close.isBordered = false
        close.contentTintColor = .white
        close.frame = NSRect(x: 6, y: size.height - 26, width: 20, height: 20)
        close.autoresizingMask = [.maxXMargin, .minYMargin]
        close.isHidden = true
        root.closeButton = close
        let edit = NSButton(image: NSImage(systemSymbolName: "pencil.circle.fill", accessibilityDescription: "Edit")!, target: self, action: #selector(editPin))
        edit.isBordered = false
        edit.contentTintColor = .white
        edit.frame = NSRect(x: 28, y: size.height - 26, width: 20, height: 20)
        edit.autoresizingMask = [.maxXMargin, .minYMargin]
        edit.isHidden = true
        root.editButton = edit
        root.addSubview(close)
        root.addSubview(edit)

        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.drawsBackground = true
        label.backgroundColor = NSColor(white: 0, alpha: 0.6)
        label.isHidden = true
        label.frame = NSRect(x: 6, y: 6, width: 52, height: 16)
        label.alignment = .center
        root.addSubview(label)
        contentView = root
    }

    override var canBecomeKey: Bool { true }

    func zoom(by factor: CGFloat) {
        var s = scale * factor
        for snap in [0.25, 0.5, 1, 1.5, 2, 3, 4] where abs(s - snap) < 0.04 { s = snap }
        s = min(max(s, 0.1), 8)
        scale = s
        let ppp = CGFloat(session.document.pixelsPerPoint)
        let size = NSSize(width: CGFloat(image.width) / ppp * s, height: CGFloat(image.height) / ppp * s)
        let f = frame
        setFrame(NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width, height: size.height), display: true)
        label.stringValue = "\(Int((s * 100).rounded())) %"
        label.isHidden = false
        labelTimer?.invalidate()
        labelTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.label.isHidden = true } }
    }

    @objc func closePin() {
        orderOut(nil)
        PinWindow.all.removeAll { $0 === self }
    }

    @objc func editPin() {
        EditorWindowController.shared.open(session)
        closePin()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } else { super.keyDown(with: event) }
    }
}

private final class PinContentView: NSView {
    weak var pin: PinWindow?
    var closeButton: NSButton?
    var editButton: NSButton?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        if let a = area { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { closeButton?.isHidden = false; editButton?.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton?.isHidden = true; editButton?.isHidden = true }
    override func scrollWheel(with event: NSEvent) {
        MainActor.assumeIsolated { pin?.zoom(by: event.scrollingDeltaY > 0 ? 1.05 : 0.95) }
    }
    override func magnify(with event: NSEvent) { MainActor.assumeIsolated { pin?.zoom(by: 1 + event.magnification) } }
    override func rightMouseDown(with event: NSEvent) {
        let m = NSMenu()
        m.addItem(withTitle: "Copy", action: #selector(copyPin), keyEquivalent: "").target = self
        m.addItem(withTitle: "Edit", action: #selector(editPin), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Close", action: #selector(closePin), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(m, with: event, for: self)
    }
    @objc private func copyPin() { MainActor.assumeIsolated { if let p = pin { Output.copyWithToast(p.session) } } }
    @objc private func editPin() { MainActor.assumeIsolated { pin?.editPin() } }
    @objc private func closePin() { MainActor.assumeIsolated { pin?.closePin() } }
}

// MARK: Countdown

@MainActor
enum Countdown {
    /// Shows a small counter in the middle of the screen, then calls `done`.
    static func run(seconds: Int, done: @escaping () -> Void) {
        guard seconds > 0 else { done(); return }
        let screen = CaptureService.screenUnderCursor().frame
        let p = FloatingPanel(rect: NSRect(x: screen.midX - 50, y: screen.midY - 50, width: 100, height: 100), level: .statusBar)
        let v = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        v.material = .hudWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = 18
        let label = NSTextField(labelWithString: "\(seconds)")
        label.font = .monospacedDigitSystemFont(ofSize: 44, weight: .medium)
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 22, width: 100, height: 56)
        v.addSubview(label)
        p.contentView = v
        p.ignoresMouseEvents = true
        p.orderFrontRegardless()
        var left = seconds
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            MainActor.assumeIsolated {
                left -= 1
                if left <= 0 {
                    t.invalidate()
                    p.orderOut(nil)
                    // Give the window server a frame to remove the panel before capturing.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { done() }
                } else { label.stringValue = "\(left)" }
            }
        }
    }
}
