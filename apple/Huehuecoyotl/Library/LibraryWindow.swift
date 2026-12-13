import HuehuecoyotlPlayback
import SwiftUI

struct LibraryWindow: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let openFile: () -> Void
    let openURL: () -> Void
    var openSettings: () -> Void = {}
    var openMetadataSettings: () -> Void = {}

    @State private var selection: Destination? = .home
    @State private var utility: Utility?
    @State private var queueFromPlayer = false
    @State private var selectedTitleID: Int64?
    @State private var selectedEpisodeID: Int64?
    @State private var preferredSeason: Int64?
    @State private var musicSection: MediaLibrary.Collection = .album
    @State private var bookSection: MediaLibrary.Collection = .audiobook
    @State private var catalogDetails: [CatalogDetailPage] = []
    @StateObject private var listeningPresentation = ListeningRoomPresentation()
    @Namespace private var listeningArtwork
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Destination: Hashable {
        case home, movies, shows, music, audiobooks, downloads
    }

    private enum Utility { case search, player, queue, musicQueue }

    private struct CatalogDetailPage: Equatable {
        let id: Int64
        let kind: MediaLibrary.DetailKind
    }

    private var showsPlayer: Bool { utility == .player }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Home", systemImage: "house").tag(Destination.home)
                Label("Movies", systemImage: "film").tag(Destination.movies)
                Label("Shows", systemImage: "tv").tag(Destination.shows)
                Label("Music", systemImage: "music.note").tag(Destination.music)
                Label("Audiobooks", systemImage: "headphones").tag(Destination.audiobooks)
                Label("Downloads", systemImage: "arrow.down.circle").tag(Destination.downloads)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 140, ideal: 180)
        } detail: {
            ZStack {
                if showsPlayer, listeningPresentation.stage == .windowed,
                   let track = library.nowPlayingMusic, let music = session.music {
                    listeningRoom(track, playback: music, fullscreen: false)
                        .toolbar {
                            ToolbarItemGroup {
                                Button(action: openFile) { Label("Open File…", systemImage: "folder") }
                                Button(action: openURL) { Label("Open URL…", systemImage: "link") }
                                Button {
                                    library.stopPlayback(session: session)
                                    utility = nil
                                } label: { Label("Close Media", systemImage: "eject") }
                            }
                        }
                } else if session.music == nil, session.source != nil || showsPlayer {
                    // Keep the renderer attached while another library destination is visible.
                    PlayerWindow(session: session, library: library, visible: showsPlayer,
                                 openFile: openFile, openURL: openURL,
                                 showQueue: {
                        queueFromPlayer = true
                        utility = library.nowPlayingMusic == nil ? .queue : .musicQueue
                    }, close: {
                        library.stopPlayback(session: session)
                        utility = nil
                    })
                    .opacity(showsPlayer ? 1 : 0)
                    .disabled(!showsPlayer)
                    .allowsHitTesting(showsPlayer)
                    .accessibilityHidden(!showsPlayer)
                }
                if !showsPlayer {
                    VStack(spacing: 0) {
                        libraryPage
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let track = library.nowPlayingMusic, let music = session.music {
                            ListeningMiniPlayer(library: library, session: session, playback: music, track: track,
                                                artworkNamespace: listeningArtwork) {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) { utility = .player }
                            }
                        } else if let source = session.source {
                            miniPlayer(title: source.title)
                        }
                    }
                    .toolbar { libraryTools }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let receipt = library.artistMergeNotice {
                    HStack {
                        Text("“\(receipt.dropName)” merged into “\(receipt.keepName)”.")
                        Spacer()
                        Button("Undo Merge") { library.undoArtistMerge() }
                            .disabled(library.isUndoingArtistMerge || library.artistMerge != nil)
                            .help("Undo is available for 30 seconds after merging")
                    }
                    .padding(10)
                    .background(.bar)
                    .overlay(alignment: .bottom) { Divider() }
                }
            }
        }
        .background(ListeningRoomWindowAttachment(presentation: listeningPresentation))
        .accessibilityHidden(listeningPresentation.stage != .windowed)
        .overlay {
            if listeningPresentation.stage != .windowed {
                fullscreenMusic
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: listeningPresentation.stage)
        .toolbar(listeningPresentation.stage == .windowed ? .automatic : .hidden, for: .windowToolbar)
        .onChange(of: session.music == nil && !library.isPreparingMusicPlayback) { leftMusic in
            if leftMusic { listeningPresentation.exitFullscreen() }
        }
        .onAppear {
            if session.source != nil { utility = .player }
        }
        .onChange(of: library.playerPresentation) { _ in utility = .player }
        .onChange(of: library.artistMergeNotice) { receipt in
            guard let receipt else { return }
            catalogDetails.removeAll { $0.kind == .artist && $0.id == receipt.drop }
            showCatalogDetailPage(receipt.keep, kind: .artist)
        }
        .onChange(of: selection) { section in
            utility = nil
            resetDetails()
            switch section {
            case .movies: library.select(.movie)
            case .shows: library.select(.show)
            case .music: library.select(musicSection)
            case .audiobooks: library.select(bookSection)
            default: break
            }
        }
        .sheet(item: Binding(get: { library.playlistAddition }, set: { value in
            if value == nil { library.cancelPlaylistAddition() }
        })) { item in
            AddToMusicPlaylistSheet(library: library, item: item)
        }
        .sheet(isPresented: Binding(
            get: { library.musicTagEditor != nil },
            set: { if !$0 { library.closeMusicTagEditor() } }
        )) {
            if let editor = library.musicTagEditor {
                MusicTagEditorSheet(editor: editor) { library.closeMusicTagEditor() }
            }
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
        .sheet(isPresented: Binding(
            get: { library.musicMatching != nil },
            set: { if !$0 { finishMusicMatching() } }
        )) {
            if let flow = library.musicMatching {
                MusicMatchSheet(library: library, flow: flow, close: { finishMusicMatching() },
                                openMetadataSettings: {
                                    finishMusicMatching()
                                    openMetadataSettings()
                                })
            }
        }
        .sheet(isPresented: Binding(
            get: { library.artistMerge != nil },
            set: { if !$0 { library.closeArtistMerge() } }
        )) {
            if let flow = library.artistMerge {
                ArtistMergeSheet(library: library, artistName: flow.name)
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
    private var fullscreenMusic: some View {
        if let track = library.nowPlayingMusic, let music = session.music {
            if listeningPresentation.stage == .ambient {
                ListeningAmbient(track: track, visuals: library.listeningVisuals,
                                 style: listeningPresentation.style, wake: listeningPresentation.wake)
                    .task(id: library.nowPlayingMusicTicket) { library.loadListeningRoom() }
            } else {
                listeningRoom(track, playback: music, fullscreen: true)
            }
        } else {
            ProgressView("Opening Track…").environment(\.colorScheme, .dark)
        }
    }

    private func listeningRoom(_ track: MusicTicket.Metadata, playback: CatalogMusicPlayback,
                               fullscreen: Bool) -> some View {
        ListeningRoom(library: library, session: session, playback: playback,
                      presentation: listeningPresentation, track: track, fullscreen: fullscreen,
                      back: {
                          if fullscreen { listeningPresentation.exitFullscreen() }
                          else { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) { utility = nil } }
                      }, showAlbum: { openListeningDetail($0, kind: .album) },
                      showArtist: { openListeningDetail($0, kind: .artist) },
                      artworkNamespace: listeningArtwork)
    }

    private func openListeningDetail(_ id: Int64, kind: MediaLibrary.DetailKind) {
        listeningPresentation.exitFullscreen()
        utility = nil
        showCatalogDetailPage(id, kind: kind)
    }

    @ViewBuilder
    private var libraryPage: some View {
        if utility == .queue {
            PlaybackQueueView(library: library, session: session)
        } else if utility == .musicQueue {
            MusicQueueView(library: library, session: session)
        } else if utility == nil && (selection == .home || selection == nil) &&
                    selectedTitleID == nil && catalogDetails.isEmpty {
            home
        } else if utility == nil && selection == .downloads {
            OfflineDownloadsView(library: library, session: session)
        } else if let page = catalogDetails.last {
            catalogDetail(page)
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
            LibraryCatalogView(library: library, session: session, searchAll: utility == .search,
                               showItem: showCatalogItem, showSources: openSettings,
                               selectSection: { section in
                                   if section.isAudiobook { bookSection = section }
                                   else { musicSection = section }
                                   library.select(section)
                               }, showAlbum: { showCatalogDetailPage($0, kind: .album) })
        }
    }

    @ToolbarContentBuilder
    private var libraryTools: some ToolbarContent {
        ToolbarItemGroup {
            if utility == .queue || utility == .musicQueue ||
                (utility == .search && selectedTitleID == nil && catalogDetails.isEmpty) {
                Button {
                    utility = queueFromPlayer && (utility == .queue || utility == .musicQueue) ? .player : nil
                    queueFromPlayer = false
                } label: { Label("Back to Library", systemImage: "chevron.left") }
            }
            if utility != .search {
                Button {
                    resetDetails()
                    utility = .search
                } label: { Label("Search Library", systemImage: "magnifyingglass") }
                .keyboardShortcut("f")
            }
            Menu {
                Button("Playback Queue") { openQueue(.queue) }
                Button("Music Queue") { openQueue(.musicQueue) }
            } label: { Label("Queues", systemImage: "list.bullet") }
            Button(action: openSettings) { Label("Settings", systemImage: "gearshape") }
        }
    }

    private func openQueue(_ queue: Utility) {
        queueFromPlayer = false
        utility = queue
    }

    private func miniPlayer(title: String) -> some View {
        HStack(spacing: 13) {
            Button { utility = .player } label: {
                Label(title, systemImage: library.nowPlayingBook != nil ? "headphones" : (library.nowPlayingMusic == nil ? "play.rectangle" : "music.note"))
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)
            .help("Now Playing")
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let fraction = if let book = library.nowPlayingBook, book.durationMs > 0 {
                    min(1, Double(library.bookPosition(session: session)) / Double(book.durationMs))
                } else {
                    session.playbackFraction
                }
                ProgressView(value: fraction)
                    .frame(maxWidth: 240)
                    .accessibilityLabel("Playback progress")
                Button {
                    if library.nowPlayingBook != nil { library.toggleBookPlayback(session: session) }
                    else if session.music?.status.ended == true { library.resumeMusicQueue(session: session) }
                    else { session.togglePlayback() }
                } label: {
                    Label(session.isPlaying ? "Pause" : "Play", systemImage: session.isPlaying ? "pause.fill" : "play.fill")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
            }
            if library.nowPlayingBook == nil {
                Button { openQueue(library.nowPlayingMusic == nil ? .queue : .musicQueue) } label: {
                    Label("Show Queue", systemImage: "list.bullet").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func resetDetails() {
        selectedTitleID = nil
        selectedEpisodeID = nil
        preferredSeason = nil
        catalogDetails.removeAll()
        library.showDetails(nil)
    }

    @ViewBuilder
    private func catalogDetail(_ page: CatalogDetailPage) -> some View {
        if [.book, .bookGroup, .bookSeries].contains(page.kind) {
            AudiobookDetailView(library: library, session: session, isSeries: page.kind == .bookSeries,
                                showBook: { showCatalogDetailPage($0, kind: .book) },
                                showGroup: { showCatalogDetailPage($0, kind: $1 ? .bookSeries : .bookGroup) })
        } else if page.kind == .artist {
            ArtistDetailView(library: library, session: session, itemID: page.id,
                             showAlbum: { showCatalogDetailPage($0, kind: .album) })
        } else {
            AlbumDetailView(library: library, session: session, itemID: page.id,
                            openArtist: { showCatalogDetailPage($0, kind: .artist) })
        }
    }

    private var backButton: some View {
        Button(action: backFromDetails) { Label("Back", systemImage: "chevron.left") }
            .help("Back")
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Home").font(.largeTitle.bold())
                if let featured = library.recent.first {
                    featuredPlayback(featured)
                    if library.recent.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Continue Watching").font(.headline)
                            ForEach(library.recent.dropFirst()) { recent in
                                Button { library.play(recent, session: session) } label: {
                                    Label(recent.title, systemImage: "play.circle")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.borderless)
                                .contextMenu { recentActions(recent) }
                            }
                        }
                    }
                }
                let added = [MediaLibrary.Collection.movie, .show, .album].compactMap { library.homeItems[$0] }
                if !added.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Recently Added").font(.headline)
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(added) { item in
                                Button { showCatalogItem(item) } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        LibraryArtwork(path: item.poster, symbol: item.kind == .album ? "music.note" : "film",
                                                       width: 120, height: 110)
                                        Text(item.title).font(.headline).lineLimit(1)
                                        Text(item.kind == .album ? "Album" : item.kind == .show ? "Show" : "Movie")
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if library.recent.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Add your first source").font(.headline)
                        Text("Choose a folder on this Mac or connect to a network share.").foregroundStyle(.secondary)
                        Button("Open Sources Settings…", action: openSettings).buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(23)
            .frame(maxWidth: 850, alignment: .leading)
        }
        .navigationTitle("Home")
        .task { library.refreshHome() }
        .onChange(of: library.sources.map(\.files)) { _ in library.refreshHome() }
        .toolbar {
            Button(action: openFile) { Label("Open File…", systemImage: "folder") }
            Button(action: openURL) { Label("Open URL…", systemImage: "link") }
        }
    }

    private func featuredPlayback(_ item: RecentVideo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Continue Watching").font(.callout.weight(.medium))
            Text(item.title).font(.system(.largeTitle, design: .serif).weight(.semibold))
            if item.durationMs > item.positionMs {
                let minutes = (item.durationMs - item.positionMs) / 60_000
                Text(minutes < 1 ? "Less than a minute left" : "\(minutes) min left").font(.callout)
            }
            Button { library.play(item, session: session) } label: { Label("Resume", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
                .tint(.white.opacity(0.94))
                .foregroundStyle(Color(red: 0.1, green: 0.23, blue: 0.19))
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .bottomLeading)
        .background(
            LinearGradient(colors: [Color(red: 0.06, green: 0.17, blue: 0.17),
                                    Color(red: 0.19, green: 0.34, blue: 0.29)],
                           startPoint: .bottomLeading, endPoint: .topTrailing),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .contextMenu { recentActions(item) }
    }

    @ViewBuilder
    private func recentActions(_ item: RecentVideo) -> some View {
        Button("Resume") { library.play(item, session: session) }
        Button("Start Over") { library.play(item, session: session, startOver: true) }
        Button("Play Next") { library.enqueue(PlaybackQueueEntry(item), next: true) }
        Button("Add to Queue") { library.enqueue(PlaybackQueueEntry(item), next: false) }
        Button("Mark as Watched") { library.setWatched(true, itemID: item.id) }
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
        case .audiobook: showCatalogDetailPage(item.id, kind: .book)
        case .person: showCatalogDetailPage(item.id, kind: .bookGroup)
        case .bookSeries: showCatalogDetailPage(item.id, kind: .bookSeries)
        case .album: showCatalogDetailPage(item.id, kind: .album)
        case .artist: showCatalogDetailPage(item.id, kind: .artist)
        case .track:
            if utility == .search { library.playMusic(itemID: item.id, session: session) }
            else { library.playTracks(startingAt: item.id, session: session) }
        default: showTitle(item.id)
        }
    }

    private func finishMusicMatching() {
        guard let flow = library.musicMatching, !flow.isUpdating else { return }
        library.closeMusicMatching()
        guard let itemID = flow.completedID, flow.kind != .track else { return }
        let kind: MediaLibrary.DetailKind = flow.kind == .artist ? .artist : .album
        if itemID != flow.itemID, catalogDetails.last?.kind == kind, catalogDetails.last?.id == flow.itemID {
            catalogDetails.removeLast()
        }
        showCatalogDetailPage(itemID, kind: kind)
    }

    private func showCatalogDetailPage(_ id: Int64, kind: MediaLibrary.DetailKind) {
        let page = CatalogDetailPage(id: id, kind: kind)
        if let position = catalogDetails.firstIndex(of: page) {
            catalogDetails.removeSubrange(catalogDetails.index(after: position)..<catalogDetails.endIndex)
        } else {
            catalogDetails.append(page)
        }
        library.showDetails(page.id, kind: page.kind)
    }

    private func showEpisode(_ item: LibraryItem) {
        selectedEpisodeID = item.id
        library.showDetails(item.id)
    }

    private func backFromDetails() {
        if !catalogDetails.isEmpty {
            _ = catalogDetails.popLast()
            library.showDetails(catalogDetails.last?.id, kind: catalogDetails.last?.kind ?? .video)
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
