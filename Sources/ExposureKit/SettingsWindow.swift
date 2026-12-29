import AppKit
import ExposureCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum SettingsWindow {
    enum Tab: Int, CaseIterable { case general, shortcuts, saving, destinations, scrolling, advanced }
    private static var controller: NSWindowController?
    private static var tabs: NSTabViewController?

    static func show(tab: Tab? = nil) {
        if let f = FrontEnd.shared {
            f.send("settings", tab.map { "\($0)" } ?? "")
            return
        }
        if controller == nil { build() }
        if let tab { tabs?.selectedTabViewItemIndex = tab.rawValue }
        Activation.windowOpened()
        NSApp.activate(ignoringOtherApps: true)
        controller?.window?.center()
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
    }

    private static func build() {
        let tc = NSTabViewController()
        tc.tabStyle = .toolbar
        func add<V: View>(_ title: String, _ symbol: String, _ view: V) {
            let host = NSHostingController(rootView: view.frame(width: 520).fixedSize(horizontal: false, vertical: true))
            // The tab controller shows this as the window title.
            host.title = title
            host.sizingOptions = [.preferredContentSize]
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tc.addTabViewItem(item)
        }
        add("General", "gearshape", GeneralSettings())
        add("Shortcuts", "keyboard", ShortcutSettings())
        add("Saving", "folder", SavingSettings())
        add("Destinations", "icloud.and.arrow.up", DestinationSettings())
        add("Scrolling", "arrow.up.and.down.text.horizontal", ScrollingSettings())
        add("Advanced", "slider.horizontal.3", AdvancedSettings())
        let w = NSWindow(contentViewController: tc)
        w.styleMask = [.titled, .closable]
        w.title = "Settings"
        w.isReleasedWhenClosed = false
        tabs = tc
        controller = NSWindowController(window: w)
    }
}

private struct GeneralSettings: View {
    @AppStorage(Prefs.Key.afterEditor) var editor = true
    @AppStorage(Prefs.Key.afterThumbnail) var thumbnail = false
    @AppStorage(Prefs.Key.afterCopy) var copy = false
    @AppStorage(Prefs.Key.afterSave) var save = false
    @AppStorage("after.upload") var upload = false
    @AppStorage(Prefs.Key.thumbnailClose) var thumbClose = ThumbnailClose.clickOutside.rawValue
    @AppStorage(Prefs.Key.windowBackground) var windowBG = WindowBackground.wallpaper.rawValue
    @AppStorage(Prefs.Key.windowSolidColor) var solid = "#3B82F6"
    @AppStorage(Prefs.Key.legacyArea) var legacy = false
    @AppStorage(Prefs.Key.adjustArea) var adjust = false
    @AppStorage(Prefs.Key.defaultZoom) var zoom = DefaultZoom.fit.rawValue
    @AppStorage(Prefs.Key.hideMenuIcon) var hideIcon = false
    @ObservedObject private var m = GeneralModel.shared

    var body: some View {
        Form {
            Section {
                Toggle("Open in editor", isOn: $editor)
                Toggle("Show floating thumbnail", isOn: $thumbnail)
                Toggle("Copy to clipboard", isOn: $copy)
                Toggle("Save to folder", isOn: $save)
                Toggle("Upload to destination", isOn: $upload)
            } header: {
                Text("After capture")
            } footer: {
                Text("Tasks run in this order. With nothing selected, the editor opens.").foregroundStyle(.secondary)
            }
            Section {
                Picker("Thumbnail closes on", selection: $thumbClose) {
                    ForEach(ThumbnailClose.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Window background", selection: $windowBG) {
                    ForEach(WindowBackground.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if windowBG == WindowBackground.solid.rawValue {
                    ColorPicker("Background colour", selection: Binding(
                        get: { Color(nsColor: NSColor(hex: solid) ?? .systemBlue) },
                        set: { solid = NSColor($0).hexString }), supportsOpacity: false)
                }
                Toggle("Select areas on the live screen instead of freezing it", isOn: $legacy)
                Toggle("Adjust the selection before capturing", isOn: $adjust)
                Picker("Editor opens at", selection: $zoom) {
                    ForEach(DefaultZoom.allCases) { Text($0.title).tag($0.rawValue) }
                }
            } header: { Text("Capture") }
            Section {
                Toggle("Open at login", isOn: $m.loginItem)
                Toggle("Hide menu bar icon", isOn: $hideIcon)
                    .onChange(of: hideIcon) { _, _ in AppDelegate.shared?.updateStatusItem() }
                if hideIcon {
                    Text("Open Exposure again from Finder or Spotlight to get back to Settings.").font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("App") }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutSettings: View {
    var body: some View {
        Form {
            Section {
                ForEach(HotkeyAction.allCases) { a in
                    LabeledContent(a.title) { ShortcutRecorder(action: a).frame(width: 130) }
                }
            } footer: {
                Text("Click a shortcut, then type the new one. Delete clears it, Escape cancels.").foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Using \u{21E7}\u{2318}3, 4 or 5?") {
                    Button("Open Keyboard Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    }
                }
            } footer: {
                Text("Turn off the matching macOS shortcuts under Keyboard Shortcuts, Screenshots first.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SavingSettings: View {
    @AppStorage(Prefs.Key.saveFormat) var format = SaveFormat.png.rawValue
    @AppStorage(Prefs.Key.downscaleRetina) var downscale = false
    @AppStorage(Prefs.Key.fileTemplate) var template = FileNaming.defaultTemplate
    @ObservedObject private var m = SavingModel.shared

    var preview: String {
        SavingModel.example(template: template, format: SaveFormat(rawValue: format) ?? .png)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Folder") {
                    HStack {
                        Text((m.folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") { m.choose() }
                    }
                }
                Picker("Format", selection: $format) {
                    ForEach(SaveFormat.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Save Retina captures at 1x", isOn: $downscale)
            }
            Section {
                TextField("Template", text: $template)
                    .font(.system(.body, design: .monospaced))
                HStack(spacing: 6) {
                    ForEach(FileNaming.tokens, id: \.self) { t in
                        Button(t.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))) { template += t }
                            .controlSize(.small)
                    }
                }
                LabeledContent("Example", value: preview)
            } header: { Text("File name") } footer: {
                Text("{timecode} is three letters for the time of day, so files sort correctly by name.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct DestinationSettings: View {
    @ObservedObject var svc = UploadService.shared
    @ObservedObject private var m = DestinationModel.shared
    @AppStorage("afterUpload.copyURL") var copyURL = true
    @AppStorage("afterUpload.openURL") var openURL = false
    @AppStorage("afterUpload.notify") var notify = true

    var body: some View {
        Form {
            Section {
                Picker("Upload to", selection: $svc.destination) {
                    Text("None").tag(Destination?.none)
                    Text("Amazon S3 or compatible").tag(Destination?.some(.s3))
                    if !svc.uploaders.isEmpty { Divider() }
                    ForEach(svc.uploaders) { u in Text(u.displayName).tag(Destination?.some(.custom(u.id))) }
                }
            } footer: {
                Text("Uploads only happen when you press Upload, or when \"Upload to destination\" is on under General.").foregroundStyle(.secondary)
            }
            Section {
                ForEach(svc.uploaders) { u in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(u.displayName)
                            Text(u.requestURL).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Edit") { m.edit(u) }.controlSize(.small)
                        Button {
                            DestinationActions.export(u)
                        } label: { Image(systemName: "square.and.arrow.up") }
                            .buttonStyle(.borderless).help("Export as .sxcu")
                        Button {
                            DestinationActions.remove(u)
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Remove")
                    }
                }
                HStack {
                    Menu("Add") {
                        ForEach(CustomUploader.presets) { p in
                            Button(p.displayName) {
                                var n = p
                                n.id = UUID()
                                svc.uploaders.append(n)
                                if p.displayName == "Imgur" { m.edit(n) }
                            }
                        }
                        Divider()
                        Button("Empty Uploader") {
                            let n = CustomUploader(name: "New Uploader", requestURL: "https://")
                            svc.uploaders.append(n)
                            m.edit(n)
                        }
                    }
                    .fixedSize()
                    Button("Import .sxcu…") { DestinationActions.importFiles() }
                }
            } header: { Text("Custom uploaders") } footer: {
                Text("Compatible with ShareX custom uploader files.").foregroundStyle(.secondary)
            }
            Section {
                TextField("Endpoint", text: $m.s3.endpoint)
                TextField("Region", text: $m.s3.region)
                TextField("Bucket", text: $m.s3.bucket)
                TextField("Access key", text: $m.s3.accessKey)
                SecureField("Secret key", text: $m.secret)
                TextField("Path prefix", text: $m.s3.pathPrefix, prompt: Text("Optional"))
                TextField("Public URL", text: $m.s3.publicBaseURL, prompt: Text("Optional, for example a CDN"))
                Toggle("Path-style URLs", isOn: $m.s3.pathStyle)
            } header: { Text("Amazon S3 or compatible") } footer: {
                Text("Works with Cloudflare R2, Backblaze B2, MinIO and others. The secret key is stored in the keychain.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Copy link", isOn: $copyURL)
                Toggle("Open link in browser", isOn: $openURL)
                Toggle("Show notification", isOn: $notify)
            } header: { Text("After upload") }
        }
        .formStyle(.grouped)
        .sheet(item: $m.editor) { e in
            UploaderEditor(m: e) { updated in
                if let i = svc.uploaders.firstIndex(where: { $0.id == updated.id }) { svc.uploaders[i] = updated }
                m.editor = nil
            } cancel: { m.editor = nil }
        }
    }
}

@MainActor
enum DestinationActions {
    static func importFiles() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "sxcu") ?? .json, .json]
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            do { _ = try UploadService.shared.importSXCU(u) } catch {
                let a = NSAlert()
                a.messageText = "Could not import \(u.lastPathComponent)"
                a.informativeText = error.localizedDescription
                a.runModal()
            }
        }
    }

    static func export(_ u: CustomUploader) {
        let p = NSSavePanel()
        p.nameFieldStringValue = u.displayName + ".sxcu"
        guard p.runModal() == .OK, let url = p.url, let d = try? u.exportSXCU() else { return }
        try? d.write(to: url)
    }

    static func remove(_ u: CustomUploader) {
        let svc = UploadService.shared
        if case .custom(u.id) = svc.destination { svc.destination = nil }
        svc.uploaders.removeAll { $0.id == u.id }
    }
}

/// The uploader form in a window of its own, for a front end that has no form for it.
@MainActor
enum UploaderEditorWindow {
    private static var window: NSWindow?

    static func show(_ u: CustomUploader) {
        window?.close()
        let close = { window?.close(); window = nil; Activation.windowClosed() }
        let form = UploaderEditor(m: UploaderEditorModel(u), save: { updated in
            let svc = UploadService.shared
            if let i = svc.uploaders.firstIndex(where: { $0.id == updated.id }) { svc.uploaders[i] = updated }
            close()
        }, cancel: close)
        let host = NSHostingController(rootView: form)
        host.title = "Uploader"
        let w = NSWindow(contentViewController: host)
        w.styleMask = [.titled]
        w.isReleasedWhenClosed = false
        window = w
        Activation.windowOpened()
        w.center()
        w.makeKeyAndOrderFront(nil)
    }
}

/// Plain form for one custom uploader. Headers and arguments are edited as "name: value" lines.
private struct UploaderEditor: View {
    @ObservedObject var m: UploaderEditorModel
    let save: (CustomUploader) -> Void
    let cancel: () -> Void

    private func dict(_ s: String) -> [String: String]? {
        var d: [String: String] = [:]
        for line in s.split(separator: "\n") {
            guard let c = line.firstIndex(of: ":") else { continue }
            let k = line[..<c].trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { d[k] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces) }
        }
        return d.isEmpty ? nil : d
    }

    private func optional(_ b: Binding<String?>) -> Binding<String> {
        Binding(get: { b.wrappedValue ?? "" }, set: { b.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: optional($m.uploader.name))
                    Picker("Method", selection: optional($m.uploader.requestMethod)) {
                        ForEach(["POST", "PUT", "PATCH", "GET", "DELETE"], id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Request URL", text: $m.uploader.requestURL)
                    Picker("Body", selection: Binding(get: { m.uploader.body ?? .multipartFormData }, set: { m.uploader.body = $0 })) {
                        ForEach(CustomUploader.BodyType.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if (m.uploader.body ?? .multipartFormData) == .multipartFormData {
                        TextField("File field name", text: optional($m.uploader.fileFormName))
                    }
                }
                Section("Query parameters") { TextEditor(text: $m.parameters).font(.system(.body, design: .monospaced)).frame(height: 44) }
                Section("Headers") { TextEditor(text: $m.headers).font(.system(.body, design: .monospaced)).frame(height: 54) }
                Section("Body arguments") { TextEditor(text: $m.arguments).font(.system(.body, design: .monospaced)).frame(height: 54) }
                Section {
                    TextField("Link", text: optional($m.uploader.url), prompt: Text("Empty if the response is the link"))
                    TextField("Thumbnail", text: optional($m.uploader.thumbnailURL))
                    TextField("Deletion link", text: optional($m.uploader.deletionURL))
                    TextField("Error message", text: optional($m.uploader.errorMessage))
                } header: { Text("Response") } footer: {
                    Text("Use {json:data.link}, {xml:/path}, {regex:pattern|1}, {header:name} or {response}.").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") {
                    var u = m.uploader
                    u.headers = dict(m.headers)
                    u.arguments = dict(m.arguments)
                    u.parameters = dict(m.parameters)
                    save(u)
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 520, height: 620)
    }
}

private struct ScrollingSettings: View {
    @AppStorage(Prefs.Key.scrollMode) var mode = ScrollMode.automatic.rawValue
    @AppStorage(Prefs.Key.scrollSpeed) var speed = 1.0
    @AppStorage(Prefs.Key.scrollMaxHeight) var maxHeight = 30_000
    @AppStorage(Prefs.Key.scrollReverse) var reverse = false

    var body: some View {
        Form {
            Section {
                Picker("Mode", selection: $mode) {
                    Text("Automatic").tag(ScrollMode.automatic.rawValue)
                    Text("Manual, I scroll myself").tag(ScrollMode.manual.rawValue)
                }
                LabeledContent("Speed") {
                    Slider(value: $speed, in: 0.25...2) { EmptyView() } minimumValueLabel: { Text("Careful") } maximumValueLabel: { Text("Fast") }
                }
                Stepper(value: $maxHeight, in: 2000...400_000, step: 2000) {
                    LabeledContent("Maximum height", value: "\(maxHeight.formatted()) px")
                }
                Toggle("Reverse scroll direction", isOn: $reverse)
            } footer: {
                Text("Turn on Reverse only if you use a tool that inverts the mouse wheel, such as Mos or Scroll Reverser. Automatic mode needs the Accessibility permission. Any key or mouse movement stops it.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AdvancedSettings: View {
    @AppStorage(Prefs.Key.urlAPI) var urlAPI = false
    @AppStorage(Prefs.Key.escAction) var esc = EscAction.copy.rawValue
    @AppStorage(Prefs.Key.ocrRemoveBreaks) var removeBreaks = false
    @AppStorage(Prefs.Key.historyLimit) var limit = 100
    @AppStorage(Prefs.Key.historyText) var searchText = true
    @ObservedObject var history = HistoryStore.shared

    var body: some View {
        Form {
            Section {
                Picker("Escape in the editor", selection: $esc) {
                    ForEach(EscAction.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Remove line breaks from recognised text", isOn: $removeBreaks)
            }
            Section {
                Toggle("Allow exposure:// commands", isOn: $urlAPI)
            } footer: {
                Text("Lets Shortcuts, Raycast, Alfred and scripts trigger captures, for example exposure://grab/area?then=copy,upload. Any app or web page could use it, so leave it off unless you need it.").foregroundStyle(.secondary)
            }
            Section {
                Picker("Keep", selection: $limit) {
                    ForEach([50, 100, 250, 500, 1000], id: \.self) { Text("\($0) captures").tag($0) }
                }
                .onChange(of: limit) { _, _ in history.trim(); history.measureDiskUsage() }
                Toggle("Search text in captures", isOn: $searchText)
                    .onChange(of: searchText) { _, on in if on { HistoryTextIndexer.shared.wake() } else { HistoryTextIndexer.shared.forget() } }
                LabeledContent("Stored") {
                    HStack {
                        Text("\(history.entries.count) captures, \(ByteCountFormatter.string(fromByteCount: history.diskUsage, countStyle: .file))").foregroundStyle(.secondary)
                        Button("Show") { HistoryWindow.show() }
                        Button("Clear…") {
                            let a = NSAlert()
                            a.messageText = "Clear capture history?"
                            a.informativeText = "Saved files and uploads are not affected."
                            a.addButton(withTitle: "Clear")
                            a.addButton(withTitle: "Cancel")
                            if a.runModal() == .alertFirstButtonReturn { history.clear(); history.measureDiskUsage() }
                        }
                    }
                }
            } header: { Text("History") } footer: {
                Text("Text is recognised on this Mac while you are not using it. Lowering the limit removes the oldest captures.").foregroundStyle(.secondary)
            }
            .onAppear { history.measureDiskUsage() }
        }
        .formStyle(.grouped)
    }
}

extension NSColor {
    convenience init?(hex: String) {
        guard let c = ColorMath.parseHex(hex) else { return nil }
        self.init(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }
    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return "#000000" }
        return ColorMath.hex(RGB8(UInt8(c.redComponent * 255), UInt8(c.greenComponent * 255), UInt8(c.blueComponent * 255)))
    }
}

@MainActor
final class GeneralModel: ObservableObject {
    static let shared = GeneralModel()
    @Published var loginItem = SMAppService.mainApp.status == .enabled {
        didSet {
            guard loginItem != oldValue else { return }
            do { if loginItem { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {
                Toast.show("Could not change the login item", detail: error.localizedDescription)
            }
        }
    }
}

@MainActor
final class SavingModel: ObservableObject {
    static let shared = SavingModel()
    @Published var folder = Prefs.saveFolder?.path ?? "Not chosen"

    func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        if p.runModal() == .OK, let u = p.url { Prefs.saveFolder = u; folder = u.path }
    }

    static func example(template: String, format: SaveFormat) -> String {
        var c = FileNaming.Context()
        c.app = "Safari"; c.window = "Start Page"; c.width = 2880; c.height = 1800; c.counter = 1
        return FileNaming.name(template: template, context: c) + "." + format.fileExtension
    }
}

@MainActor
final class DestinationModel: ObservableObject {
    static let shared = DestinationModel()
    @Published var s3 = Prefs.s3 { didSet { Prefs.s3 = s3 } }
    @Published var secret = UploadService.shared.s3Secret { didSet { UploadService.shared.s3Secret = secret } }
    @Published var editor: UploaderEditorModel?
    func edit(_ u: CustomUploader) { editor = UploaderEditorModel(u) }
}

@MainActor
final class UploaderEditorModel: ObservableObject, Identifiable {
    let id = UUID()
    @Published var uploader: CustomUploader
    @Published var headers: String
    @Published var arguments: String
    @Published var parameters: String

    init(_ u: CustomUploader) {
        uploader = u
        func lines(_ d: [String: String]?) -> String { (d ?? [:]).keys.sorted().map { "\($0): \(d![$0]!)" }.joined(separator: "\n") }
        headers = lines(u.headers)
        arguments = lines(u.arguments)
        parameters = lines(u.parameters)
    }
}
