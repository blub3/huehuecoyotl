import HuehuecoyotlPlayback
import SwiftUI
import UniformTypeIdentifiers

struct LibraryWindow: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let openFile: () -> Void
    let openURL: () -> Void

    @State private var selection: Destination? = .home
    @State private var lastLibraryDestination: Destination = .home
    @State private var showsFolderPicker = false
    @State private var folderContent: LibrarySource.Content = .video
    @State private var replacingRoot: String?
    @State private var pendingRemoval: LibrarySource?
    @State private var selectedTitleID: Int64?
    @State private var selectedEpisodeID: Int64?
    @State private var preferredSeason: Int64?
    @State private var musicSection: MediaLibrary.Collection = .album
    @State private var musicDetails: [MusicPage] = []

    private enum Destination: Hashable {
        case home, movies, shows, music, search, sources, network, player, queue, musicQueue, downloads
    }

    private struct MusicPage: Equatable {
        let id: Int64
        let kind: MediaLibrary.DetailKind
    }

    private var showsPlayer: Bool {
        selection == .player || ((selection == .home || selection == nil) &&
                                 session.source == nil && library.recent.isEmpty)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Home", systemImage: "house").tag(Destination.home)
                Label("Movies", systemImage: "film").tag(Destination.movies)
                Label("Shows", systemImage: "tv").tag(Destination.shows)
                Label("Music", systemImage: "music.note").tag(Destination.music)
                Label("Search", systemImage: "magnifyingglass").tag(Destination.search)
                Label("Downloads", systemImage: "arrow.down.circle").tag(Destination.downloads)
                Label("Sources", systemImage: "folder").tag(Destination.sources)
                Label("Network Shares", systemImage: "network").tag(Destination.network)
                if session.source != nil || selection == .player {
                    Label("Now Playing", systemImage: "play.circle").tag(Destination.player)
                }
                Label("Playback Queue", systemImage: "list.bullet").tag(Destination.queue)
                Label("Music Queue", systemImage: "music.note.list").tag(Destination.musicQueue)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 140, ideal: 180)
        } detail: {
            ZStack {
                if session.source != nil || showsPlayer {
                    // Keep the renderer attached while another library destination is visible.
                    PlayerWindow(session: session, library: library, visible: showsPlayer,
                                 openFile: openFile, openURL: openURL,
                                 showQueue: { selection = library.nowPlayingMusic == nil ? .queue : .musicQueue },
                                 close: {
                        library.stopPlayback(session: session)
                        selection = lastLibraryDestination
                    })
                    .opacity(showsPlayer ? 1 : 0)
                    .disabled(!showsPlayer)
                    .allowsHitTesting(showsPlayer)
                    .accessibilityHidden(!showsPlayer)
                }
                if !showsPlayer { libraryPage }
            }
        }
        .onAppear {
            if session.source != nil { selection = .player }
        }
        .onChange(of: library.playerPresentation) { _ in selection = .player }
        .onChange(of: selection) { section in
            let destination = section ?? .home
            guard destination != .player, destination != .queue, destination != .musicQueue,
                  destination != lastLibraryDestination else { return }
            lastLibraryDestination = destination
            selectedTitleID = nil
            selectedEpisodeID = nil
            preferredSeason = nil
            musicDetails.removeAll()
            library.showDetails(nil)
            switch section {
            case .movies: library.select(.movie)
            case .shows: library.select(.show)
            case .music: library.select(musicSection)
            default: break
            }
        }
        .fileImporter(isPresented: $showsFolderPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder):
                library.addFolder(folder, content: folderContent, replacingRoot: replacingRoot)
            case .failure(let error):
                library.errorMessage = error.localizedDescription
            }
            replacingRoot = nil
        }
        .sheet(isPresented: Binding(
            get: { library.matching != nil },
            set: { if !$0 { library.closeMatching() } }
        )) {
            if let item = library.matching?.item {
                VideoMatchSheet(library: library, item: item) { itemID in
                    library.closeMatching()
                    showTitle(itemID)
                }
            }
        }
        .alert("Media Library", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? "")
        }
        .alert("Replace Existing Files?", isPresented: Binding(
            get: { !library.exportConflicts.isEmpty },
            set: { _ in }
        )) {
            Button("Cancel", role: .cancel) { library.cancelExportReplacement() }
            Button("Replace", role: .destructive) { library.confirmExportReplacement() }
        } message: {
            if let path = library.exportConflicts.first {
                let file = URL(fileURLWithPath: path)
                if library.exportConflicts.count == 1 {
                    Text("“\(file.lastPathComponent)” already exists in the selected folder.")
                } else {
                    Text("\(library.exportConflicts.count) files already exist in “\(file.deletingLastPathComponent().lastPathComponent)”.")
                }
            }
        }
    }

    @ViewBuilder
    private var libraryPage: some View {
        if selection == .home || selection == nil {
            home
        } else if selection == .sources {
            sources
        } else if selection == .network {
            NetworkBrowser(library: library) { entry in
                library.playNetwork(entry, session: session)
            }
        } else if selection == .queue {
            PlaybackQueueView(library: library, session: session)
        } else if selection == .musicQueue {
            MusicQueueView(library: library, session: session)
        } else if selection == .downloads {
            OfflineDownloadsView(library: library, session: session)
        } else if selection == .music, let page = musicDetails.last {
            musicDetail(page)
                .id(page.id)
                .toolbar { backButton }
        } else if let itemID = selectedEpisodeID ?? selectedTitleID {
            LibraryDetailView(library: library, itemID: itemID, preferredSeason: $preferredSeason,
                              play: { library.play(itemID: $0, session: session) },
                              showEpisode: { showEpisode($0) },
                              fixMatch: { library.beginMatching($0) })
                .id(itemID)
                .toolbar { backButton }
        } else {
            LibraryCatalogView(library: library, session: session, searchAll: selection == .search,
                               showItem: showCatalogItem, showSources: { selection = .sources },
                               addMusicFolder: { chooseFolder(content: .music) },
                               selectMusicSection: { section in
                                   musicSection = section
                                   library.select(section)
                               }, showAlbum: { showMusicPage($0, kind: .album) })
        }
    }

    @ViewBuilder
    private func musicDetail(_ page: MusicPage) -> some View {
        if page.kind == .artist {
            ArtistDetailView(library: library, session: session, itemID: page.id,
                             showAlbum: { showMusicPage($0, kind: .album) })
        } else {
            AlbumDetailView(library: library, session: session, itemID: page.id,
                            openArtist: { showMusicPage($0, kind: .artist) })
        }
    }

    private var backButton: some View {
        Button(action: backFromDetails) { Label("Back", systemImage: "chevron.left") }
            .help("Back")
    }

    private var home: some View {
        List {
            Section("Continue Watching") {
                ForEach(library.recent) { item in
                    Button {
                        library.play(item, session: session)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.circle")
                                .font(.title2)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.title)
                                    .font(.headline)
                                if item.durationMs > 0 {
                                    ProgressView(value: Double(item.positionMs), total: Double(item.durationMs))
                                        .frame(maxWidth: 240)
                                        .accessibilityLabel("Watched progress")
                                }
                            }
                            Spacer()
                            Text(Duration.milliseconds(item.positionMs).formatted(.time(pattern: .hourMinuteSecond)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Resume") { library.play(item, session: session) }
                        Button("Start Over") { library.play(item, session: session, startOver: true) }
                        Button("Play Next") { library.enqueue(PlaybackQueueEntry(item), next: true) }
                        Button("Add to Queue") { library.enqueue(PlaybackQueueEntry(item), next: false) }
                        Button("Mark as Watched") { library.setWatched(true, itemID: item.id) }
                    }
                }
            }
        }
        .navigationTitle("Home")
        .toolbar {
            Button(action: openFile) { Label("Open File…", systemImage: "folder") }
            Button(action: openURL) { Label("Open URL…", systemImage: "link") }
        }
    }

    private var sources: some View {
        Group {
            if library.sources.isEmpty {
                VStack(spacing: 12) {
                    Label("No folders added", systemImage: "folder")
                        .font(.title2)
                    Text("Add a folder with movies, shows, or music.")
                        .foregroundStyle(.secondary)
                    Button("Add Folder…") { chooseFolder() }
                        .buttonStyle(.borderedProminent)
                        .disabled(library.isChangingSource)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(library.sources) { source in
                    sourceRow(source)
                }
            }
        }
        .navigationTitle("Sources")
        .toolbar {
            if !library.sources.isEmpty {
                Button {
                    chooseFolder()
                } label: {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }
                .disabled(library.isChangingSource)
            }
            Button {
                chooseFolder(content: .music)
            } label: {
                Label("Add Music Folder…", systemImage: "music.note")
            }
            .disabled(library.isChangingSource)
        }
        .confirmationDialog("Remove folder from the library?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { source in
            Button("Remove Folder", role: .destructive) { library.remove(source) }
        } message: { _ in
            Text("The folder and its files will stay on disk.")
        }
    }

    private func sourceRow(_ source: LibrarySource) -> some View {
        let scan = library.scanStatus[source.id]
        let granted = library.hasAccess(to: source)
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(source.name)
                    .font(.headline)
                Text(source.root)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if source.content == .music {
                    Label("Music", systemImage: "music.note")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !granted {
                    Text("Folder access is needed")
                        .foregroundStyle(.secondary)
                } else if scan?.running ?? source.scanning {
                    ProgressView("Scanning…")
                        .controlSize(.small)
                } else if let message = scan?.message, !message.isEmpty {
                    Text(message)
                        .foregroundStyle(.secondary)
                } else if source.connecting {
                    ProgressView("Connecting…")
                        .controlSize(.small)
                } else if !source.online {
                    Text("Network folder unavailable")
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(source.files) files")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !source.isLocal {
                Button("Browse") {
                    selection = .network
                    library.connectNetwork(source)
                }
            }
            if granted {
                Button("Rescan") { library.rescan(source) }
                    .disabled((scan?.running ?? source.scanning) || library.isChangingSource)
            } else {
                Button("Grant Access…") { chooseFolder(replacing: source.root, content: source.content) }
                    .disabled(library.isChangingSource)
            }
            Button("Remove…") { pendingRemoval = source }
                .disabled(library.isChangingSource)
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 6)
    }

    private func chooseFolder(replacing root: String? = nil, content: LibrarySource.Content = .video) {
        replacingRoot = root
        folderContent = content
        showsFolderPicker = true
    }

    private func showTitle(_ itemID: Int64) {
        if selectedTitleID != itemID {
            selectedTitleID = itemID
            preferredSeason = nil
        }
        selectedEpisodeID = nil
        library.showDetails(itemID)
    }

    private func showCatalogItem(_ item: LibraryItem) {
        switch item.kind {
        case .album: showMusicPage(item.id, kind: .album)
        case .artist: showMusicPage(item.id, kind: .artist)
        case .track: library.playTracks(startingAt: item.id, session: session)
        default: showTitle(item.id)
        }
    }

    private func showMusicPage(_ id: Int64, kind: MediaLibrary.DetailKind) {
        let page = MusicPage(id: id, kind: kind)
        if let position = musicDetails.firstIndex(of: page) {
            musicDetails.removeSubrange(musicDetails.index(after: position)..<musicDetails.endIndex)
        } else {
            musicDetails.append(page)
        }
        library.showDetails(page.id, kind: page.kind)
    }

    private func showEpisode(_ item: LibraryItem) {
        selectedEpisodeID = item.id
        library.showDetails(item.id)
    }

    private func backFromDetails() {
        if selection == .music {
            _ = musicDetails.popLast()
            library.showDetails(musicDetails.last?.id, kind: musicDetails.last?.kind ?? .video)
        } else if selectedEpisodeID != nil {
            selectedEpisodeID = nil
            library.showDetails(selectedTitleID)
        } else {
            selectedTitleID = nil
            preferredSeason = nil
            library.showDetails(nil)
        }
    }
}
