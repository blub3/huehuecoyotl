import AppKit
import SwiftUI

struct LibraryDownload: Decodable, Identifiable {
    enum Kind: String, Decodable {
        case saved, export
    }

    enum State: String, Decodable {
        case queued, running, paused, done, failed, outdated

        var title: LocalizedStringKey {
            switch self {
            case .queued: return "Waiting to Save"
            case .running: return "Saving Offline"
            case .paused: return "Paused"
            case .done: return "Saved Offline"
            case .failed: return "Saving Failed"
            case .outdated: return "Saved Copy Outdated"
            }
        }
    }

    let id: Int64
    let kind: Kind
    let itemId: Int64
    let itemKind: String
    let fileId: Int64
    let title: String
    let path: String
    let state: State
    let bytesDone: UInt64
    let size: UInt64
    let error: String

    var fraction: Double? {
        guard size > 0 else { return nil }
        return min(1, Double(bytesDone) / Double(size))
    }
}

struct SaveAsButton: View {
    @ObservedObject var library: MediaLibrary
    let file: ExportFile?
    let itemID: Int64
    var title: LocalizedStringKey = "Save As…"
    var groupPickerTitle = String(localized: "Copy Every Episode Into")
    @State private var showsPanel = false

    var body: some View {
        Button(title, action: selectDestination)
            .disabled(showsPanel || library.isPreparingExport)
    }

    private func selectDestination() {
        let panel = NSOpenPanel()
        panel.title = file == nil ? groupPickerTitle : String(localized: "Save As")
        panel.prompt = String(localized: "Save")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        let field = file.map { NSTextField(string: $0.name) }
        if let field {
            let label = NSTextField(labelWithString: String(localized: "Filename:"))
            field.setAccessibilityLabel(label.stringValue)
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
            let accessory = NSStackView(views: [label, field])
            accessory.alignment = .centerY
            accessory.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
            accessory.frame.size = accessory.fittingSize
            panel.accessoryView = accessory
            panel.isAccessoryViewDisclosed = true
        }
        showsPanel = true
        panel.begin { response in
            showsPanel = false
            guard response == .OK, let folder = panel.url else { return }
            if let file, let field {
                library.exportFile(file, itemID: itemID, name: field.stringValue, to: folder)
            } else {
                library.exportGroup(itemID: itemID, to: folder)
            }
        }
    }
}

struct OfflineGroupState: Decodable, Equatable {
    let state: LibraryDownload.State?
    let saved: Int
    let saveable: Int
    let bytesDone: UInt64
    let size: UInt64
    let error: String

    var hasCopies: Bool { state != nil || saved > 0 }

    var progress: Double? {
        guard size > 0, state == .running || state == .queued || state == .paused else { return nil }
        return min(1, Double(bytesDone) / Double(size))
    }
}

struct OfflineGroupControl: View {
    @ObservedObject var library: MediaLibrary
    let itemID: Int64
    let title: String
    let kind: LibraryItem.Kind

    init(library: MediaLibrary, itemID: Int64, title: String, kind: LibraryItem.Kind) {
        self.library = library
        self.itemID = itemID
        self.title = title
        self.kind = kind
    }

    init(library: MediaLibrary, item: LibraryItem) {
        self.init(library: library, itemID: item.id, title: item.title, kind: item.kind)
    }
    @State private var confirmsRemoval = false

    var body: some View {
        if let status = library.offlineGroupStates[itemID], status.saveable > 0 || status.hasCopies {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    if status.hasCopies {
                        groupMenu(status)
                    } else {
                        Button {
                            library.saveOffline(itemID: itemID)
                        } label: {
                            Label(saveTitle, systemImage: "arrow.down.circle")
                        }
                    }
                    if status.hasCopies, status.saveable > 0 {
                        Text(kind == .audiobook ? "\(status.saved) of \(status.saveable) files saved" : "\(status.saved) of \(status.saveable) episodes saved")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(library.isChangingOfflineCopy(for: itemID))
                if let progress = status.progress {
                    ProgressView(value: progress)
                        .frame(maxWidth: 240)
                        .accessibilityLabel("Offline download progress")
                }
                if status.state == .failed, !status.error.isEmpty {
                    Text(status.error).font(.callout).foregroundStyle(.secondary)
                }
            }
            .confirmationDialog("Remove Offline Copies?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove Offline Copies", role: .destructive) { library.deleteOfflineGroup(itemID) }
            } message: {
                Text("This removes the offline copies for “\(title)” from this Mac.")
            }
        }
    }

    private var saveTitle: LocalizedStringKey {
        switch kind {
        case .season: return "Save Season Offline"
        case .audiobook: return "Save Book Offline"
        default: return "Save Show Offline"
        }
    }

    private func groupMenu(_ status: OfflineGroupState) -> some View {
        Menu {
            switch status.state {
            case .queued, .running:
                Button("Pause") { library.pauseOfflineGroup(itemID) }
            case .paused:
                Button("Resume") { library.resumeOfflineGroup(itemID) }
            case .failed:
                Button("Try Again") { library.resumeOfflineGroup(itemID) }
            case .outdated:
                Button("Save Again") { library.saveOffline(itemID: itemID) }
            case nil:
                Button(kind == .audiobook ? "Save Remaining Files" : "Save Remaining Episodes") { library.saveOffline(itemID: itemID) }
            case .done:
                EmptyView()
            }
            Button("Remove Offline Copies…", role: .destructive) { confirmsRemoval = true }
        } label: {
            Label(status.state?.title ?? saveTitle,
                  systemImage: status.state == .done ? "checkmark.circle" : "arrow.down.circle")
        }
    }
}

struct OfflineSaveButton: View {
    @ObservedObject var library: MediaLibrary
    let item: LibraryItem
    var fileID: Int64? = nil

    var body: some View {
        if let download = library.offlineDownload(for: item.id, fileID: fileID) {
            DownloadMenu(library: library, download: download)
        } else if item.canSave {
            Button {
                library.saveOffline(itemID: item.id, fileID: fileID)
            } label: {
                Label("Save Offline", systemImage: "arrow.down.circle")
            }
            .disabled(library.isChangingOfflineCopy(for: item.id))
        }
    }
}

struct OfflineDownloadsView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession

    var body: some View {
        Group {
            if library.downloads.isEmpty && library.exports.isEmpty {
                if library.isLoadingDownloads {
                    ProgressView("Loading downloads…")
                } else {
                    VStack(spacing: 8) {
                        Text("No Downloads").font(.title2)
                        Text("Use Save Offline or Save As… on a library title.")
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding()
                }
            } else {
                List {
                    if !library.downloads.isEmpty {
                        Section("Saved Offline") {
                            ForEach(library.downloads.reversed()) { row($0) }
                        }
                    }
                    if !library.exports.isEmpty {
                        Section("Exports") {
                            ForEach(library.exports.reversed()) { row($0) }
                        }
                    }
                }
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle("Downloads")
    }

    private func row(_ download: LibraryDownload) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(download.title).font(.headline)
                if download.kind == .export {
                    Text(URL(fileURLWithPath: download.path).lastPathComponent)
                        .foregroundStyle(.secondary).font(.callout)
                }
                progress(for: download)
                if download.state == .failed, !download.error.isEmpty {
                    Text(download.error).foregroundStyle(.secondary).font(.callout).textSelection(.enabled)
                }
            }
            Spacer()
            if download.state == .done {
                if download.kind == .export {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: download.path)])
                    }
                    .buttonStyle(.borderless)
                } else {
                    Button {
                        library.playDownload(download, session: session)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderless)
                }
            }
            DownloadMenu(library: library, download: download)
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func progress(for download: LibraryDownload) -> some View {
        if download.state == .done {
            Text(byteCount(download.size)).foregroundStyle(.secondary)
        } else if let fraction = download.fraction, download.state != .outdated {
            ProgressView(value: fraction) {
                Text("\(byteCount(download.bytesDone)) of \(byteCount(download.size))")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            .frame(maxWidth: 260)
        }
    }

    private func byteCount(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}

private struct DownloadMenu: View {
    @ObservedObject var library: MediaLibrary
    let download: LibraryDownload
    @State private var confirmsRemoval = false

    var body: some View {
        Menu {
            switch download.state {
            case .queued, .running:
                Button("Pause") { library.pauseDownload(download) }
            case .paused:
                Button("Resume") { library.resumeDownload(download) }
            case .failed:
                Button("Try Again") { library.resumeDownload(download) }
            case .outdated:
                Button("Save Again") { library.saveOffline(itemID: download.itemId, fileID: download.fileId) }
            case .done:
                EmptyView()
            }
            if download.kind == .export, download.state == .done {
                Button("Remove from Downloads") { library.deleteDownload(download) }
            } else {
                Button(download.kind == .export ? "Cancel Export…" : "Remove Offline Copy…",
                       role: .destructive) { confirmsRemoval = true }
            }
        } label: {
            Label(status, systemImage: download.state == .done ? "checkmark.circle" : "arrow.down.circle")
        }
        .disabled(library.isChangingOfflineCopy(for: download.itemId))
        .confirmationDialog(download.kind == .export ? "Cancel Export?" : "Remove Offline Copy?",
                            isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button(download.kind == .export ? "Cancel Export" : "Remove Offline Copy",
                   role: .destructive) { library.deleteDownload(download) }
        } message: {
            if download.kind == .export {
                Text("This stops the export and removes its partial file.")
            } else {
                Text("This removes the copy of “\(download.title)” from this Mac.")
            }
        }
    }

    private var status: LocalizedStringKey {
        guard download.kind == .export else { return download.state.title }
        switch download.state {
        case .queued: return "Waiting to Export"
        case .running: return "Exporting"
        case .done: return "Exported"
        case .failed: return "Export Failed"
        default: return download.state.title
        }
    }
}
