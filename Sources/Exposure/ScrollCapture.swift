import AppKit
import ApplicationServices
import ExposureCore

/// Scrolling capture at screen level: posts scroll events (automatic) or watches the user scroll (manual),
/// matches consecutive frames and stitches them into one tall image.
@MainActor
final class ScrollCapture {
    /// Set by Esc, the Done button, or (automatic mode) any user input. What was captured so far is kept.
    private var stop = false
    private var monitors: [Any] = []
    private var hud: FloatingPanel?
    private var hudLabel: NSTextField?

    static func ensureAccessibility() -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    func run(upwards: Bool) async -> Capture? {
        let manual = Prefs.scrollMode == .manual
        if !manual && !Self.ensureAccessibility() {
            Toast.show("Accessibility permission needed", detail: "Scrolling capture sends scroll events. Allow Exposure in System Settings, Privacy & Security, Accessibility.")
            return nil
        }
        let hint = manual ? "Select the area, then scroll it yourself" : "Select the area to scroll"
        guard case let .area(rect, screen, _) = await AreaSelector.select(mode: .area, hint: hint) else { return nil }
        try? await Task.sleep(nanoseconds: 120_000_000)

        showHUD(manual ? "Scroll slowly. Stops after 3 seconds without movement." : "Capturing. Press Esc or move the mouse to stop.", near: rect, screen: screen)
        defer { teardown() }
        installMonitors(manual: manual)

        let scale = screen.backingScaleFactor
        var acc = StitchAccumulator(direction: upwards ? .up : .down, maxHeight: Prefs.scrollMaxHeight)
        guard var prev = await frame(screen, rect) else { return nil }
        acc.start(with: prev.0)

        if manual {
            var idleSince = Date()
            while !stop && !acc.reachedLimit {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let f = await frame(screen, rect) else { break }
                let off = upwards ? Stitcher.findOffset(prev: f.1, next: prev.1) : Stitcher.findOffset(prev: prev.1, next: f.1)
                guard let off, off.dy > 0 else {
                    if Date().timeIntervalSince(idleSince) > 3 { break }
                    continue
                }
                let band = f.0.height - off.staticTop - off.staticBottom
                if off.dy > Int(Double(band) * 0.8) {
                    setHUD("You're scrolling too fast. Scroll back a little.")
                    continue
                }
                setHUD("Scroll slowly. Stops after 3 seconds without movement.")
                acc.append(f.0, offset: off)
                prev = f
                idleSince = Date()
            }
        } else {
            let center = CGPoint(x: screen.frame.minX + rect.midX, y: (NSScreen.screens.first?.frame.height ?? 0) - (screen.frame.maxY - rect.midY))
            CGWarpMouseCursorPosition(center)
            CGDisplayHideCursor(CGMainDisplayID())
            defer { CGDisplayShowCursor(CGMainDisplayID()) }
            try? await Task.sleep(nanoseconds: 150_000_000)
            installMonitors(manual: false)  // re-arm after the warp so it does not count as user input

            let stepPoints = max(20, Int(rect.height * 0.5))
            var zeroRuns = 0
            while !stop && !acc.reachedLimit {
                postScroll(points: stepPoints, up: upwards, at: center)
                guard let f = await stableFrame(screen, rect) else { break }
                let expected = Int(CGFloat(stepPoints) * scale)
                let off = upwards ? Stitcher.findOffset(prev: f.1, next: prev.1, expected: expected)
                                  : Stitcher.findOffset(prev: prev.1, next: f.1, expected: expected)
                guard let off else { break }
                if off.dy == 0 {
                    zeroRuns += 1
                    if zeroRuns >= 2 { break }
                    continue
                }
                zeroRuns = 0
                acc.append(f.0, offset: off)
                prev = f
                setHUD("Capturing, \(acc.height) px. Press Esc or move the mouse to stop.")
            }
        }
        guard let out = acc.assemble(), let img = out.makeImage(colorSpace: screen.colorSpace?.cgColorSpace) else { return nil }
        return Capture(image: img, scale: scale, colorSpace: img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                       displayID: CaptureService.displayID(of: screen), rect: rect, mode: "scrolling",
                       sourceApp: NSWorkspace.shared.frontmostApplication?.localizedName ?? "")
    }

    private func postScroll(points: Int, up: Bool, at p: CGPoint) {
        var amount = Int32(points)
        if !up { amount = -amount }
        if Prefs.scrollReverse { amount = -amount }
        // Pixel units scroll smoothly and are understood natively by browsers.
        let chunks = 4
        for i in 0..<chunks {
            let part = amount / Int32(chunks) + (i == chunks - 1 ? amount % Int32(chunks) : 0)
            guard let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: part, wheel2: 0, wheel3: 0) else { continue }
            ev.location = p
            ev.post(tap: .cghidEventTap)
        }
    }

    private func frame(_ screen: NSScreen, _ rect: CGRect) async -> (PixelBuffer, GrayFrame)? {
        guard let c = try? await CaptureService.shared.capture(screen: screen, rect: rect, mode: "scrolling"),
              let px = PixelBuffer(cgImage: c.image) else { return nil }
        return (px, GrayFrame(px))
    }

    /// Waits until two consecutive frames match, so smooth-scroll animations have settled.
    private func stableFrame(_ screen: NSScreen, _ rect: CGRect) async -> (PixelBuffer, GrayFrame)? {
        let wait = UInt64(45_000_000 / Prefs.scrollSpeed)
        try? await Task.sleep(nanoseconds: wait)
        guard var last = await frame(screen, rect) else { return nil }
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: wait)
            guard let f = await frame(screen, rect) else { return last }
            if let o = Stitcher.findOffset(prev: last.1, next: f.1), o.dy == 0 { return f }
            last = f
        }
        return last
    }

    // MARK: HUD and input

    private func installMonitors(manual: Bool) {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        let mask: NSEvent.EventTypeMask = manual ? [.keyDown] : [.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return }
                if e.type == .keyDown { if e.keyCode == 53 || !manual { self.stop = true }; return }
                if e.type == .mouseMoved && abs(e.deltaX) + abs(e.deltaY) < 3 { return }
                self.stop = true
            }
        }) { monitors.append(m) }
    }

    private func showHUD(_ text: String, near rect: CGRect, screen: NSScreen) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        let done = NSButton(title: "Done", target: self, action: #selector(doneClicked))
        done.bezelStyle = .rounded
        done.controlSize = .small
        let row = NSStackView(views: [label, done])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 8)
        row.spacing = 10
        let v = NSVisualEffectView()
        v.material = .popover
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = 9
        v.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: v.leadingAnchor), row.trailingAnchor.constraint(equalTo: v.trailingAnchor),
                                     row.topAnchor.constraint(equalTo: v.topAnchor), row.bottomAnchor.constraint(equalTo: v.bottomAnchor)])
        let size = NSSize(width: max(row.fittingSize.width, 360), height: row.fittingSize.height)
        // Below the area if there is room, else above; never over the captured region.
        var y = screen.frame.maxY - rect.maxY - size.height - 10
        if y < screen.frame.minY + 10 { y = screen.frame.maxY - rect.minY + 10 }
        y = min(y, screen.frame.maxY - size.height - 30)
        let x = screen.frame.minX + rect.midX - size.width / 2
        let p = FloatingPanel(rect: NSRect(x: x, y: y, width: size.width, height: size.height), level: .statusBar)
        p.contentView = v
        p.orderFrontRegardless()
        hud = p
        hudLabel = label
    }

    private func setHUD(_ s: String) { hudLabel?.stringValue = s }

    @objc private func doneClicked() { stop = true }

    private func teardown() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        hud?.orderOut(nil)
        hud = nil
    }
}

/// Window captures: the four background styles.
@MainActor
enum WindowCompositor {
    static func compose(_ image: CGImage, style: WindowBackground, screen: NSScreen, scale: CGFloat) -> CGImage {
        switch style {
        case .trimShadow, .transparent: return image
        case .solid, .wallpaper:
            let w = CGFloat(image.width), h = CGFloat(image.height)
            let padX = (max(w, h) * 0.06).rounded(), padY = (padX * 0.9).rounded()
            let size = CGSize(width: w + padX * 2, height: h + padY * 2)
            guard let ctx = ImageUtil.flippedContext(width: Int(size.width), height: Int(size.height), space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!) else { return image }
            let full = CGRect(origin: .zero, size: size)
            if style == .wallpaper, let url = NSWorkspace.shared.desktopImageURL(for: screen),
               let ns = NSImage(contentsOf: url), let wp = ImageUtil.cgImage(from: ns) {
                // Aspect-fill the wallpaper.
                let s = max(size.width / CGFloat(wp.width), size.height / CGFloat(wp.height))
                let dw = CGFloat(wp.width) * s, dh = CGFloat(wp.height) * s
                ctx.interpolationQuality = .high
                ImageUtil.draw(wp, in: CGRect(x: (size.width - dw) / 2, y: (size.height - dh) / 2, width: dw, height: dh), ctx: ctx)
            } else {
                ctx.setFillColor(RGBAColor(Prefs.windowSolidColor).cgColor)
                ctx.fill(full)
            }
            ImageUtil.draw(image, in: CGRect(x: padX, y: padY, width: w, height: h), ctx: ctx)
            return ctx.makeImage() ?? image
        }
    }
}
