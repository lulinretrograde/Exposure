import AppKit
import ExposureCore

/// The editor is a single reusable window, created at launch and kept hidden, so a capture only needs `orderFront`.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, CanvasDelegate, NSMenuItemValidation {
    static let shared = EditorWindowController()

    let canvas = CanvasView()
    private(set) var session: ShotSession?
    private let statusLeft = NSTextField(labelWithString: "")
    private let statusRight = NSButton(title: "", target: nil, action: nil)
    private let sizeButton = NSButton(title: "", target: nil, action: nil)
    private var toolControl: NSSegmentedControl!
    private var colorButton: NSPopUpButton!
    private var widthButton: NSPopUpButton!
    private var styleButton: NSPopUpButton!

    private init() {
        guard FrontEnd.shared == nil else {
            // The other front end makes the window and hands it over with `adopt`.
            super.init(window: nil)
            canvas.delegate = self
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Exposure"
        w.titleVisibility = .hidden
        w.minSize = NSSize(width: 640, height: 400)
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("EditorWindow")
        w.tabbingMode = .disallowed
        super.init(window: w)
        w.delegate = self
        buildContent()
        buildToolbar()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The other front end has put the window on screen: take the keyboard, as the canvas owns all editor keys.
    func windowShown() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
        Signposts.editorShown()
    }

    /// Uses a window made elsewhere, with the canvas already inside it.
    func adopt(_ w: NSWindow) {
        window = w
        w.titleVisibility = .hidden
        // It exists from launch on, hidden, and would be listed before there is anything in it.
        w.isExcludedFromWindowsMenu = true
        w.setFrameAutosaveName("EditorWindow")
    }

    /// The close button of an adopted window. It is only hidden, so the next capture shows it at once.
    func hideAdopted() {
        window?.orderOut(nil)
        windowWillClose(Notification(name: NSWindow.willCloseNotification))
    }

    // MARK: Layout

    private func buildContent() {
        guard let w = window else { return }
        let root = NSView()
        canvas.delegate = self
        canvas.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(canvas)

        let bar = NSVisualEffectView()
        bar.material = .titlebar
        bar.blendingMode = .withinWindow
        bar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(sep)

        statusLeft.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLeft.textColor = .secondaryLabelColor
        statusLeft.lineBreakMode = .byTruncatingTail
        statusLeft.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for b in [statusRight, sizeButton] {
            b.isBordered = false
            b.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            b.contentTintColor = .secondaryLabelColor
            b.target = self
        }
        statusRight.action = #selector(toggleContrast)
        statusRight.toolTip = "Contrast of the selection. Click to switch between WCAG 2.0 and APCA."
        sizeButton.action = #selector(resizeImage(_:))
        sizeButton.toolTip = "Image size. Click to resize."
        let stack = NSStackView(views: [statusLeft, NSView(), statusRight, sizeButton])
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)

        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor), canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor), canvas.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor), bar.heightAnchor.constraint(equalToConstant: 26),
            sep.topAnchor.constraint(equalTo: bar.topAnchor), sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor), sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor), stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bar.topAnchor), stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        w.contentView = root
    }

    private enum Item {
        static let tools = NSToolbarItem.Identifier("tools")
        static let color = NSToolbarItem.Identifier("color")
        static let width = NSToolbarItem.Identifier("width")
        static let style = NSToolbarItem.Identifier("style")
        static let ocr = NSToolbarItem.Identifier("ocr")
        static let pin = NSToolbarItem.Identifier("pin")
        static let upload = NSToolbarItem.Identifier("upload")
        static let share = NSToolbarItem.Identifier("share")
        static let copy = NSToolbarItem.Identifier("copy")
        static let save = NSToolbarItem.Identifier("save")
        static let backdrop = NSToolbarItem.Identifier("backdrop")
    }

    private func buildToolbar() {
        let tb = NSToolbar(identifier: "EditorToolbar")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = true
        tb.autosavesConfiguration = true
        window?.toolbar = tb
        window?.toolbarStyle = .unified
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Item.tools, Item.color, Item.width, Item.style, .flexibleSpace, Item.ocr, Item.backdrop, Item.pin, Item.upload, Item.share, Item.copy, Item.save]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Item.tools:
            let images = Tool.allCases.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.title)! }
            let seg = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(toolChanged(_:)))
            for (i, t) in Tool.allCases.enumerated() {
                let key = KeyBindings.tools.first { $0.0 == t }?.1 ?? ""
                seg.setToolTip("\(t.title) (\(key))", forSegment: i)
            }
            seg.selectedSegment = 0
            toolControl = seg
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = seg
            item.label = "Tools"
            return item
        case Item.color:
            let p = NSPopUpButton(frame: .zero, pullsDown: true)
            p.bezelStyle = .texturedRounded
            p.menu = colorMenu()
            colorButton = p
            updateColorButton()
            return wrap(p, id: id, label: "Colour")
        case Item.width:
            let p = NSPopUpButton(frame: .zero, pullsDown: false)
            p.bezelStyle = .texturedRounded
            for (title, v) in [("Thin", 2.0), ("Regular", 4.0), ("Bold", 6.0), ("Heavy", 9.0)] {
                p.addItem(withTitle: title)
                p.lastItem?.representedObject = v
            }
            p.target = self
            p.action = #selector(widthChanged(_:))
            widthButton = p
            selectWidth(Prefs.strokeWidth)
            return wrap(p, id: id, label: "Weight")
        case Item.style:
            let p = NSPopUpButton(frame: .zero, pullsDown: true)
            p.bezelStyle = .texturedRounded
            styleButton = p
            rebuildStyleMenu()
            return wrap(p, id: id, label: "Style")
        case Item.ocr: return button(id, "text.viewfinder", "Copy Text", #selector(ocr(_:)))
        case Item.pin: return button(id, "pin", "Pin", #selector(pin(_:)))
        case Item.upload: return button(id, "icloud.and.arrow.up", "Upload", #selector(upload(_:)))
        case Item.copy: return button(id, "doc.on.doc", "Copy", #selector(copyImage(_:)))
        case Item.save: return button(id, "square.and.arrow.down", "Save", #selector(save(_:)))
        case Item.backdrop: return button(id, "rectangle.inset.filled", "Background", #selector(showBackdrop(_:)))
        case Item.share:
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            item.delegate = self
            item.label = "Share"
            return item
        default: return nil
        }
    }

    private func wrap(_ v: NSView, id: NSToolbarItem.Identifier, label: String) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = v
        item.label = label
        return item
    }

    private func button(_ id: NSToolbarItem.Identifier, _ symbol: String, _ label: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.toolTip = label
        item.target = self
        item.action = action
        item.isBordered = true
        return item
    }

    private static let colorNames = ["Red", "Orange", "Yellow", "Green", "Blue", "Grey", "Black", "White"]

    private func swatch(_ c: RGBAColor, size: CGFloat = 14) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            NSColor(cgColor: c.cgColor)?.setFill()
            let p = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            p.fill()
            NSColor.separatorColor.setStroke()
            p.lineWidth = 1
            p.stroke()
            return true
        }
    }

    private func colorMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: "", action: nil, keyEquivalent: "")
        for (i, c) in RGBAColor.palette.enumerated() {
            let item = NSMenuItem(title: Self.colorNames[i], action: #selector(colorChosen(_:)), keyEquivalent: "")
            item.image = swatch(c)
            item.tag = i
            item.target = self
            m.addItem(item)
        }
        m.addItem(.separator())
        let custom = NSMenuItem(title: "Other…", action: #selector(customColor(_:)), keyEquivalent: "")
        custom.target = self
        m.addItem(custom)
        return m
    }

    private func updateColorButton() {
        let c = canvas.selectedAnnotation?.color ?? canvas.customColor ?? RGBAColor.palette[min(max(Prefs.colorIndex, 0), 7)]
        colorButton?.item(at: 0)?.image = swatch(c, size: 16)
    }

    private func selectWidth(_ w: Double) {
        guard let p = widthButton else { return }
        let best = p.itemArray.min { abs(($0.representedObject as? Double ?? 0) - w) < abs(($1.representedObject as? Double ?? 0) - w) }
        p.select(best)
    }

    private func rebuildStyleMenu() {
        guard let p = styleButton else { return }
        let m = NSMenu()
        m.addItem(withTitle: "", action: nil, keyEquivalent: "").image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Style")
        let a = canvas.selectedAnnotation
        let fill = a?.fill ?? .outline
        for (title, f) in [("Outline", FillMode.outline), ("Filled", .filled), ("Translucent fill", .translucent)] {
            let item = NSMenuItem(title: title, action: #selector(fillChosen(_:)), keyEquivalent: "")
            item.representedObject = f.rawValue
            item.state = fill == f ? .on : .off
            item.target = self
            m.addItem(item)
        }
        m.addItem(.separator())
        let dashed = NSMenuItem(title: "Dashed", action: #selector(toggleDashed(_:)), keyEquivalent: "")
        dashed.state = (a?.dashed ?? false) ? .on : .off
        dashed.target = self
        m.addItem(dashed)
        let hand = NSMenuItem(title: "Hand-drawn", action: #selector(toggleHandDrawn(_:)), keyEquivalent: "")
        hand.state = (a.map { $0.handDrawnSeed != nil } ?? Prefs.handDrawn) ? .on : .off
        hand.target = self
        m.addItem(hand)
        p.menu = m
    }

    // MARK: Opening

    func open(_ s: ShotSession) {
        if let current = session, current !== s { HistoryStore.shared.store(current) }
        session = s
        canvas.session = s
        window?.title = s.document.sourceApp.isEmpty ? "Exposure" : s.document.sourceApp
        showAndFit()
    }

    func showAndFit() {
        guard let w = window else { return }
        if let f = FrontEnd.shared {
            Activation.windowOpened()
            // The canvas may not have a size yet; it fits itself once it gets one.
            canvas.fitWhenSized()
            f.send("editor")
            canvasSelectionChanged(canvas)
            return
        }
        Activation.windowOpened()
        if !w.isVisible {
            let screen = CaptureService.screenUnderCursor()
            if !screen.frame.intersects(w.frame) || w.frame.width < 100 {
                w.setFrame(NSRect(x: screen.visibleFrame.midX - 550, y: screen.visibleFrame.midY - 380, width: 1100, height: 760), display: false)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(canvas)
        Signposts.editorShown()
        canvas.layoutSubtreeIfNeeded()
        canvas.zoomToDefault()
        canvasSelectionChanged(canvas)
        canvasStatusChanged(canvas)
    }

    func reopen() {
        if session != nil { showAndFit() } else if let s = HistoryStore.shared.step(-1, from: nil) { open(s) }
    }

    /// "Quick in, quick out": after copy/save the editor gets out of the way.
    private func finish() {
        if let s = session { HistoryStore.shared.store(s) }
        window?.orderOut(nil)
        Activation.windowClosed()
    }

    func storeIfVisible() { if window?.isVisible == true, let s = session { HistoryStore.shared.store(s) } }

    func windowWillClose(_ notification: Notification) {
        if let s = session { HistoryStore.shared.store(s) }
        Activation.windowClosed()
    }

    // MARK: CanvasDelegate

    func canvasStatusChanged(_ c: CanvasView) {
        guard let s = session else { return }
        var parts: [String] = []
        if let p = c.cursorImage {
            let x = Int(floor(p.x)), y = Int(floor(p.y))
            parts.append("\(x), \(y)")
            if s.pixels.contains(x, y) {
                let col = s.pixels.pixel(x, y)
                parts.append("\(ColorMath.hex(col))  rgb(\(col.r), \(col.g), \(col.b))  \(ColorMath.oklch(col).css)")
            }
        }
        if let m = c.marquee { parts.append("Selection \(c.sizeLabel(m.width, m.height))") }
        parts.append("\(Int(c.zoomPercent.rounded())) %")
        if let f = FrontEnd.shared {
            f.send("status", json: ["left": parts.joined(separator: "     "), "size": "\(Int(s.imageSize.width)) × \(Int(s.imageSize.height))",
                                    "contrast": c.marquee.flatMap { c.contrastText(for: $0) } ?? ""])
            return
        }
        statusLeft.stringValue = parts.joined(separator: "     ")
        let size = s.imageSize
        sizeButton.title = "\(Int(size.width)) × \(Int(size.height))"
        if let m = c.marquee, let t = c.contrastText(for: m) { statusRight.title = t; statusRight.isHidden = false } else { statusRight.isHidden = true }
    }

    func canvasSelectionChanged(_ c: CanvasView) {
        if let f = FrontEnd.shared {
            let a = c.selectedAnnotation
            let color = a?.color ?? c.customColor ?? RGBAColor.palette[min(max(Prefs.colorIndex, 0), 7)]
            f.send("tools", json: [
                "tool": c.tool.rawValue, "color": Self.hex(color), "width": a?.strokeWidth ?? Prefs.strokeWidth,
                "fill": (a?.fill ?? .outline).rawValue, "dashed": a?.dashed ?? false,
                "hand": a.map { $0.handDrawnSeed != nil } ?? Prefs.handDrawn, "object": a != nil,
            ])
            canvasStatusChanged(c)
            return
        }
        if let seg = toolControl, let i = Tool.allCases.firstIndex(of: c.tool) { seg.selectedSegment = i }
        updateColorButton()
        if let a = c.selectedAnnotation { selectWidth(a.strokeWidth) } else { selectWidth(Prefs.strokeWidth) }
        rebuildStyleMenu()
        canvasStatusChanged(c)
    }

    func canvas(_ c: CanvasView, toast: String) { Toast.show(toast, detail: nil) }

    func canvas(_ c: CanvasView, perform action: EditorAction) {
        guard let s = session else { return }
        switch action {
        case .copy: copyImage(nil)
        case .save: save(nil)
        case .saveAs: saveAs(nil)
        case .ocr: ocr(nil)
        case .pin: pin(nil)
        case .upload: upload(nil)
        case .help: HelpOverlay.shared.toggle(over: window)
        case .crop:
            guard let m = c.marquee else { return }
            if s.hasOverlays { askRasterize(); return }
            s.edit { $0.crop(to: m) }
            c.marquee = nil
            c.zoomToFit()
        case let .pixelate(textOnly):
            guard let m = c.marquee else { return }
            if s.hasOverlays { askRasterize(); return }
            if textOnly {
                Task { @MainActor in
                    let rects = await TextRecognition.textRects(s.base, in: m)
                    guard !rects.isEmpty else { Toast.show("No text found in the selection", detail: nil); return }
                    s.edit { $0.applyPixels { p in for r in rects { Redaction.pixelate(&p, r, block: max(4, r.height / 3)) } } }
                }
            } else {
                s.edit { $0.applyPixels { Redaction.pixelate(&$0, m) } }
            }
        case let .erase(textOnly):
            guard let m = c.marquee else { return }
            if s.hasOverlays { askRasterize(); return }
            if textOnly {
                Task { @MainActor in
                    let rects = await TextRecognition.textRects(s.base, in: m)
                    guard !rects.isEmpty else { Toast.show("No text found in the selection", detail: nil); return }
                    s.edit { $0.applyPixels { p in for r in rects { Redaction.fillWithSurrounding(&p, r) } } }
                }
            } else {
                s.edit { $0.applyPixels { Redaction.erase(&$0, m) } }
            }
        case .escape:
            switch Prefs.escAction {
            case .copy: copyImage(nil)
            case .save: save(nil)
            case .copyAndSave:
                guard let folder = Output.chooseFolderIfNeeded() else { return }
                finish()
                Task {
                    let copied = await Output.copy(s)
                    guard let u = await Output.save(s, to: folder) else { return }
                    Toast.show(copied ? "Copied and saved" : "Saved", detail: u.lastPathComponent)
                }
            case .close: finish()
            }
        }
    }

    private func askRasterize() {
        let a = NSAlert()
        a.messageText = "Merge overlays first?"
        a.informativeText = "Cropping, pixelating and erasing work on the base image. Merge the pasted images and annotations into it to continue."
        a.addButton(withTitle: "Merge")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { rasterize(nil) }
    }

    // MARK: Actions

    @objc func toolChanged(_ sender: NSSegmentedControl) { canvas.tool = Tool.allCases[sender.selectedSegment]; canvas.selectedID = nil }

    @objc func colorChosen(_ sender: NSMenuItem) {
        Prefs.colorIndex = sender.tag
        canvas.customColor = nil
        canvas.applyStyle(color: RGBAColor.palette[sender.tag])
        updateColorButton()
    }

    @objc func customColor(_ sender: Any?) {
        let panel = NSColorPanel.shared
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        panel.showsAlpha = false
        panel.orderFront(nil)
    }

    @objc func colorPanelChanged(_ sender: NSColorPanel) {
        guard let c = sender.color.usingColorSpace(.sRGB) else { return }
        let rgba = RGBAColor(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
        canvas.customColor = rgba
        canvas.applyStyle(color: rgba)
        updateColorButton()
    }

    @objc func widthChanged(_ sender: NSPopUpButton) {
        if let w = sender.selectedItem?.representedObject as? Double { setWidth(w) }
    }

    func setWidth(_ w: Double) {
        Prefs.strokeWidth = w
        canvas.applyStyle(width: w)
    }

    static func hex(_ c: RGBAColor) -> String { NSColor(cgColor: c.cgColor)?.hexString.lowercased() ?? "#000000" }

    func setColor(hex: String) {
        guard let c = ColorMath.parseHex(hex) else { return }
        let rgba = RGBAColor(Double(c.r) / 255, Double(c.g) / 255, Double(c.b) / 255)
        if let i = RGBAColor.palette.firstIndex(where: { Self.hex($0) == Self.hex(rgba) }) {
            Prefs.colorIndex = i
            canvas.customColor = nil
            canvas.applyStyle(color: RGBAColor.palette[i])
        } else {
            canvas.customColor = rgba
            canvas.applyStyle(color: rgba)
        }
    }

    @objc func share(_ sender: Any?) {
        guard let s = session, let url = Output.temporaryFile(s) else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: NSRect(x: canvas.bounds.maxX - 40, y: 0, width: 1, height: 1), of: canvas, preferredEdge: .minY)
    }

    @objc func fillChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let f = FillMode(rawValue: raw) else { return }
        canvas.applyStyle(fill: f)
        rebuildStyleMenu()
    }

    @objc func toggleDashed(_ sender: Any?) {
        canvas.applyStyle(dashed: !(canvas.selectedAnnotation?.dashed ?? false))
        rebuildStyleMenu()
    }

    @objc func toggleHandDrawn(_ sender: Any?) {
        if let a = canvas.selectedAnnotation { canvas.applyStyle(handDrawn: a.handDrawnSeed == nil) } else { Prefs.handDrawn.toggle() }
        rebuildStyleMenu()
    }

    @objc func rerollHandDrawn(_ sender: Any?) { canvas.rerollHandDrawn() }

    @objc func copyImage(_ sender: Any?) {
        guard let s = session else { return }
        Output.copyWithToast(s)
        finish()
    }

    @objc func save(_ sender: Any?) {
        guard let s = session else { return }
        guard let folder = Output.chooseFolderIfNeeded() else { return }
        finish()
        Task { savedToast(await Output.save(s, to: folder)) }
    }

    @objc func saveAs(_ sender: Any?) {
        guard let s = session else { return }
        guard let url = Output.chooseFile(for: s) else { return }
        finish()
        Task { savedToast(await Output.save(s, as: url)) }
    }

    private func savedToast(_ url: URL?) {
        guard let url else { return }
        Toast.show("Saved", detail: url.lastPathComponent, action: ("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([url]) }))
    }

    @objc func printImage(_ sender: Any?) { if let s = session { Output.print(s) } }
    @objc func openWith(_ sender: Any?) { if let s = session { Output.openWith(s) } }

    @objc func ocr(_ sender: Any?) {
        guard let s = session else { return }
        let image: CGImage?
        if let m = canvas.marquee { image = s.base.cropping(to: m.cgRect) } else { image = Renderer.render(s, includeBackdrop: false) }
        guard let img = image else { return }
        Task { await TextRecognition.copyText(from: img) }
    }

    @objc func pin(_ sender: Any?) {
        guard let s = session else { return }
        if let m = canvas.marquee, let full = Renderer.render(s, includeBackdrop: false) {
            let off = s.document.contentRect.origin
            if let crop = full.cropping(to: m.cgRect.offsetBy(dx: -off.x, dy: -off.y)) { PinWindow.show(s, image: crop); return }
        }
        PinWindow.show(s)
    }

    @objc func upload(_ sender: Any?) { if let s = session { Output.upload(s) } }

    @objc func undo(_ sender: Any?) { session?.undo() }
    @objc func redo(_ sender: Any?) { session?.redo() }

    @objc func paste(_ sender: Any?) {
        guard let ns = NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.first as? NSImage, let img = ImageUtil.cgImage(from: ns) else { return }
        canvas.pasteImage(img)
    }

    @objc func duplicate(_ sender: Any?) { canvas.duplicateSelected() }
    @objc func delete(_ sender: Any?) {
        if let id = canvas.selectedID { session?.edit { s in s.document.annotations.removeAll { $0.id == id } } }
    }
    override func selectAll(_ sender: Any?) {
        guard let s = session else { return }
        canvas.marquee = IntRect(x: 0, y: 0, width: s.base.width, height: s.base.height)
        canvas.layoutMarqueeBar()
    }

    @objc func zoomIn(_ sender: Any?) { canvas.zoomStep(1) }
    @objc func zoomOut(_ sender: Any?) { canvas.zoomStep(-1) }
    @objc func zoomActual(_ sender: Any?) { canvas.zoomActual() }
    @objc func zoomFit(_ sender: Any?) { canvas.zoomToFit() }
    @objc func zoomSelection(_ sender: Any?) { canvas.zoomToSelection() }
    @objc func toggleContrast() { canvas.toggleContrastMode(); canvasStatusChanged(canvas) }
    @objc func togglePoints(_ sender: Any?) { Prefs.showPoints.toggle(); canvas.needsDisplay = true; canvasStatusChanged(canvas) }
    @objc func toggleSnapping(_ sender: Any?) { Prefs.snapping.toggle() }
    @objc func showHelp(_ sender: Any?) { HelpOverlay.shared.toggle(over: window) }

    @objc func rotateRight(_ sender: Any?) { session?.edit { $0.rotate(clockwise: true) }; canvas.marquee = nil; canvas.zoomToFit() }
    @objc func rotateLeft(_ sender: Any?) { session?.edit { $0.rotate(clockwise: false) }; canvas.marquee = nil; canvas.zoomToFit() }
    @objc func rasterize(_ sender: Any?) { session?.edit { $0.rasterize() }; canvas.zoomToFit() }

    @objc func previousShot(_ sender: Any?) {
        if let s = HistoryStore.shared.step(-1, from: session?.document.id) { open(s) } else { NSSound.beep() }
    }
    @objc func nextShot(_ sender: Any?) {
        if let s = HistoryStore.shared.step(1, from: session?.document.id) { open(s) } else { NSSound.beep() }
    }

    @objc func resizeImage(_ sender: Any?) {
        guard let s = session else { return }
        let w0 = s.base.width, h0 = s.base.height
        let a = NSAlert()
        a.messageText = "Resize image"
        a.informativeText = "Resizing changes the pixels of the image. Annotations are scaled with it."
        let wf = NSTextField(string: "\(w0)"), hf = NSTextField(string: "\(h0)")
        let pct = NSTextField(string: "100")
        for f in [wf, hf, pct] { f.alignment = .right; f.widthAnchor.constraint(equalToConstant: 70).isActive = true }
        let grid = NSGridView(views: [[NSTextField(labelWithString: "Width:"), wf, NSTextField(labelWithString: "px")],
                                      [NSTextField(labelWithString: "Height:"), hf, NSTextField(labelWithString: "px")],
                                      [NSTextField(labelWithString: "Scale:"), pct, NSTextField(labelWithString: "%")]])
        grid.column(at: 0).xPlacement = .trailing
        grid.frame = NSRect(x: 0, y: 0, width: 220, height: 84)
        let linker = AspectLinker(w: wf, h: hf, pct: pct, w0: w0, h0: h0)
        wf.delegate = linker; hf.delegate = linker; pct.delegate = linker
        a.accessoryView = grid
        a.addButton(withTitle: "Resize")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let w = max(1, Int(wf.stringValue) ?? w0), h = max(1, Int(hf.stringValue) ?? h0)
        guard w != w0 || h != h0 else { return }
        s.edit { $0.resize(to: CGSize(width: w, height: h)) }
        canvas.marquee = nil
        canvas.zoomToFit()
        withExtendedLifetime(linker) {}
    }

    @objc func showBackdrop(_ sender: Any?) {
        guard let s = session else { return }
        let vc = BackdropController(session: s) { [weak self] in self?.canvas.zoomToFit() }
        let pop = NSPopover()
        pop.contentViewController = vc
        pop.behavior = .transient
        if let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == Item.backdrop }), let v = item.value(forKey: "_view") as? NSView ?? nil {
            pop.show(relativeTo: v.bounds, of: v, preferredEdge: .maxY)
        } else {
            pop.show(relativeTo: NSRect(x: canvas.bounds.maxX - 40, y: 0, width: 1, height: 1), of: canvas, preferredEdge: .minY)
        }
    }

    @objc func beforeAfterGIF(_ sender: Any?) {
        guard let s = session else { return }
        guard s.hasOverlays else {
            Toast.show("Paste the after image first", detail: "Paste a second image with Command-V, line it up (press 5 for half opacity), then export the GIF.")
            return
        }
        let p = NSSavePanel()
        p.allowedContentTypes = [.gif]
        p.nameFieldStringValue = "Before and after.gif"
        guard p.runModal() == .OK, let url = p.url else { return }
        if !Renderer.beforeAfterGIF(s, to: url) { NSSound.beep() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let s = session, window?.isVisible == true else { return false }
        switch item.action {
        case #selector(undo(_:)): return s.canUndo
        case #selector(redo(_:)): return s.canRedo
        case #selector(togglePoints(_:)): item.state = Prefs.showPoints ? .on : .off
        case #selector(toggleSnapping(_:)): item.state = Prefs.snapping ? .on : .off
        case #selector(toggleHandDrawn(_:)):
            item.state = (canvas.selectedAnnotation.map { $0.handDrawnSeed != nil } ?? Prefs.handDrawn) ? .on : .off
        case #selector(duplicate(_:)), #selector(delete(_:)), #selector(rerollHandDrawn(_:)): return canvas.selectedID != nil
        case #selector(zoomSelection(_:)): return canvas.marquee != nil || canvas.selectedID != nil
        case #selector(beforeAfterGIF(_:)), #selector(rasterize(_:)): return s.hasOverlays || !s.document.annotations.isEmpty
        default: break
        }
        return true
    }
}

extension EditorWindowController: NSSharingServicePickerToolbarItemDelegate {
    nonisolated func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        MainActor.assumeIsolated {
            guard let s = session, let url = Output.temporaryFile(s) else { return [] }
            return [url]
        }
    }
}

/// Keeps width, height and percentage in step in the resize dialog.
private final class AspectLinker: NSObject, NSTextFieldDelegate {
    let w: NSTextField, h: NSTextField, pct: NSTextField
    let w0: Int, h0: Int
    init(w: NSTextField, h: NSTextField, pct: NSTextField, w0: Int, h0: Int) { self.w = w; self.h = h; self.pct = pct; self.w0 = w0; self.h0 = h0 }

    func controlTextDidChange(_ n: Notification) {
        guard let f = n.object as? NSTextField else { return }
        let ratio = Double(h0) / Double(max(w0, 1))
        if f === w, let v = Double(w.stringValue) {
            h.stringValue = "\(Int((v * ratio).rounded()))"; pct.stringValue = "\(Int((v / Double(w0) * 100).rounded()))"
        } else if f === h, let v = Double(h.stringValue) {
            w.stringValue = "\(Int((v / ratio).rounded()))"; pct.stringValue = "\(Int((v / Double(h0) * 100).rounded()))"
        } else if f === pct, let v = Double(pct.stringValue) {
            w.stringValue = "\(Int((Double(w0) * v / 100).rounded()))"; h.stringValue = "\(Int((Double(h0) * v / 100).rounded()))"
        }
    }
}

/// Popover for the plain background: on/off, colour, padding, corners, shadow, aspect.
@MainActor
final class BackdropController: NSViewController {
    let session: ShotSession
    let changed: () -> Void

    init(session: ShotSession, changed: @escaping () -> Void) {
        self.session = session
        self.changed = changed
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var b: Backdrop { session.document.backdrop ?? Backdrop.presets[0] }

    override func loadView() {
        let on = NSSwitch()
        on.state = session.document.backdrop == nil ? .off : .on
        on.target = self
        on.action = #selector(toggle(_:))

        let swatches = NSStackView()
        swatches.spacing = 6
        for (i, p) in Backdrop.presets.enumerated() {
            let btn = NSButton(image: NSImage(size: NSSize(width: 20, height: 20), flipped: false) { r in
                NSColor(cgColor: p.color.cgColor)?.setFill()
                let path = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
                path.fill()
                NSColor.separatorColor.setStroke()
                path.stroke()
                return true
            }, target: self, action: #selector(preset(_:)))
            btn.isBordered = false
            btn.tag = i
            swatches.addArrangedSubview(btn)
        }
        let well = NSColorWell(style: .minimal)
        well.color = NSColor(cgColor: b.color.cgColor) ?? .white
        well.target = self
        well.action = #selector(colorChanged(_:))
        swatches.addArrangedSubview(well)

        func slider(_ v: Double, _ max: Double, _ sel: Selector) -> NSSlider {
            let s = NSSlider(value: v, minValue: 0, maxValue: max, target: self, action: sel)
            s.widthAnchor.constraint(equalToConstant: 160).isActive = true
            return s
        }
        let aspect = NSPopUpButton()
        for a in Backdrop.Aspect.allCases { aspect.addItem(withTitle: a == .free ? "Fit to image" : a.rawValue) }
        aspect.selectItem(at: Backdrop.Aspect.allCases.firstIndex(of: b.aspect) ?? 0)
        aspect.target = self
        aspect.action = #selector(aspectChanged(_:))

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Background"), on],
            [NSTextField(labelWithString: "Colour"), swatches],
            [NSTextField(labelWithString: "Padding"), slider(b.padding, 200, #selector(padding(_:)))],
            [NSTextField(labelWithString: "Corners"), slider(b.cornerRadius, 40, #selector(corners(_:)))],
            [NSTextField(labelWithString: "Shadow"), slider(b.shadowOpacity, 0.8, #selector(shadow(_:)))],
            [NSTextField(labelWithString: "Size"), aspect],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        let container = NSView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            grid.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
        ])
        view = container
    }

    private func update(_ body: (inout Backdrop) -> Void) {
        var nb = b
        body(&nb)
        session.edit { $0.document.backdrop = nb }
        changed()
    }

    @objc func toggle(_ s: NSSwitch) {
        if s.state == .on { update { _ in } } else { session.edit { $0.document.backdrop = nil }; changed() }
    }
    @objc func preset(_ s: NSButton) { update { $0.color = Backdrop.presets[s.tag].color } }
    @objc func colorChanged(_ w: NSColorWell) {
        guard let c = w.color.usingColorSpace(.sRGB) else { return }
        update { $0.color = RGBAColor(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)) }
    }
    @objc func padding(_ s: NSSlider) { update { $0.padding = s.doubleValue.rounded() } }
    @objc func corners(_ s: NSSlider) { update { $0.cornerRadius = s.doubleValue.rounded() } }
    @objc func shadow(_ s: NSSlider) { update { $0.shadowOpacity = s.doubleValue } }
    @objc func aspectChanged(_ p: NSPopUpButton) { update { $0.aspect = Backdrop.Aspect.allCases[p.indexOfSelectedItem] } }
}
