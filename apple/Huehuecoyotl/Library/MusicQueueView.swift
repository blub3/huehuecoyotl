import SwiftUI

struct MusicQueueView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    @State private var confirmsClear = false

    var body: some View {
        Group {
            if let queue = library.musicQueue {
                if queue.count == 0 {
                    VStack(spacing: 8) {
                        Label("The music queue is empty", systemImage: "music.note.list")
                            .font(.headline)
                        Text("Use Play Next or Add to Queue on a track.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    queueList(queue)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Music Queue")
        .toolbar {
            MusicQueueModeControls(library: library, session: session)
            if library.canResumeMusicQueue {
                Button {
                    library.resumeMusicQueue(session: session)
                } label: {
                    Label("Resume Queue", systemImage: "play.fill")
                }
            }
            if let queue = library.musicQueue, queue.count > 0 {
                Button {
                    confirmsClear = true
                } label: {
                    Label("Clear Music Queue", systemImage: "trash")
                }
                .disabled(library.isChangingMusicQueue)
            }
        }
        .confirmationDialog("Clear the music queue?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear Queue", role: .destructive) {
                library.clearMusicQueue(session: session)
            }
        }
    }

    private func queueList(_ queue: MusicQueue) -> some View {
        ScrollViewReader { proxy in
            List {
                ForEach(queue.entries, id: \.index) { entry in
                    HStack(spacing: 10) {
                        Image(systemName: entry.index == queue.position && library.nowPlayingMusic != nil
                              ? "speaker.wave.2.fill" : "music.note")
                            .foregroundStyle(entry.index == queue.position ? Color.accentColor : .secondary)
                            .frame(width: 20)
                            .accessibilityLabel(entry.index == queue.position ? "Current track" : "")
                        LibraryArtwork(path: entry.poster, symbol: "music.note", width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title)
                            let credit = [entry.artists, entry.album].filter { !$0.isEmpty }.joined(separator: " · ")
                            if !credit.isEmpty { Text(credit).font(.callout).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        MusicDuration(milliseconds: entry.durationMs)
                    }
                    .contentShape(Rectangle())
                    .contextMenu { entryActions(entry, queue: queue) }
                    .id(entry.index)
                }
                .onMove { offsets, destination in
                    guard offsets.count == 1, let from = offsets.first else { return }
                    let to = destination > from ? destination - 1 : destination
                    guard queue.entries.indices.contains(to) else { return }
                    library.moveMusic(queue.entries[from], to: queue.entries[to].index, session: session)
                }
                .moveDisabled(library.isChangingMusicQueue)
            }
            .onAppear { proxy.scrollTo(queue.position, anchor: .center) }
            .onChange(of: queue.shuffle) { _ in proxy.scrollTo(queue.position, anchor: .center) }
        }
    }

    private func entryActions(_ entry: MusicQueueEntry, queue: MusicQueue) -> some View {
        Group {
            Button("Play from Here") { library.jumpToMusic(entry, session: session) }
            Button("Add to Playlist…") { library.choosePlaylist(for: entry.trackId) }
                .disabled(library.isChangingPlaylist)
            MusicMatchActions(library: library, itemID: entry.trackId, kind: .track, title: entry.title, artist: entry.artists)
            Button("Move Up") { library.moveMusic(entry, to: entry.index - 1, session: session) }
                .disabled(entry.index == 0)
            Button("Move Down") { library.moveMusic(entry, to: entry.index + 1, session: session) }
                .disabled(entry.index + 1 == queue.count)
            Divider()
            Button("Remove from Queue", role: .destructive) { library.removeMusic(entry, session: session) }
        }
        .disabled(library.isChangingMusicQueue)
    }
}

struct MusicQueueModeControls: View {
    @ObservedObject var library: MediaLibrary
    let session: MacPlaybackSession

    var body: some View {
        if let queue = library.musicQueue {
            Group {
                Toggle(isOn: Binding(
                    get: { library.musicQueue?.shuffle ?? false },
                    set: { library.setMusicQueueMode(shuffle: $0, session: session) }
                )) {
                    Label("Shuffle", systemImage: "shuffle")
                }
                .toggleStyle(.button)
                .help(queue.shuffle ? "Shuffle On" : "Shuffle Off")

                Button {
                    library.setMusicQueueMode(repeatMode: queue.repeatMode.next, session: session)
                } label: {
                    Label(queue.repeatMode.title, systemImage: queue.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundStyle(queue.repeatMode == .off ? Color.secondary : Color.accentColor)
                }
                .help(queue.repeatMode.title)
                .accessibilityHint("Switch to \(queue.repeatMode.next.title)")
            }
            .disabled(library.isChangingMusicQueue)
        }
    }
}

struct MusicEnqueueActions: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let itemID: Int64
    var versionID: Int64?

    var body: some View {
        Group {
            Button("Play Next") {
                library.enqueueMusic(itemID: itemID, next: true, versionID: versionID, session: session)
            }
            Button("Add to Queue") {
                library.enqueueMusic(itemID: itemID, next: false, versionID: versionID, session: session)
            }
        }
        .disabled(library.musicQueue == nil || library.isChangingMusicQueue)
        Button("Add to Playlist…") { library.choosePlaylist(for: itemID, versionID: versionID) }
            .disabled(library.isChangingPlaylist)
        Divider()
        Button("Edit Tags…") { library.editMusicTags(itemID) }
    }
}
