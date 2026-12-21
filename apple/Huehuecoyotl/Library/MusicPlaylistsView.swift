import SwiftUI

struct MusicPlaylists: Decodable {
    let smart: [MusicPlaylistCard]
    let mine: [MusicPlaylistCard]
}

struct MusicPlaylistCard: Decodable, Identifiable {
    let key: String
    let id: Int64
    let name: String
    let smart: String
    let count: Int
    let durationMs: Int64
    let covers: [String]

    var isPersonal: Bool { smart.isEmpty && id > 0 }

    var title: String {
        switch smart {
        case "hires": String(localized: "Hi-Res Gems")
        case "most_played": String(localized: "Most Played")
        case "recently_added": String(localized: "Recently Added")
        case "not_played": String(localized: "Not Played Yet")
        case "saved": String(localized: "Saved Offline")
        case "forgotten": String(localized: "Forgotten Favourites")
        default: name
        }
    }

    var rule: String? {
        switch smart {
        case "hires": String(localized: "High-resolution lossless tracks")
        case "most_played": String(localized: "Your 50 most-played tracks")
        case "recently_added": String(localized: "Tracks from albums added in the last 30 days")
        case "not_played": String(localized: "Tracks you haven’t played yet")
        case "saved": String(localized: "Tracks saved for offline listening")
        case "forgotten": String(localized: "Tracks played at least five times, with no plays in roughly six months")
        default: nil
        }
    }
}

struct MusicPlaylist: Decodable {
    let card: MusicPlaylistCard
    let entries: [MusicPlaylistEntry]
}

struct MusicPlaylistEntry: Decodable, Identifiable, Equatable {
    let position: Int
    let itemId: Int64
    let fileId: Int64?
    let title: String
    let artist: String
    let album: String
    let albumId: Int64
    let durationMs: Int64
    let format: String
    let hires: Bool

    var id: Int { position }
}

struct MusicPlaylistsView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let showAlbum: (Int64, Int64?) -> Void
    let openPlaylist: (MusicPlaylistCard) -> Void
    @Binding var createsPlaylist: Bool
    @Environment(\.libraryScrollPosition) private var scrollPosition
    @State private var expandedTrack: String?
    @State private var showsNameEditor = false
    @State private var confirmsDeletion = false
    @State private var editing: MusicPlaylistCard?
    @State private var name = ""

    var body: some View {
        VStack(spacing: 0) {
            if let error = library.playlistError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .padding(10)
            }
            if library.playlistKey != nil {
                if let playlist = library.musicPlaylist {
                    detail(playlist)
                } else if library.playlistError == nil {
                    ProgressView("Loading playlist…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if let lists = library.musicPlaylists {
                ScrollViewReader { proxy in
                    List {
                        Section("Personal Playlists") {
                            if lists.mine.isEmpty {
                                Button("Create a Playlist…") { editName(nil) }
                                    .disabled(library.isChangingPlaylist)
                            }
                            ForEach(lists.mine, id: \.key) { cardRow($0).id($0.key) }
                        }
                        Section("Smart Playlists") {
                            ForEach(lists.smart, id: \.key) { cardRow($0).id($0.key) }
                        }
                    }
                    .onAppear {
                        if let key = scrollPosition?.playlistKey { proxy.scrollTo(key, anchor: .center) }
                    }
                }
            } else if library.playlistError == nil {
                ProgressView("Loading playlists…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(library.musicPlaylist?.card.title ?? String(localized: "Music"))
        .onChange(of: createsPlaylist) { create in
            if create {
                createsPlaylist = false
                editName(nil)
            }
        }
        .alert(editing == nil ? "New Playlist" : "Rename Playlist", isPresented: $showsNameEditor) {
            TextField("Playlist Name", text: $name)
            Button(editing == nil ? "Create" : "Rename") {
                if let editing {
                    library.renameMusicPlaylist(editing, to: name)
                } else {
                    library.createMusicPlaylist(named: name)
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this playlist?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            if let playlist = library.musicPlaylist {
                Button("Delete Playlist", role: .destructive) { library.deleteMusicPlaylist(playlist.card) }
            }
        }
        .onAppear { library.refreshMusicPlaylists() }
    }

    private func editName(_ card: MusicPlaylistCard?) {
        editing = card
        name = card?.name ?? ""
        showsNameEditor = true
    }

    private func cardRow(_ card: MusicPlaylistCard) -> some View {
        Button {
            scrollPosition?.playlistKey = card.key
            openPlaylist(card)
        } label: {
            HStack(spacing: 12) {
                LibraryArtwork(path: card.covers.first ?? "", symbol: card.isPersonal ? "music.note.list" : "sparkles",
                               width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title).font(.headline)
                    if let rule = card.rule { Text(rule).foregroundStyle(.secondary) }
                }
                Spacer()
                Text(card.count == 1 ? "1 track" : "\(card.count) tracks")
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Play") { library.playMusicPlaylist(card, session: session) }
                .disabled(card.count == 0 || library.isPreparingMusicPlayback)
            Button("Shuffle") { library.playMusicPlaylist(card, shuffle: true, session: session) }
                .disabled(card.count == 0 || library.isPreparingMusicPlayback)
        }
    }

    private func detail(_ playlist: MusicPlaylist) -> some View {
        let card = playlist.card
        return ScrollViewReader { proxy in
            List {
                VStack(alignment: .leading, spacing: 10) {
                    Text(card.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if let rule = card.rule { Text(rule).foregroundStyle(.secondary) }
                    HStack {
                        Text(card.count == 1 ? "1 track" : "\(card.count) tracks")
                        if card.durationMs > 0 { MusicDuration(milliseconds: card.durationMs) }
                    }
                    .foregroundStyle(.secondary)
                    HStack {
                        Button {
                            library.playMusicPlaylist(card, session: session)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(playlist.entries.isEmpty || library.isPreparingMusicPlayback)
                        Button {
                            library.playMusicPlaylist(card, shuffle: true, session: session)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .disabled(playlist.entries.isEmpty || library.isPreparingMusicPlayback)
                        Button {
                            library.saveMusicPlaylist(card)
                        } label: {
                            Label("Save Offline", systemImage: "arrow.down.circle")
                        }
                        .disabled(playlist.entries.isEmpty || library.isSavingPlaylist)
                        if card.isPersonal {
                            Menu("Manage") {
                                Button("Rename…") { editName(card) }
                                Button("Delete Playlist…", role: .destructive) { confirmsDeletion = true }
                            }
                            .disabled(library.isChangingPlaylist)
                        }
                    }
                    if let notice = library.playlistNotice { Text(notice).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 14)
                if playlist.entries.isEmpty {
                    Text(card.isPersonal ? "Use Add to Playlist on an album or track." : "No tracks match this playlist yet.")
                        .foregroundStyle(.secondary)
                }
                let currentPosition = library.currentEntry(in: playlist)
                ForEach(playlist.entries) { entry in
                    songRow(entry, in: playlist, current: entry.position == currentPosition).id(entry.position)
                }
                .onMove { offsets, insertion in
                    guard offsets.count == 1, let from = offsets.first else { return }
                    let destination = insertion > from ? insertion - 1 : insertion
                    library.movePlaylistTrack(playlist.entries[from], to: destination)
                }
                .moveDisabled(!card.isPersonal || library.isChangingPlaylist)
            }
            .onAppear {
                if let entry = scrollPosition?.playlistEntry { proxy.scrollTo(entry, anchor: .center) }
            }
        }
    }

    private func songRow(_ entry: MusicPlaylistEntry, in playlist: MusicPlaylist, current: Bool) -> some View {
        let credits = [entry.artist, entry.album].filter { !$0.isEmpty }.joined(separator: " · ")
        return MusicTrackRow(identifier: "playlist-\(entry.position)", title: entry.title, subtitle: credits,
                             durationMs: entry.durationMs, format: entry.format,
                             playback: current ? .init(status: session.music?.status) : nil,
                             information: .init(artist: entry.artist, release: entry.album, format: entry.format,
                                                showRelease: entry.albumId > 0 ? {
                                                    scrollPosition?.playlistEntry = entry.position
                                                    showAlbum(entry.albumId, nil)
                                                } : nil),
                             expandedTrack: $expandedTrack,
                             canPlay: !library.isPreparingMusicPlayback && !library.isChangingPlaylist) {
            library.playMusicPlaylist(playlist.card, selected: entry, session: session)
        } actions: {
            MusicEnqueueActions(library: library, session: session, itemID: entry.itemId)
            if entry.albumId > 0 {
                Button("Show Album") {
                    scrollPosition?.playlistEntry = entry.position
                    showAlbum(entry.albumId, nil)
                }
            }
            MusicMatchActions(library: library, itemID: entry.itemId, kind: .track, title: entry.title, artist: entry.artist)
            if playlist.card.isPersonal {
                Divider()
                Button("Move Up") { library.movePlaylistTrack(entry, to: entry.position - 1) }
                    .disabled(entry.position == 0 || library.isChangingPlaylist)
                Button("Move Down") { library.movePlaylistTrack(entry, to: entry.position + 1) }
                    .disabled(entry.position >= playlist.entries.count - 1 || library.isChangingPlaylist)
                Button("Remove from Playlist", role: .destructive) { library.movePlaylistTrack(entry, to: -1) }
                    .disabled(library.isChangingPlaylist)
            }
        }
    }
}

struct AddToMusicPlaylistSheet: View {
    @ObservedObject var library: MediaLibrary
    let item: MediaLibrary.PlaylistAddition
    @State private var selectedID: Int64?
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add to Playlist").font(.title2.bold())
            if let playlists = library.musicPlaylists {
                if !playlists.mine.isEmpty {
                    List(playlists.mine, id: \.id, selection: $selectedID) { card in
                        Text(card.name).tag(card.id)
                    }
                    .frame(minHeight: 140)
                }
            } else if library.playlistError == nil {
                ProgressView("Loading playlists…")
            }
            TextField("New Playlist Name", text: $name)
            if let error = library.playlistError { Text(error).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { library.cancelPlaylistAddition() }.keyboardShortcut(.cancelAction)
                Button(trimmedName.isEmpty ? "Add" : "Create and Add") {
                    if !trimmedName.isEmpty {
                        library.createMusicPlaylist(named: trimmedName, adding: item)
                    } else if let selected {
                        library.addToMusicPlaylist(selected, item: item)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty && selected == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 420)
        .disabled(library.isChangingPlaylist)
        .interactiveDismissDisabled(library.isChangingPlaylist)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selected: MusicPlaylistCard? { library.musicPlaylists?.mine.first { $0.id == selectedID } }
}
