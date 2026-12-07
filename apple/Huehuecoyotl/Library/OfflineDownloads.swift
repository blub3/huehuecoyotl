import SwiftUI

struct OfflineDownload: Decodable, Identifiable {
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
    let itemId: Int64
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

struct OfflineGroupState: Decodable, Equatable {
    let state: OfflineDownload.State?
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
    let item: LibraryItem
    @State private var confirmsRemoval = false

    var body: some View {
        if let status = library.offlineGroupStates[item.id], status.saveable > 0 || status.hasCopies {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    if status.hasCopies {
                        groupMenu(status)
                    } else {
                        Button {
                            library.saveOffline(itemID: item.id)
                        } label: {
                            Label(saveTitle, systemImage: "arrow.down.circle")
                        }
                    }
                    if status.hasCopies, status.saveable > 0 {
                        Text("\(status.saved) of \(status.saveable) episodes saved")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(library.isChangingOfflineCopy(for: item.id))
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
                Button("Remove Offline Copies", role: .destructive) { library.deleteOfflineGroup(item.id) }
            } message: {
                Text("This removes the offline episodes in “\(item.title)” from this Mac.")
            }
        }
    }

    private var saveTitle: LocalizedStringKey {
        item.kind == .season ? "Save Season Offline" : "Save Show Offline"
    }

    private func groupMenu(_ status: OfflineGroupState) -> some View {
        Menu {
            switch status.state {
            case .queued, .running:
                Button("Pause") { library.pauseOfflineGroup(item.id) }
            case .paused:
                Button("Resume") { library.resumeOfflineGroup(item.id) }
            case .failed:
                Button("Try Again") { library.resumeOfflineGroup(item.id) }
            case .outdated:
                Button("Save Again") { library.saveOffline(itemID: item.id) }
            case nil:
                Button("Save Remaining Episodes") { library.saveOffline(itemID: item.id) }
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

    var body: some View {
        if let download = library.offlineDownload(for: item.id) {
            OfflineDownloadMenu(library: library, download: download)
        } else if item.canSave {
            Button {
                library.saveOffline(itemID: item.id)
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
            if library.downloads.isEmpty {
                if library.isLoadingDownloads {
                    ProgressView("Loading downloads…")
                } else {
                    VStack(spacing: 8) {
                        Text("No Offline Downloads").font(.title2)
                        Text("Save a network movie, episode, season, or show to watch it offline.")
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding()
                }
            } else {
                List(library.downloads.reversed()) { download in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(download.title).font(.headline)
                            progress(for: download)
                            if download.state == .failed, !download.error.isEmpty {
                                Text(download.error)
                                    .foregroundStyle(.secondary)
                                    .font(.callout)
                                    .textSelection(.enabled)
                            }
                        }
                        Spacer()
                        if download.state == .done {
                            Button {
                                library.playDownload(download, session: session)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderless)
                        }
                        OfflineDownloadMenu(library: library, download: download)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle("Downloads")
    }

    @ViewBuilder
    private func progress(for download: OfflineDownload) -> some View {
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

private struct OfflineDownloadMenu: View {
    @ObservedObject var library: MediaLibrary
    let download: OfflineDownload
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
            Button("Remove Offline Copy…", role: .destructive) { confirmsRemoval = true }
        } label: {
            Label(download.state.title, systemImage: download.state == .done ? "checkmark.circle" : "arrow.down.circle")
        }
        .disabled(library.isChangingOfflineCopy(for: download.itemId))
        .confirmationDialog("Remove Offline Copy?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove Offline Copy", role: .destructive) { library.deleteDownload(download) }
        } message: {
            Text("This removes the copy of “\(download.title)” from this Mac.")
        }
    }
}
