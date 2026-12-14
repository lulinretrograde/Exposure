import AppKit
import SwiftUI

@MainActor
enum HistoryWindow {
    private static var controller: NSWindowController?
    private static let model = HistoryModel()

    static func show(uploads: Bool = false) {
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
        AppDelegate.shared?.updateActivationPolicy(editorVisible: true)
        NSApp.activate(ignoringOtherApps: true)
        controller?.showWindow(nil)
    }
}

@MainActor
final class HistoryModel: ObservableObject {
    @Published var showUploads = false
    @Published var search = ""
    @Published var selection = Set<UUID>()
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
        guard !model.search.isEmpty else { return history.entries }
        return history.entries.filter { "\($0.app) \($0.mode) \($0.uploadURL ?? "") \($0.savedPath ?? "")".localizedCaseInsensitiveContains(model.search) }
    }

    private var capturesGrid: some View {
        Group {
            if history.entries.isEmpty {
                ContentUnavailableView("No Captures", systemImage: "photo.on.rectangle", description: Text("Screenshots you take appear here."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 14)], spacing: 14) {
                        ForEach(filteredEntries) { e in
                            CaptureCell(entry: e, url: history.thumbnailURL(e.id))
                                .onTapGesture(count: 2) { open(e) }
                                .contextMenu { menu(for: e) }
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for e: HistoryEntry) -> some View {
        Button("Open in Editor") { open(e) }
        Button("Copy Image") {
            if let s = history.load(e.id), let i = Renderer.export(s) { Output.copyImage(i) }
        }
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
        Button("Remove from History", role: .destructive) { history.remove(e.id) }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color(nsColor: .quaternaryLabelColor).opacity(0.3)
                if let img = NSImage(contentsOf: url) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(height: 120)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            HStack(spacing: 4) {
                Text(entry.app.isEmpty ? entry.mode.capitalized : entry.app).lineLimit(1)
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
