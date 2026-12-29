import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum HistoryWindow {
    private static var controller: NSWindowController?
    private static let model = HistoryModel()

    static func show(uploads: Bool = false) {
        if let f = FrontEnd.shared {
            HistoryTextIndexer.shared.wake()
            f.send("history", uploads ? "uploads" : "captures")
            return
        }
        model.showUploads = uploads
        if controller == nil {
            let host = NSHostingController(rootView: HistoryView(model: model))
            let w = NSWindow(contentViewController: host)
            w.title = "History"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.setContentSize(NSSize(width: 760, height: 520))
            w.setFrameAutosaveName("HistoryWindow")
            w.isReleasedWhenClosed = false
            controller = NSWindowController(window: w)
        }
        HistoryTextIndexer.shared.wake()
        Activation.windowOpened()
        NSApp.activate(ignoringOtherApps: true)
        controller?.showWindow(nil)
    }
}

@MainActor
final class HistoryModel: ObservableObject {
    @Published var showUploads = false
    @Published var search = ""
    @Published var selection = Set<UUID>()
    @Published var app = ""
    @Published var mode = ""
    @Published var picked = Set<UUID>()
    /// Where a Shift-click range starts.
    var anchor: UUID?

    func click(_ id: UUID, in order: [UUID], modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift), let a = anchor.flatMap(order.firstIndex(of:)), let b = order.firstIndex(of: id) {
            picked = Set(order[min(a, b)...max(a, b)])
        } else if modifiers.contains(.command) {
            if picked.remove(id) == nil { picked.insert(id) }
            anchor = id
        } else {
            picked = [id]
            anchor = id
        }
    }
}

private struct HistoryView: View {
    @ObservedObject var model: HistoryModel
    @ObservedObject var history = HistoryStore.shared
    @ObservedObject var uploads = UploadService.shared

    var body: some View {
        Group {
            if model.showUploads { uploadsTable } else { capturesGrid }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $model.showUploads) {
                    Text("Captures").tag(false)
                    Text("Uploads").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
        .searchable(text: $model.search)
    }

    private var filteredEntries: [HistoryEntry] {
        history.entries.filter { $0.matches(search: model.search, app: model.app, mode: model.mode) }
    }

    @ViewBuilder
    private var capturesGrid: some View {
        let shown = filteredEntries
        if history.entries.isEmpty {
            ContentUnavailableView("No Captures", systemImage: "photo.on.rectangle", description: Text("Screenshots you take appear here."))
        } else {
            VStack(spacing: 0) {
                filterBar(count: shown.count)
                Divider()
                if shown.isEmpty {
                    ContentUnavailableView("No Matches", systemImage: "magnifyingglass", description: Text("Try fewer words or another filter."))
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 14)], spacing: 14) {
                            ForEach(shown) { e in
                                CaptureCell(entry: e, url: history.thumbnailURL(e.id), version: history.thumbnailVersions[e.id] ?? 0,
                                            selected: model.picked.contains(e.id))
                                    .onTapGesture(count: 2) { open(e) }
                                    .simultaneousGesture(TapGesture().onEnded {
                                        model.click(e.id, in: shown.map(\.id), modifiers: NSEvent.modifierFlags)
                                    })
                                    .onDrag { dragItem(e) }
                                    .contextMenu { menu(for: e) }
                            }
                        }
                        .padding(16)
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .onDeleteCommand { remove(model.picked) }
                }
            }
        }
    }

    private func filterBar(count: Int) -> some View {
        HStack(spacing: 12) {
            Picker("App", selection: $model.app) {
                Text("All Apps").tag("")
                ForEach(Set(history.entries.map(\.app)).subtracting([""]).sorted(), id: \.self) { Text($0).tag($0) }
            }
            .fixedSize()
            Picker("Type", selection: $model.mode) {
                Text("All Types").tag("")
                ForEach(Set(history.entries.map(\.mode)).sorted(), id: \.self) { Text(HistoryEntry.modeTitle($0)).tag($0) }
            }
            .fixedSize()
            Spacer()
            Text(model.picked.count > 1 ? "\(model.picked.count) selected" : "\(count) captures").foregroundStyle(.secondary)
        }
        .labelsHidden()
        .fixedSize(horizontal: false, vertical: true)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// The PNG is rendered when the drop target asks for it.
    private func dragItem(_ e: HistoryEntry) -> NSItemProvider {
        let p = NSItemProvider()
        p.suggestedName = [e.app, HistoryEntry.modeTitle(e.mode)].filter { !$0.isEmpty }.joined(separator: " ")
        p.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { done in
            Task { @MainActor in
                let url = HistoryStore.shared.load(e.id).flatMap(Output.temporaryFile)
                done(url, false, url == nil ? CocoaError(.fileNoSuchFile) : nil)
            }
            return nil
        }
        return p
    }

    private func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        if ids.count > 1 {
            let a = NSAlert()
            a.messageText = "Remove \(ids.count) captures from history?"
            a.informativeText = "Saved files and uploads are not affected."
            a.addButton(withTitle: "Remove")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        history.remove(ids)
        model.picked.subtract(ids)
    }

    /// Acts on the whole selection when the clicked capture is part of it.
    @ViewBuilder
    private func menu(for e: HistoryEntry) -> some View {
        let ids = model.picked.contains(e.id) && model.picked.count > 1 ? model.picked : [e.id]
        if ids.count > 1 {
            Button("Pin \(ids.count) Captures") { for id in ids { if let s = history.load(id) { PinWindow.show(s) } } }
            Button("Upload \(ids.count) Captures") { for id in ids { if let s = history.load(id) { Output.upload(s) } } }
            Divider()
            Button("Remove \(ids.count) from History…", role: .destructive) { remove(ids) }
        } else {
            Button("Open in Editor") { open(e) }
            Button("Copy Image") { if let s = history.load(e.id) { Output.copyWithToast(s) } }
            if let t = e.text, !t.isEmpty { Button("Copy Text") { Output.copyString(t); Toast.show("Text copied", detail: String(t.prefix(160))) } }
            if let u = e.uploadURL {
                Button("Copy Link") { Output.copyString(u) }
                Button("Open Link") { if let url = URL(string: u) { NSWorkspace.shared.open(url) } }
            } else {
                Button("Upload") { if let s = history.load(e.id) { Output.upload(s) } }
            }
            if let p = e.savedPath, FileManager.default.fileExists(atPath: p) {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
            }
            Button("Pin") { if let s = history.load(e.id) { PinWindow.show(s) } }
            Divider()
            Button("Remove from History", role: .destructive) { remove([e.id]) }
        }
    }

    private func open(_ e: HistoryEntry) {
        if let s = history.load(e.id) { EditorWindowController.shared.open(s) }
    }

    private var uploadsTable: some View {
        let rows = model.search.isEmpty ? uploads.records : uploads.records.filter { "\($0.fileName) \($0.url)".localizedCaseInsensitiveContains(model.search) }
        return Group {
            if uploads.records.isEmpty {
                ContentUnavailableView("No Uploads", systemImage: "icloud.and.arrow.up", description: Text("Links to uploaded images appear here."))
            } else {
                Table(rows, selection: $model.selection) {
                    TableColumn("Name", value: \.fileName)
                    TableColumn("Link") { r in Text(r.url).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    TableColumn("Destination", value: \.destination).width(min: 90, ideal: 120)
                    TableColumn("Date") { r in Text(r.date.formatted(date: .abbreviated, time: .shortened)) }.width(min: 110, ideal: 140)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    let picked = uploads.records.filter { ids.contains($0.id) }
                    Button("Copy Link") { Output.copyString(picked.map(\.url).joined(separator: "\n")) }
                    Button("Open Link") { for r in picked { if let u = URL(string: r.url) { NSWorkspace.shared.open(u) } } }
                    Divider()
                    Button("Delete from Server") { Task { for r in picked { await uploads.delete(r) } } }
                        .disabled(picked.contains { $0.deletionURL == nil })
                    Button("Remove from List") { for r in picked { uploads.forget(r) } }
                } primaryAction: { ids in
                    for r in uploads.records where ids.contains(r.id) { if let u = URL(string: r.url) { NSWorkspace.shared.open(u) } }
                }
            }
        }
    }
}

private struct CaptureCell: View {
    let entry: HistoryEntry
    let url: URL
    let version: Int
    let selected: Bool
    @StateObject private var loader = ThumbnailLoader()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color(nsColor: .quaternaryLabelColor).opacity(0.3)
                if let img = loader.image {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(height: 120)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: selected ? 3 : 1))
            .onAppear { loader.load(url, version: version) }
            .onChange(of: version) { _, v in loader.load(url, version: v) }
            HStack(spacing: 4) {
                Text(entry.app.isEmpty ? HistoryEntry.modeTitle(entry.mode) : entry.app).lineLimit(1)
                if entry.uploadURL != nil {
                    Image(systemName: "link").foregroundStyle(.secondary).help(entry.uploadURL ?? "")
                }
            }
            .font(.callout)
            Text("\(entry.date.formatted(date: .abbreviated, time: .shortened))  \(Int(entry.size.width)) × \(Int(entry.size.height))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
