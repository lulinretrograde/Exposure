import AppKit
import Carbon.HIToolbox
import ExposureCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?
    private var statusItem: NSStatusItem?

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        Prefs.registerDefaults()
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenu.build()
        updateStatusItem()
        registerHotkeys()
        NotificationCenter.default.addObserver(forName: .hotkeysChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppDelegate.shared?.registerHotkeys()
                AppDelegate.shared?.updateStatusItem()
            }
        }
        // Warm up: shareable content and the editor window exist before the first hotkey press.
        _ = EditorWindowController.shared
        Task { await CaptureService.shared.refresh() }
        if !CGPreflightScreenCaptureAccess() { _ = Permissions.ensureScreenRecording() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { SettingsWindow.show() }
        return true
    }

    /// A copy, save or history write that is still running finishes before the app goes away.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        EditorWindowController.shared.storeIfVisible()
        func finishWhenDone() {
            HistoryStore.shared.whenIdle {
                if Output.isBusy { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: finishWhenDone) } else {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
        }
        finishWhenDone()
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.pathExtension.lowercased() == "sxcu" {
                do {
                    let u = try UploadService.shared.importSXCU(url)
                    Toast.show("Uploader added", detail: u.displayName, action: ("Settings", { SettingsWindow.show(tab: .destinations) }))
                } catch { Toast.show("Could not import uploader", detail: error.localizedDescription) }
            } else {
                CaptureCoordinator.shared.open(file: url)
            }
        }
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: s), let cmd = URLCommand.parse(url) else { return }
        CaptureCoordinator.shared.handle(cmd)
    }

    func registerHotkeys() {
        HotkeyCenter.shared.registerAll { action in
            MainActor.assumeIsolated { CaptureCoordinator.shared.perform(action) }
        }
    }

    /// Regular app (Dock icon, menu bar) only while one of our windows is open.
    func updateActivationPolicy(editorVisible: Bool) {
        if editorVisible {
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            return
        }
        DispatchQueue.main.async {
            let visible = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
            if !visible { NSApp.setActivationPolicy(.accessory) }
        }
    }

    // MARK: Status item

    func updateStatusItem() {
        if Prefs.hideMenuIcon {
            if let s = statusItem { NSStatusBar.system.removeStatusItem(s); statusItem = nil }
            return
        }
        if statusItem == nil {
            let s = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Exposure")
            img?.isTemplate = true
            s.button?.image = img
            statusItem = s
        }
        let m = NSMenu()
        m.delegate = self
        statusItem?.menu = m
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        menu.removeAllItems()
        func add(_ title: String, _ action: HotkeyAction?, _ sel: Selector? = nil) {
            let item = NSMenuItem(title: title, action: sel ?? #selector(runAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action?.rawValue
            if let a = action, let sc = a.shortcut { Self.apply(sc, to: item) }
            menu.addItem(item)
        }
        add("Capture Area", .area)
        add("Capture Fullscreen", .fullscreen)
        add("Capture Window", .window)
        add("Capture Scrolling", .scrolling)
        add("Capture Scrolling Upwards", .scrollingReverse)
        add("Repeat Last Area", .repeatArea)
        add("Capture in 3 Seconds", .delayed)
        menu.addItem(.separator())
        add("Capture Text", .ocr)
        menu.addItem(.separator())
        add("Open from Clipboard", .loadClipboard)
        add("Open File…", .loadFile)
        add("Reopen Last Capture", nil, #selector(reopen))
        menu.addItem(.separator())
        add("History…", nil, #selector(showHistory))
        let up = NSMenuItem(title: "Upload Destination", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let svc = UploadService.shared
        let none = NSMenuItem(title: "None", action: #selector(chooseDestination(_:)), keyEquivalent: "")
        none.target = self
        none.state = svc.destination == nil ? .on : .off
        sub.addItem(none)
        let s3 = NSMenuItem(title: svc.name(of: .s3), action: #selector(chooseDestination(_:)), keyEquivalent: "")
        s3.target = self
        s3.representedObject = "s3"
        s3.state = svc.destination == .s3 ? .on : .off
        sub.addItem(s3)
        for u in svc.uploaders {
            let i = NSMenuItem(title: u.displayName, action: #selector(chooseDestination(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = u.id.uuidString
            i.state = svc.destination == .custom(u.id) ? .on : .off
            sub.addItem(i)
        }
        up.submenu = sub
        menu.addItem(up)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(NSMenuItem(title: "Quit Exposure", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    static func apply(_ sc: Shortcut, to item: NSMenuItem) {
        guard let name = Shortcut.keyNames[sc.keyCode] ?? Shortcut.fKeys[sc.keyCode] else { return }
        if name.count == 1 { item.keyEquivalent = name.lowercased() } else if let f = Shortcut.fKeys[sc.keyCode], let n = Int(f.dropFirst()) {
            item.keyEquivalent = String(UnicodeScalar(NSF1FunctionKey + n - 1)!)
        } else { return }
        var m: NSEvent.ModifierFlags = []
        if sc.modifiers & UInt32(cmdKey) != 0 { m.insert(.command) }
        if sc.modifiers & UInt32(optionKey) != 0 { m.insert(.option) }
        if sc.modifiers & UInt32(controlKey) != 0 { m.insert(.control) }
        if sc.modifiers & UInt32(shiftKey) != 0 { m.insert(.shift) }
        item.keyEquivalentModifierMask = m
    }

    @objc private func runAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let a = HotkeyAction(rawValue: raw) else { return }
        // Let the menu close before the screen is frozen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { CaptureCoordinator.shared.perform(a) }
    }

    @objc private func chooseDestination(_ sender: NSMenuItem) {
        let svc = UploadService.shared
        switch sender.representedObject as? String {
        case nil: svc.destination = nil
        case "s3": svc.destination = .s3
        case let id?: svc.destination = UUID(uuidString: id).map { .custom($0) }
        }
    }

    @objc func reopen() { EditorWindowController.shared.reopen() }
    @objc func showHistory() { HistoryWindow.show() }
    @objc func showUploads() { HistoryWindow.show(uploads: true) }
    @objc func showSettings() { SettingsWindow.show() }
    @objc func openFile(_ sender: Any?) { CaptureCoordinator.shared.loadFile() }
    @objc func openClipboard(_ sender: Any?) { CaptureCoordinator.shared.loadClipboard() }
}

/// The app menu bar, shown while a window is open. Editor commands target the editor controller directly.
@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        let ed = EditorWindowController.shared
        let app = AppDelegate.shared

        func menu(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            for i in items { m.addItem(i) }
            top.submenu = m
            main.addItem(top)
        }
        func item(_ title: String, _ sel: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = ed) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }

        menu("Exposure", [
            NSMenuItem(title: "About Exposure", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""),
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettings), ",", target: app),
            .separator(),
            NSMenuItem(title: "Hide Exposure", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            NSMenuItem(title: "Quit Exposure", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ])
        menu("File", [
            item("Open…", #selector(AppDelegate.openFile(_:)), "o", [.command, .shift], target: app),
            item("Open from Clipboard", #selector(AppDelegate.openClipboard(_:)), "v", [.command, .shift], target: app),
            .separator(),
            item("Save", #selector(EditorWindowController.save(_:)), "s"),
            item("Save As…", #selector(EditorWindowController.saveAs(_:)), "s", [.command, .shift]),
            item("Copy and Close", #selector(EditorWindowController.copyImage(_:)), "c", [.command, .shift]),
            item("Upload", #selector(EditorWindowController.upload(_:)), "e"),
            item("Export Before and After GIF…", #selector(EditorWindowController.beforeAfterGIF(_:))),
            item("Open With…", #selector(EditorWindowController.openWith(_:))),
            .separator(),
            item("Print…", #selector(EditorWindowController.printImage(_:)), "p"),
            .separator(),
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
        ])
        menu("Edit", [
            item("Undo", #selector(EditorWindowController.undo(_:)), "z"),
            item("Redo", #selector(EditorWindowController.redo(_:)), "z", [.command, .shift]),
            .separator(),
            item("Copy Text", #selector(EditorWindowController.ocr(_:)), "o"),
            item("Paste Image", #selector(EditorWindowController.paste(_:)), "v"),
            item("Duplicate", #selector(EditorWindowController.duplicate(_:)), "d"),
            item("Delete", #selector(EditorWindowController.delete(_:)), "\u{8}", []),
            item("Select All", #selector(EditorWindowController.selectAll(_:)), "a"),
        ])
        menu("Image", [
            item("Rotate Left", #selector(EditorWindowController.rotateLeft(_:)), "l", [.command, .option]),
            item("Rotate Right", #selector(EditorWindowController.rotateRight(_:)), "r", [.command, .option]),
            item("Resize…", #selector(EditorWindowController.resizeImage(_:))),
            item("Background…", #selector(EditorWindowController.showBackdrop(_:)), "b", [.command, .option]),
            .separator(),
            item("Merge Layers", #selector(EditorWindowController.rasterize(_:)), "r", [.command, .shift]),
            item("Pin", #selector(EditorWindowController.pin(_:)), "p", [.command, .option]),
        ])
        menu("Draw", [
            item("Hand-Drawn Style", #selector(EditorWindowController.toggleHandDrawn(_:))),
            item("New Hand-Drawn Variation", #selector(EditorWindowController.rerollHandDrawn(_:)), "r"),
            item("Snap to Angles and Centre", #selector(EditorWindowController.toggleSnapping(_:))),
            .separator(),
            item("Show Sizes in Points", #selector(EditorWindowController.togglePoints(_:))),
        ])
        menu("View", [
            item("Zoom In", #selector(EditorWindowController.zoomIn(_:)), "+"),
            item("Zoom Out", #selector(EditorWindowController.zoomOut(_:)), "-"),
            item("Actual Size", #selector(EditorWindowController.zoomActual(_:)), "0"),
            item("Zoom to Fit", #selector(EditorWindowController.zoomFit(_:)), "1"),
            item("Zoom to Selection", #selector(EditorWindowController.zoomSelection(_:)), "2"),
            .separator(),
            item("Previous Capture", #selector(EditorWindowController.previousShot(_:)), "["),
            item("Next Capture", #selector(EditorWindowController.nextShot(_:)), "]"),
        ])
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(.separator())
        windowMenu.addItem(item("History", #selector(AppDelegate.showHistory), "y", [.command, .shift], target: app))
        windowMenu.addItem(item("Uploads", #selector(AppDelegate.showUploads), "", target: app))
        let wTop = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        wTop.submenu = windowMenu
        main.addItem(wTop)
        NSApp.windowsMenu = windowMenu
        menu("Help", [item("Keyboard Shortcuts", #selector(EditorWindowController.showHelp(_:)), "/", [.command])])
        return main
    }
}
