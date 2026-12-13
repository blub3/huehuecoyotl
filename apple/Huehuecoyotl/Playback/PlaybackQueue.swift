import SwiftUI

struct PlaybackQueueEntry: Codable, Identifiable {
    let id: UUID
    let itemID: Int64
    let title: String
    let episodeLabel: String?
    let filePath: String?
    let fileID: Int64?

    init(_ item: LibraryItem, fileID: Int64? = nil) {
        id = UUID()
        itemID = item.id
        title = item.title
        if item.kind == .episode, let season = item.seasonNo, let episode = item.episodeNo {
            episodeLabel = String(localized: "Season \(season), Episode \(episode)")
        } else {
            episodeLabel = nil
        }
        filePath = nil
        self.fileID = fileID
    }

    init(_ item: RecentVideo) {
        id = UUID()
        itemID = item.id
        title = item.title
        episodeLabel = nil
        filePath = item.path
        fileID = nil
    }
}

struct PlaybackQueueView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession

    var body: some View {
        List {
            if let source = session.source {
                Section("Now Playing") {
                    Label(source.title, systemImage: "play.circle")
                }
            }
            Section("Up Next") {
                if library.playbackQueue.isEmpty {
                    if let episode = library.followingEpisode, library.autoplayNextEpisode {
                        Button { library.playNext(session: session) } label: {
                            row(episode, symbol: "forward.end")
                        }
                        .disabled(library.isPreparingPlayback)
                    } else {
                        Text("The queue is empty. Choose Play Next or Add to Queue on a library title.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(library.playbackQueue) { entry in
                        Button { library.playQueued(entry, session: session) } label: {
                            row(entry, symbol: "play.circle")
                        }
                        .buttonStyle(.plain)
                        .disabled(library.isPreparingPlayback)
                        .contextMenu {
                            Button("Play") { library.playQueued(entry, session: session) }
                                .disabled(library.isPreparingPlayback)
                            Button("Move Up") { library.moveInQueue(entry, by: -1) }
                                .disabled(entry.id == library.playbackQueue.first?.id)
                            Button("Move Down") { library.moveInQueue(entry, by: 1) }
                                .disabled(entry.id == library.playbackQueue.last?.id)
                            Button("Remove from Queue") { library.removeFromQueue(entry) }
                        }
                    }
                    .onMove { offsets, destination in
                        library.moveInQueue(from: offsets, to: destination)
                    }
                }
            }
            Toggle("Automatically Play Next Episode", isOn: $library.autoplayNextEpisode)
        }
        .navigationTitle("Playback Queue")
        .toolbar {
            if !library.playbackQueue.isEmpty {
                Button("Clear Queue") { library.clearPlaybackQueue() }
            }
        }
    }

    private func row(_ entry: PlaybackQueueEntry, symbol: String) -> some View {
        Label {
            VStack(alignment: .leading) {
                Text(entry.title)
                if let episode = entry.episodeLabel {
                    Text(episode).font(.callout).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: symbol)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
