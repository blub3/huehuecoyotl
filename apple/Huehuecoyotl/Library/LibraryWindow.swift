import AppKit
import HuehuecoyotlPlayback
import SwiftUI

struct LibraryWindow: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let openFile: () -> Void
    let openURL: () -> Void
    var openSettings: () -> Void = {}
    var openMetadataSettings: () -> Void = {}

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var visit = Visit(.home, title: String(localized: "Home"))
    @State private var backward: [Visit] = []
    @State private var forward: [Visit] = []
    @State private var musicSection: MediaLibrary.Collection = .album
    @State private var bookSection: MediaLibrary.Collection = .audiobook
    @State private var createsPlaylist = false
    @State private var confirmsClearMusicQueue = false
    @State private var subtitleRequest = UUID()
    @State private var searchText = ""
    @State private var searchScope: LibrarySearchScope = .library
    @State private var showsSuggestions = false
    @State private var highlightedResult: String?
    @State private var originalCollectionOptions: CatalogOptions?
    @State private var originalCollectionScroll: LibraryScrollPosition?
    @FocusState private var searchFocused: Bool
    @AppStorage("librarySearchRecents") private var savedRecents = Data()
    @StateObject private var videoPresentation = VideoFullscreenPresentation()
    @StateObject private var listeningPresentation = ListeningRoomPresentation()
    @Namespace private var listeningArtwork
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Destination: String {
        case home, movies, shows, music, audiobooks, downloads
    }

    private enum Surface: Equatable {
        case home, downloads, search, player, queue, musicQueue
        case collection(MediaLibrary.Collection)
        case playlist(String)
        case details(Int64, MediaLibrary.DetailKind, track: Int64?)

        var isRoot: Bool {
            switch self {
            case .home, .downloads, .collection: true
            default: false
            }
        }
    }

    private struct Visit {
        let id = UUID()
        let surface: Surface
        let destination: Destination
        var title: String
        var season: Int64?
        var episodePage: (season: Int64, contents: LibraryBatch<LibraryItem>.Contents)?
        var relatedEpisodes: [LibraryItem] = []
        var format: Int64?
        var videoFile: Int64?
        var options: CatalogOptions?
        var catalogPage: LibraryBatch<LibraryItem>.Contents?
        var query = ""
        var scope: LibrarySearchScope = .library
        var scroll = LibraryScrollPosition()

        init(_ surface: Surface, destination: Destination = .home, title: String) {
            self.surface = surface
            self.destination = destination
            self.title = title
        }
    }

    private var showsPlayer: Bool { visit.surface == .player }

    private var windowedListeningRoom: (track: MusicTicket.Metadata, playback: CatalogMusicPlayback)? {
        guard showsPlayer, listeningPresentation.stage == .windowed,
              let track = library.nowPlayingMusic, let playback = session.music else { return nil }
        return (track, playback)
    }

    private var backOrigin: Visit? {
        guard !showsPlayerFullscreen, !visit.surface.isRoot else { return nil }
        return backward.last
    }

    private var canGoForward: Bool { !showsPlayerFullscreen && !forward.isEmpty }

    private var sidebarSelection: Binding<Destination?> {
        Binding(get: { visit.destination }, set: { destination in
            if let destination { openDestination(destination) }
        })
    }

    private func sidebarRow(_ title: LocalizedStringKey, icon: String, destination: Destination) -> some View {
        // A button can activate the current section without changing the List selection.
        Button { openDestination(destination) } label: {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library-sidebar-\(destination.rawValue)")
        .tag(destination)
    }

    private struct SidebarNavigationBounds: PreferenceKey {
        static let defaultValue: Anchor<CGRect>? = nil

        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
            value = nextValue() ?? value
        }
    }

    private static let stoneArtwork = Bundle.main.url(forResource: "SidebarStoneArtwork", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    @ViewBuilder
    private func sidebarArtwork(width: CGFloat, space: CGFloat) -> some View {
        let edge = min(190, width - 10, space - 22)
        if space > 136, edge >= 100, let artwork = Self.stoneArtwork {
            Image(nsImage: artwork)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: edge, height: edge)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0.78),
                        .init(color: .black.opacity(0.73), location: 0.90),
                        .init(color: .black.opacity(0.07), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 6)
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { videoPresentation.isActive ? .detailOnly : columnVisibility },
            set: { if !videoPresentation.isActive { columnVisibility = $0 } }
        )) {
            List(selection: sidebarSelection) {
                sidebarRow("Home", icon: "house", destination: .home)
                sidebarRow("Movies", icon: "film", destination: .movies)
                sidebarRow("Shows", icon: "tv", destination: .shows)
                sidebarRow("Music", icon: "music.note", destination: .music)
                sidebarRow("Audiobooks", icon: "headphones", destination: .audiobooks)
                sidebarRow("Downloads", icon: "arrow.down.circle", destination: .downloads)
                    .anchorPreference(key: SidebarNavigationBounds.self, value: .bounds) { $0 }
            }
            .listStyle(.sidebar)
            .overlayPreferenceValue(SidebarNavigationBounds.self) { bounds in
                GeometryReader { geometry in
                    if columnVisibility != .detailOnly, let bounds {
                        sidebarArtwork(width: geometry.size.width, space: geometry.size.height - geometry[bounds].maxY)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .navigationSplitViewColumnWidth(min: 140, ideal: 180)
        } detail: {
            ZStack {
                if let room = windowedListeningRoom {
                    listeningRoom(room.track, playback: room.playback, fullscreen: false)
                        .navigationTitle(room.track.title)
                } else if session.music == nil, session.source != nil || showsPlayer {
                    // Keep the renderer attached while another library destination is visible.
                    PlayerWindow(session: session, library: library, visible: showsPlayer,
                                 subtitleRequest: subtitleRequest, openFile: openFile, openURL: openURL,
                                 videoPresentation: videoPresentation)
                    .opacity(showsPlayer ? 1 : 0)
                    .disabled(!showsPlayer)
                    .allowsHitTesting(showsPlayer)
                    .accessibilityHidden(!showsPlayer)
                }
                if !showsPlayer {
                    VStack(spacing: 0) {
                        libraryPage
                            .id(visit.id)
                            .environment(\.libraryScrollPosition, visit.scroll)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let track = library.nowPlayingMusic, let music = session.music {
                            ListeningMiniPlayer(library: library, session: session, playback: music, track: track,
                                                artworkNamespace: listeningArtwork) {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) { openPlayer() }
                            }
                        } else if let source = session.source {
                            miniPlayer(title: source.title)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if windowedListeningRoom == nil && !videoPresentation.isActive { contextRow }
            }
            .toolbar { searchToolbar }
            .overlay(alignment: .topTrailing) {
                if showsSuggestions && !showsPlayerFullscreen {
                    searchPanel.padding(.top, 5).padding(.trailing, 10)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if !videoPresentation.isActive, let receipt = library.artistMergeNotice {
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
        .toolbar(showsPlayerFullscreen ? .hidden : .automatic, for: .windowToolbar)
        .onChange(of: showsPlayer) { if !$0 { videoPresentation.exit() } }
        .onChange(of: session.music == nil && !library.isPreparingMusicPlayback) { leftMusic in
            if leftMusic { listeningPresentation.exitFullscreen() }
        }
        .background { LibraryWindowEvents(handle: handleWindowEvent) }
        .focusedSceneValue(\.libraryMenu, menuContext)
        .onAppear { if session.source != nil { openPlayer() } }
        .onChange(of: library.playerPresentation) { _ in openPlayer() }
        .onChange(of: library.artistMergeNotice) { receipt in
            guard let receipt else { return }
            backward.removeAll { $0.surface == .details(receipt.drop, .artist, track: nil) }
            forward.removeAll { $0.surface == .details(receipt.drop, .artist, track: nil) }
            if visit.surface == .details(receipt.drop, .artist, track: nil) {
                openDetail(receipt.keep, kind: .artist, title: receipt.keepName, replacing: true)
            }
        }
        .onChange(of: library.playlistKey) { key in
            switch visit.surface {
            case .playlist where key == nil:
                goBack(discardingCurrent: true)
            case .collection(.playlist), .playlist:
                guard let key, visit.surface != .playlist(key) else { return }
                if let card = library.musicPlaylist?.card, card.key == key {
                    openPlaylist(card)
                } else if let card = playlistCards.first(where: { $0.key == key }) {
                    openPlaylist(card)
                }
            default: break
            }
        }
        .onChange(of: library.album?.id) { _ in
            if let format = visit.format { library.selectAlbumFormat(format) }
        }
        .onChange(of: searchFocused) { focused in
            if focused { showsSuggestions = true }
        }
        .confirmationDialog("Clear the music queue?", isPresented: $confirmsClearMusicQueue,
                            titleVisibility: .visible) {
            Button("Clear Queue", role: .destructive) { library.clearMusicQueue(session: session) }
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
                    openDetail(itemID, kind: .video, title: item.title, replacing: true)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { library.musicMatching != nil && library.musicMatching?.reviewRevision == nil },
            set: { if !$0 { finishMusicMatching() } }
        )) {
            if let flow = library.musicMatching, flow.reviewRevision == nil {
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
                ListeningAmbient(library: library, track: track, visuals: library.listeningVisuals,
                                 presentation: listeningPresentation)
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
                          else { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) { returnFromPlayer() } }
                      }, showAlbum: { openListeningDetail($0, kind: .album) },
                      showArtist: { openListeningDetail($0, kind: .artist) },
                      artworkNamespace: listeningArtwork)
    }

    private func openListeningDetail(_ id: Int64, kind: MediaLibrary.DetailKind) {
        listeningPresentation.exitFullscreen()
        let track = library.nowPlayingMusic
        let title = kind == .artist ? track?.artists : track?.album
        openDetail(id, kind: kind, title: title)
    }

    @ViewBuilder
    private var libraryPage: some View {
        switch visit.surface {
        case .home: home
        case .downloads: OfflineDownloadsView(library: library, session: session)
        case .queue: PlaybackQueueView(library: library, session: session)
        case .musicQueue: MusicQueueView(library: library, session: session)
        case .search:
            catalogView(search: .init(query: visit.query, groups: searchGroups, loading: searchLoading))
        case .details(let id, .video, _):
            LibraryDetailView(library: library, itemID: id, preferredSeason: $visit.season,
                              selectedFileID: $visit.videoFile,
                              restoredEpisodes: visit.episodePage,
                              play: { library.play(itemID: $0, session: session) },
                              showEpisode: showEpisode, fixMatch: { library.beginMatching($0) },
                              playFile: { library.play(itemID: $0, session: session, fileID: $1) },
                              relatedEpisodes: visit.relatedEpisodes)
        case .details(let id, let kind, let track):
            catalogDetail(id: id, kind: kind, track: track)
        case .collection, .playlist:
            catalogView()
        case .player: EmptyView()
        }
    }

    private func catalogView(search: LibraryCatalogView.SearchResults? = nil) -> some View {
        LibraryCatalogView(library: library, session: session, search: search,
                           showItem: search == nil ? showCatalogItem : { openSearchHit(.item($0)) },
                           showSources: openSettings, selectSection: openCollection, showAlbum: { id, track in
            openDetail(id, kind: .album, title: nil, track: track)
        }, openPlaylist: search == nil ? openPlaylist : { openSearchHit(.playlist($0)) },
                           createsPlaylist: $createsPlaylist)
    }

    @ViewBuilder
    private var contextRow: some View {
        if let origin = backOrigin {
            Button { goBack() } label: {
                Label(origin.title, systemImage: "chevron.left")
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel("Back to \(origin.title)")
            .accessibilityIdentifier("library-context-back")
            .help("Back to \(origin.title) (⌘←)")
            .padding(.horizontal, 15)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private func miniPlayer(title: String) -> some View {
        let book = library.nowPlayingBook
        let track = library.nowPlayingMusic
        let recent = library.recent.first { $0.title == title }
        let artwork = book?.poster ?? track?.poster ?? recent?.poster ?? ""
        let symbol = book != nil ? "headphones" : (track == nil ? "play.rectangle" : "music.note")
        let isEpisode = currentVideo.map { $0.id == recent?.id && $0.kind == .episode } ?? false
        let placeholderAspect: CGFloat = (book != nil || track != nil) ? 1 : (isEpisode ? 16.0 / 9 : 2.0 / 3)
        return PlaybackArtworkBar(compactSide: 36, verticalInset: 8, insertsSpacer: true) { space in
            Button { openPlayer() } label: {
                HStack(spacing: 8) {
                    PlaybackBarArtwork(path: artwork, symbol: symbol, placeholderAspect: placeholderAspect, space: space)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).lineLimit(1)
                        if let track, !track.artists.isEmpty {
                            Text(track.artists).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .help("Now Playing")
        } transport: {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let duration = book?.durationMs ?? session.durationMs ?? 0
                let position = book == nil ? (session.positionMs ?? 0) : library.bookPosition(session: session)
                Button {
                    if book != nil { library.toggleBookPlayback(session: session) }
                    else if session.music?.status.ended == true { library.resumeMusicQueue(session: session) }
                    else { session.togglePlayback() }
                } label: {
                    Label(session.isPlaying ? "Pause" : "Play", systemImage: session.isPlaying ? "pause.fill" : "play.fill")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderedProminent)
                if track != nil && library.canPlayNextMusic {
                    Button { library.playNextMusic(session: session) } label: {
                        Label("Next Track", systemImage: "forward.end.fill").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                }
                if duration > 0 {
                    MusicDuration(milliseconds: Int64(min(position, duration)))
                    Slider(value: Binding(get: { Double(min(position, duration)) }, set: { value in
                        if book == nil { session.seek(to: UInt64(value)) }
                        else { library.seekBook(to: UInt64(value), session: session) }
                    }), in: 0...Double(duration)) { Text("Playback position") }
                    .labelsHidden()
                    .frame(minWidth: 55, maxWidth: 170)
                    MusicDuration(milliseconds: Int64(duration))
                }
            }
        } trailing: {
            if book == nil {
                Button { openQueue(music: track != nil) } label: {
                    Label("Show Queue", systemImage: "list.bullet").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder
    private func catalogDetail(id: Int64, kind: MediaLibrary.DetailKind, track: Int64?) -> some View {
        if [.book, .bookGroup, .bookSeries].contains(kind) {
            AudiobookDetailView(library: library, session: session,
                                showBook: { openDetail($0, kind: .book, title: nil) },
                                showGroup: { openDetail($0, kind: $1 ? .bookSeries : .bookGroup, title: nil) })
        } else if kind == .artist {
            ArtistDetailView(library: library, session: session, itemID: id,
                             openMetadataSettings: openMetadataSettings, showAlbum: { openDetail($0, kind: .album, title: nil) })
        } else {
            AlbumDetailView(library: library, session: session, itemID: id, trackID: track,
                            openArtist: { openDetail($0, kind: .artist, title: nil) },
                            openAlbum: { openDetail($0, kind: .album, title: nil) })
        }
    }

    private var home: some View {
        let groups: [MediaLibrary.Collection] = [.movie, .show, .album, .audiobook]
        let added = (0..<2).flatMap { index in
            groups.compactMap { kind -> LibraryItem? in
                guard let items = library.homeItems[kind], items.indices.contains(index) else { return nil }
                return items[index]
            }
        }
        return GalleryPage {
            if let featured = library.recent.first {
                featuredPlayback(featured)
            } else if let featured = added.first {
                featuredTitle(featured)
            }
            continuePlaying(excluding: library.recent.first?.id)
            if !added.isEmpty {
                GalleryShelf(title: "Recently Added") {
                    ForEach(added) { item in
                        Button { showCatalogItem(item) } label: {
                            GalleryTile(title: item.title, subtitle: item.gallerySubtitle, artwork: item.poster,
                                        symbol: item.gallerySymbol, saved: item.saved)
                                .frame(width: 174)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if library.recent.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    GalleryHeading(title: "Add your first source")
                    Text("Choose a folder on this Mac or connect to a network share.").foregroundStyle(.secondary)
                    Button("Open Sources Settings…", action: openSettings).buttonStyle(.borderedProminent)
                }
            }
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
        GalleryHero(title: item.title, artwork: item.backdrop.isEmpty ? item.poster : item.backdrop, symbol: "film") {
            if let remaining = remainingTime(position: item.positionMs, duration: item.durationMs) {
                Text(remaining).foregroundStyle(.white.opacity(0.86))
            }
            HStack {
                Button { library.play(item, session: session) } label: { Label("Resume", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
                Button("Details") { openDetail(item.id, kind: .video, title: item.title) }
            }
        }
        .contextMenu { recentActions(item) }
    }

    private func featuredTitle(_ item: LibraryItem) -> some View {
        GalleryHero(title: item.title, artwork: item.poster, symbol: item.gallerySymbol) {
            if !item.gallerySubtitle.isEmpty { Text(item.gallerySubtitle).foregroundStyle(.white.opacity(0.86)) }
            if !item.overview.isEmpty { Text(item.overview).lineLimit(3).frame(maxWidth: 560, alignment: .leading) }
            HStack {
                if item.onDisk && [.movie, .show].contains(item.kind) {
                    Button { library.play(itemID: item.id, session: session) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                }
                Button("Details") { showCatalogItem(item) }
            }
        }
    }

    @ViewBuilder
    private func continuePlaying(excluding featuredID: Int64?) -> some View {
        let videos = library.recent.filter { $0.id != featuredID }
        let track = library.musicQueue.flatMap { queue in queue.entries.first { $0.index == queue.position } }
        let book = library.homeListening
        if !videos.isEmpty || track != nil || book != nil {
            GalleryShelf(title: "Continue Playing") {
                ForEach(videos) { item in
                    Button { library.play(item, session: session) } label: {
                        GalleryTile(title: item.title, subtitle: remainingTime(position: item.positionMs, duration: item.durationMs) ?? "",
                                    artwork: item.poster, symbol: "film",
                                    progress: item.durationMs > 0 ? Double(item.positionMs) / Double(item.durationMs) : 0)
                            .frame(width: 208)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { recentActions(item) }
                }
                if let track {
                    Button {
                        if library.nowPlayingMusic == nil { library.resumeMusicQueue(session: session) }
                        openPlayer()
                    } label: {
                        GalleryTile(title: track.title, subtitle: track.artists, artwork: track.poster, symbol: "music.note")
                            .frame(width: 208)
                    }
                    .buttonStyle(.plain)
                    .disabled(library.nowPlayingMusic == nil && !library.canResumeMusicQueue)
                }
                if let book {
                    Button { library.playBook(book.id, session: session) } label: {
                        GalleryTile(title: book.title, subtitle: book.gallerySubtitle, artwork: book.poster,
                                    symbol: "headphones", progress: book.progress, saved: book.saved)
                            .frame(width: 208)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Details") { showCatalogItem(book) } }
                }
            }
        }
    }

    private func remainingTime(position: UInt64, duration: UInt64) -> String? {
        guard duration > position else { return nil }
        let minutes = (duration - position) / 60_000
        return minutes == 0 ? String(localized: "Less than a minute left") : String(localized: "\(minutes) min left")
    }

    @ViewBuilder
    private func recentActions(_ item: RecentVideo) -> some View {
        Button("Resume") { library.play(item, session: session) }
        Button("Start Over") { library.play(item, session: session, startOver: true) }
        Button("Play Next") { library.enqueue(PlaybackQueueEntry(item), next: true) }
        Button("Add to Queue") { library.enqueue(PlaybackQueueEntry(item), next: false) }
        Button("Mark as Watched") { library.setWatched(true, itemID: item.id) }
    }

    private var showsPlayerFullscreen: Bool { listeningPresentation.stage != .windowed || videoPresentation.isActive }

    private var currentVideo: LibraryItem? {
        guard case .details(let id, .video, _) = visit.surface, library.detail?.item.id == id else { return nil }
        return library.detail?.item
    }

    private var visitTitle: String {
        switch visit.surface {
        case .details(_, .artist, _): return library.artist?.title ?? visit.title
        case .details(_, .album, let track):
            if let track { return library.album?.tracks.first(where: { $0.id == track })?.title ?? visit.title }
            return library.album?.title ?? visit.title
        case .details(_, .book, _): return library.book?.title ?? visit.title
        case .details(_, .bookGroup, _), .details(_, .bookSeries, _): return library.bookGroup?.title ?? visit.title
        case .details(_, .video, _):
            if let item = currentVideo {
                if let season = library.detail?.seasons.first(where: { $0.id == visit.season ?? library.selectedSeasonID }) {
                    return "\(item.title) · \(season.seasonTitle)"
                }
                return item.title
            }
            return visit.title
        case .playlist: return library.musicPlaylist?.card.title ?? visit.title
        default: return visit.title
        }
    }

    private func captureVisit() -> Visit {
        var current = visit
        current.title = visitTitle
        if originalCollectionOptions == nil { current.scroll.captureGalleryAnchor() }
        switch current.surface {
        case .collection:
            current.options = originalCollectionOptions ?? library.options
            if originalCollectionOptions == nil { current.catalogPage = library.catalogPages.contents }
        case .details(_, .album, _):
            current.format = library.album?.versionId ?? current.format
        case .details(_, .video, _):
            current.season = visit.season ?? library.selectedSeasonID
            current.episodePage = library.selectedSeasonID.map { ($0, library.episodePages.contents) }
        default: break
        }
        return current
    }

    private func navigate(_ next: Visit, replacing: Bool = false) {
        guard visit.surface != next.surface || visit.destination != next.destination else { return }
        let origin = captureVisit()
        closeSearch(restoreCollection: true)
        if !replacing {
            backward.append(origin)
            if backward.count > 60 { backward.removeFirst() }
        }
        forward.removeAll()
        activate(next)
    }

    private func openRoot(_ next: Visit) {
        backward.removeAll()
        forward.removeAll()
        closeSearch(restoreCollection: true)
        activate(next)
        if case .collection = next.surface, !library.options.terms.isEmpty {
            var options = library.options
            options.text = ""
            library.setOptions(options)
            visit.query = ""
            visit.scope = .library
            searchText = ""
            searchScope = .library
        }
    }

    private func activate(_ next: Visit) {
        visit = next
        searchText = next.query
        searchScope = next.scope
        switch next.surface {
        case .collection(let collection):
            library.select(collection)
            if let options = next.options { library.setOptions(options) }
            if !library.options.terms.isEmpty {
                visit.query = library.options.text
                visit.scope = .collection(collection)
                searchText = visit.query
                searchScope = visit.scope
            }
            if let saved = next.catalogPage { library.restoreCatalog(saved) }
            if collection == .playlist { library.showMusicPlaylist(key: nil) }
            library.showDetails(nil)
        case .playlist(let key):
            library.select(.playlist)
            library.showMusicPlaylist(key: key)
            library.showDetails(nil)
        case .details(let id, let kind, _):
            library.showDetails(id, kind: kind)
            if let format = next.format { library.selectAlbumFormat(format) }
        case .search:
            library.showDetails(nil)
            library.search(next.query, kind: next.scope.kind)
        default:
            library.showDetails(nil)
        }
    }

    @discardableResult
    private func goBack(discardingCurrent: Bool = false) -> Bool {
        guard let next = backOrigin else { return false }
        backward.removeLast()
        if discardingCurrent { forward.removeAll() }
        else { forward.append(captureVisit()) }
        closeSearch(restoreCollection: true)
        activate(next)
        return true
    }

    @discardableResult
    private func goForward() -> Bool {
        guard canGoForward, let next = forward.popLast() else { return false }
        backward.append(captureVisit())
        closeSearch(restoreCollection: true)
        activate(next)
        return true
    }

    private func openDestination(_ destination: Destination) {
        switch destination {
        case .home: openRoot(Visit(.home, title: String(localized: "Home")))
        case .downloads: openRoot(Visit(.downloads, destination: .downloads, title: String(localized: "Downloads")))
        case .movies: openCollection(.movie)
        case .shows: openCollection(.show)
        case .music: openCollection(musicSection)
        case .audiobooks: openCollection(bookSection)
        }
    }

    private func openCollection(_ kind: MediaLibrary.Collection) {
        if kind.isMusic { musicSection = kind }
        if kind.isAudiobook { bookSection = kind }
        let destination: Destination = kind.isMusic ? .music : kind.isAudiobook ? .audiobooks :
            kind == .movie ? .movies : .shows
        openRoot(Visit(.collection(kind), destination: destination, title: String(localized: kind.title)))
    }

    private func openPlayer() {
        navigate(Visit(.player, destination: visit.destination, title: String(localized: "Now Playing")))
    }

    private func returnFromPlayer() {
        if !goBack() { openDestination(visit.destination) }
    }

    private func openQueue(music: Bool) {
        navigate(Visit(music ? .musicQueue : .queue, destination: visit.destination,
                       title: music ? String(localized: "Music Queue") : String(localized: "Playback Queue")))
    }

    private func openPlaylist(_ card: MusicPlaylistCard) {
        navigate(Visit(.playlist(card.key), destination: visit.destination, title: card.title))
    }

    private func openDetail(_ id: Int64, kind: MediaLibrary.DetailKind, title: String?,
                            track: Int64? = nil, replacing: Bool = false) {
        navigate(Visit(.details(id, kind, track: track), destination: visit.destination,
                       title: title ?? String(localized: "Details")), replacing: replacing)
    }

    private func showCatalogItem(_ item: LibraryItem) {
        switch item.kind {
        case .audiobook: openDetail(item.id, kind: .book, title: item.title)
        case .person: openDetail(item.id, kind: .bookGroup, title: item.title)
        case .bookSeries: openDetail(item.id, kind: .bookSeries, title: item.title)
        case .album: openDetail(item.id, kind: .album, title: item.title)
        case .artist: openDetail(item.id, kind: .artist, title: item.title)
        case .track:
            if let album = item.parentId {
                openDetail(album, kind: .album, title: item.title, track: item.id)
            } else if case .collection(.track) = visit.surface {
                library.playTracks(startingAt: item.id, session: session)
            } else {
                library.playMusic(itemID: item.id, session: session)
            }
        default: openDetail(item.id, kind: .video, title: item.title)
        }
    }

    private func finishMusicMatching() {
        guard let flow = library.musicMatching, flow.reviewRevision == nil, !flow.isUpdating else { return }
        library.closeMusicMatching()
        guard let itemID = flow.completedID, flow.kind != .track else { return }
        let kind: MediaLibrary.DetailKind = flow.kind == .artist ? .artist : .album
        let replacing: Bool
        if case .details(let id, let currentKind, _) = visit.surface {
            replacing = id == flow.itemID && currentKind == kind
        } else {
            replacing = false
        }
        openDetail(itemID, kind: kind, title: nil, replacing: replacing)
    }

    private func showEpisode(_ item: LibraryItem) {
        var next = Visit(.details(item.id, .video, track: nil), destination: visit.destination, title: item.title)
        next.relatedEpisodes = currentVideo?.kind == .show ? library.episodes : visit.relatedEpisodes
        navigate(next)
    }
}

private extension LibraryWindow {
    var playlistCards: [MusicPlaylistCard] {
        (library.musicPlaylists?.mine ?? []) + (library.musicPlaylists?.smart ?? [])
    }

    var recentSearches: [String] {
        (try? JSONDecoder().decode([String].self, from: savedRecents)) ?? []
    }

    var searchTerms: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    var collectionSearchScope: LibrarySearchScope? {
        switch visit.surface {
        case .collection(let kind) where kind != .playlist: .collection(kind)
        case .playlist, .collection(.playlist): .type(.playlist)
        case .details(_, .artist, _): .type(.artist)
        case .details(_, .album, _): .type(.album)
        case .details(_, .book, _): .type(.audiobook)
        case .details(_, .bookSeries, _): .type(.bookSeries)
        case .details(_, .video, _):
            currentVideo?.kind == .show ? .type(.episode) :
                currentVideo?.kind == .episode ? .type(.episode) : .type(.movie)
        default: nil
        }
    }

    var searchGroups: [LibrarySearchGroup] {
        let sections = searchScope.kind.map { [$0] } ?? MediaLibrary.Collection.globalSearchSections
        return sections.compactMap { kind in
            let hits: [LibrarySearchHit]
            if kind == .playlist {
                let terms = searchTerms.split(whereSeparator: \.isWhitespace)
                guard !terms.isEmpty else { return nil }
                hits = playlistCards.filter { card in
                    terms.allSatisfy { card.title.localizedStandardContains(String($0)) }
                }.map(LibrarySearchHit.playlist)
            } else if case .collection = searchScope {
                hits = library.items.map(LibrarySearchHit.item)
            } else {
                hits = (library.searchResults[kind] ?? []).map(LibrarySearchHit.item)
            }
            return hits.isEmpty ? nil : LibrarySearchGroup(kind: kind, hits: hits)
        }
    }

    var searchLoading: Bool {
        if case .collection = searchScope { return library.isLoadingPage }
        return library.isSearching || (!searchTerms.isEmpty && searchScope == .type(.playlist) && library.isLoadingPlaylistSearch)
    }

    var suggestions: [LibrarySearchHit] { searchGroups.flatMap { Array($0.hits.prefix(3)) } }

    @ToolbarContentBuilder
    var searchToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(searchScope.kind?.searchPrompt ?? "Search Library", text: Binding(
                    get: { searchText }, set: { updateSearchText($0) }
                ))
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { submitSearch() }
                .accessibilityLabel("Search Library")
                .accessibilityIdentifier("library-search-field")
                if !searchText.isEmpty {
                    Button {
                        clearSearchText()
                        searchFocused = true
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear Search")
                        .help("Clear Search")
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .frame(minWidth: 104, idealWidth: searchFocused ? 232 : 188, maxWidth: searchFocused ? 232 : 188)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(searchFocused ? Color.accentColor.opacity(0.8) : Color.secondary.opacity(0.2))
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: searchFocused)
            .help("Search Library (⌘F)")
        }
    }

    var searchPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Search in", selection: Binding(get: { searchScope }, set: { changeScope($0) })) {
                    Text("Library").tag(LibrarySearchScope.library)
                    if let contextual = collectionSearchScope, case .collection(let kind) = contextual {
                        Text("This Collection · \(Text(kind.title))").tag(contextual)
                    }
                    ForEach(MediaLibrary.Collection.globalSearchSections, id: \.self) { kind in
                        Text(kind.searchGroupTitle).tag(LibrarySearchScope.type(kind))
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                Button { cancelSearch() } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss Search Suggestions")
            }
            Divider()
            if searchTerms.isEmpty {
                searchDefaults
            } else if searchGroups.isEmpty {
                if searchLoading {
                    ProgressView("Searching…").controlSize(.small)
                } else {
                    Text("No matches for “\(searchTerms)”")
                        .foregroundStyle(.secondary)
                }
            } else {
                Button { submitSearch() } label: {
                    Label("Show All Results", systemImage: "arrow.forward.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("library-search-all-results")
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(searchGroups) { group in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.kind.searchGroupTitle)
                                        .font(.caption).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                                    ForEach(group.hits.prefix(3)) { hit in
                                        LibrarySearchResultRow(hit: hit, highlighted: highlightedResult == hit.id) {
                                            openSearchHit(hit)
                                        }
                                        .id(hit.id)
                                    }
                                }
                            }
                        }
                    }
                    .onChange(of: highlightedResult) { id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
                .frame(maxHeight: 296)
                .accessibilityLabel("Search Suggestions")
            }
        }
        .padding(12)
        .frame(width: 326, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.quaternary) }
        .shadow(color: .black.opacity(0.23), radius: 11, x: 0, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library-search-panel")
    }

    @ViewBuilder
    var searchDefaults: some View {
        if !recentSearches.isEmpty {
            HStack {
                Text("Recent Searches").font(.caption).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Clear Recents") { savedRecents = Data() }.buttonStyle(.borderless)
            }
            ForEach(recentSearches, id: \.self) { recent in
                HStack {
                    Button {
                        updateSearchText(recent)
                        searchFocused = true
                    } label: { Label(recent, systemImage: "clock") }
                    .buttonStyle(.borderless)
                    Spacer()
                    Button {
                        storeRecents(recentSearches.filter { $0 != recent })
                    } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(recent) from recent searches")
                }
            }
        }
        if let scope = collectionSearchScope, scope != searchScope {
            Button {
                changeScope(scope)
                searchFocused = true
            } label: { Label("Search \(Text(scope.title))", systemImage: "magnifyingglass") }
                .buttonStyle(.borderless)
        } else if recentSearches.isEmpty {
            Text("Search for a title, artist, or song.").foregroundStyle(.secondary)
        }
    }

    func storeRecents(_ values: [String]) {
        if let data = try? JSONEncoder().encode(Array(values.prefix(5))) { savedRecents = data }
    }

    func rememberSearch() {
        guard !searchTerms.isEmpty else { return }
        storeRecents([searchTerms] + recentSearches.filter { $0.caseInsensitiveCompare(searchTerms) != .orderedSame })
    }

    func focusSearch() {
        guard !showsPlayerFullscreen else { return }
        searchFocused = true
        showsSuggestions = true
    }

    func updateSearchText(_ text: String) {
        searchText = text
        showsSuggestions = true
        highlightedResult = nil
        runSearch()
    }

    func clearSearchText() {
        let clearsSubmittedQuery = !visit.query.isEmpty && searchScope == visit.scope
        updateSearchText("")
        if clearsSubmittedQuery {
            visit.query = ""
            visit.catalogPage = nil
            originalCollectionOptions = nil
            originalCollectionScroll = nil
        }
    }

    func runSearch() {
        if case .collection(let kind) = searchScope, visit.surface == .collection(kind) {
            if originalCollectionOptions == nil {
                visit.scroll.captureGalleryAnchor()
                originalCollectionOptions = library.options
                originalCollectionScroll = visit.scroll
                visit.catalogPage = library.catalogPages.contents
            }
            var options = library.options
            options.text = searchText
            if options.terms != library.options.terms { visit.scroll = LibraryScrollPosition() }
            library.setOptions(options)
        } else {
            library.search(searchText, kind: searchScope.kind)
        }
    }

    func changeScope(_ scope: LibrarySearchScope) {
        guard scope != searchScope else { return }
        restoreCollectionOptions()
        highlightedResult = nil
        searchScope = scope
        runSearch()
    }

    func restoreCollectionOptions() {
        guard let options = originalCollectionOptions else { return }
        originalCollectionOptions = nil
        if let scroll = originalCollectionScroll { visit.scroll = scroll }
        originalCollectionScroll = nil
        library.setOptions(options)
        if let saved = visit.catalogPage { library.restoreCatalog(saved) }
    }

    func closeSearch(restoreCollection: Bool) {
        if restoreCollection { restoreCollectionOptions() }
        showsSuggestions = false
        searchFocused = false
        highlightedResult = nil
    }

    func cancelSearch() {
        closeSearch(restoreCollection: true)
        searchText = visit.query
        searchScope = visit.scope
        if visit.surface == .search { library.search(visit.query, kind: visit.scope.kind) }
    }

    func submitSearch() {
        guard !searchTerms.isEmpty else { return }
        rememberSearch()
        if case .collection(let kind) = searchScope, visit.surface == .collection(kind) {
            visit.query = searchTerms
            visit.scope = searchScope
            visit.catalogPage = nil
            originalCollectionOptions = nil
            originalCollectionScroll = nil
            forward.removeAll()
            closeSearch(restoreCollection: false)
        } else if visit.surface == .search {
            visit.query = searchTerms
            visit.scope = searchScope
            closeSearch(restoreCollection: true)
        } else {
            var next = Visit(.search, destination: visit.destination, title: String(localized: "Search Results"))
            next.query = searchTerms
            next.scope = searchScope
            navigate(next)
        }
    }

    func openSearchHit(_ hit: LibrarySearchHit) {
        if !searchTerms.isEmpty { rememberSearch() }
        switch hit {
        case .playlist(let card):
            openCollection(.playlist)
            openPlaylist(card)
        case .item(let item):
            switch item.kind {
            case .track:
                openCollection(.album)
                guard let album = item.parentId else { showCatalogItem(item); return }
                openDetail(album, kind: .album, title: item.subtitle.isEmpty ? nil : item.subtitle)
                openDetail(album, kind: .album, title: item.title, track: item.id)
            case .album:
                openCollection(.album)
                showCatalogItem(item)
            case .artist:
                openCollection(.artist)
                showCatalogItem(item)
            case .show:
                openCollection(.show)
                showCatalogItem(item)
            case .episode:
                openCollection(.show)
                let target = visit.id
                if let season = item.parentId {
                    library.resolveNavigationDetail(season) { detail in
                        guard visit.id == target else { return }
                        if let detail, let show = detail.item.parentId {
                            var parent = Visit(.details(show, .video, track: nil), destination: .shows,
                                               title: detail.parentTitle.isEmpty ? String(localized: "Show") : detail.parentTitle)
                            parent.season = season
                            navigate(parent)
                        }
                        showCatalogItem(item)
                    }
                } else {
                    showCatalogItem(item)
                }
            case .season:
                openCollection(.show)
                if let show = item.parentId {
                    var parent = Visit(.details(show, .video, track: nil), destination: .shows,
                                       title: String(localized: "Show"))
                    parent.season = item.id
                    navigate(parent)
                }
            case .movie, .video:
                openCollection(.movie)
                showCatalogItem(item)
            case .audiobook:
                openCollection(.audiobook)
                if let series = item.parentId {
                    openDetail(series, kind: .bookSeries, title: nil)
                }
                showCatalogItem(item)
            case .person:
                openCollection(.author)
                showCatalogItem(item)
            case .bookSeries:
                openCollection(.bookSeries)
                showCatalogItem(item)
            }
        }
    }

    func handleWindowEvent(_ event: NSEvent, window: NSWindow) -> Bool {
        guard !showsPlayerFullscreen else { return false }
        let editingText = window.firstResponder is NSTextView || window.firstResponder is NSTextField
        if event.type == .swipe {
            guard !editingText, !showsSuggestions, abs(event.deltaX) > abs(event.deltaY) else { return false }
            if event.deltaX > 0 { return goBack() }
            if event.deltaX < 0 { return goForward() }
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command && !editingText && !searchFocused {
            if event.keyCode == 123 { return goBack() }
            if event.keyCode == 124 { return goForward() }
        }
        guard modifiers.isEmpty, showsSuggestions else { return false }
        if event.keyCode == 53 { cancelSearch(); return true }
        guard searchFocused else { return false }
        if [125, 126].contains(event.keyCode), !suggestions.isEmpty {
            let hits = suggestions
            let previous = hits.firstIndex { $0.id == highlightedResult }
            let direction = event.keyCode == 125 ? 1 : -1
            let index = previous.map { ($0 + direction + hits.count) % hits.count } ?? (direction == 1 ? 0 : hits.count - 1)
            highlightedResult = hits[index].id
            return true
        }
        if [36, 76].contains(event.keyCode), let hit = suggestions.first(where: { $0.id == highlightedResult }) {
            openSearchHit(hit)
            return true
        }
        return false
    }

    var menuContext: LibraryMenuContext {
        let kind: MediaLibrary.Collection? = {
            if case .collection(let kind) = visit.surface { return kind }
            return nil
        }()
        let inPlaylists: Bool = {
            if case .playlist = visit.surface { return true }
            return kind == .playlist
        }()
        let backAction: (() -> Void)? = backOrigin == nil ? nil : { _ = goBack() }
        let forwardAction: (() -> Void)? = canGoForward ? { _ = goForward() } : nil
        let sources = LibraryMenuAction(id: "sources", title: "Sources Settings…",
                                        enabled: !library.isChangingSource) { openSettings() }
        let playlist: LibraryMenuAction? = inPlaylists
            ? LibraryMenuAction(id: "playlist", title: "New Playlist…", enabled: !library.isChangingPlaylist) {
                createsPlaylist = true
            } : nil
        let sort = kind.map { sortActions($0) } ?? []
        let filters = kind.map { filterActions($0) } ?? []
        return LibraryMenuContext(find: { focusSearch() }, back: backAction, forward: forwardAction,
                                  sources: sources, playlist: playlist, sort: sort, filters: filters,
                                  playback: playbackActions)
    }

    func sortActions(_ kind: MediaLibrary.Collection) -> [LibraryMenuAction] {
        guard kind.sorts.count > 1 else { return [] }
        return kind.sorts.map { sort in
            LibraryMenuAction(id: sort.rawValue, title: sort.label(for: kind), checked: library.options.sort == sort) {
                var options = library.options
                options.sort = sort
                if options != library.options { visit.scroll = LibraryScrollPosition() }
                library.setOptions(options)
            }
        }
    }

    func filterActions(_ kind: MediaLibrary.Collection) -> [LibraryMenuAction] {
        kind.statusFilters.map { filter in
            LibraryMenuAction(id: filter.rawValue, title: filter.label, checked: library.options.filter == filter) {
                var options = library.options
                options.filter = filter
                if options != library.options { visit.scroll = LibraryScrollPosition() }
                library.setOptions(options)
            }
        } + kind.filters.map { filter in
            LibraryMenuAction(id: filter.rawValue, title: filter.label, checked: library.options.musicFilters.contains(filter)) {
                var options = library.options
                if options.musicFilters.contains(filter) { options.musicFilters.remove(filter) }
                else { options.musicFilters.insert(filter) }
                if options != library.options { visit.scroll = LibraryScrollPosition() }
                library.setOptions(options)
            }
        }
    }

    var playbackActions: [LibraryMenuAction] {
        var actions = [
            LibraryMenuAction(id: "videoQueue", title: "Playback Queue", enabled: visit.surface != .queue) { openQueue(music: false) },
            LibraryMenuAction(id: "musicQueue", title: "Music Queue", enabled: visit.surface != .musicQueue) { openQueue(music: true) }
        ]
        if visit.surface == .collection(.track) {
            actions.append(LibraryMenuAction(id: "playTracks", title: "Play Tracks",
                                             enabled: !library.items.isEmpty && !library.isLoadingPage && !library.isPreparingMusicPlayback) {
                library.playTracks(session: session)
            })
        }
        if case .details(_, .bookSeries, _) = visit.surface, let group = library.bookGroup,
           group.books.contains(where: { !$0.finished }) {
            actions.append(LibraryMenuAction(id: "series", title: "Continue Series", enabled: !library.isPreparingPlayback) {
                library.continueSeries(group.id)
            })
        }
        if visit.surface == .queue, !library.playbackQueue.isEmpty {
            actions.append(LibraryMenuAction(id: "clearVideo", title: "Clear Playback Queue") {
                library.clearPlaybackQueue()
            })
        }
        if visit.surface == .musicQueue && library.canResumeMusicQueue {
            actions.append(LibraryMenuAction(id: "resume", title: "Resume Queue") { library.resumeMusicQueue(session: session) })
        }
        if visit.surface == .musicQueue, (library.musicQueue?.count ?? 0) > 0 {
            actions.append(LibraryMenuAction(id: "clearMusic", title: "Clear Music Queue",
                                             enabled: !library.isChangingMusicQueue) { confirmsClearMusicQueue = true })
        }
        if visit.surface == .musicQueue || showsPlayer && library.nowPlayingMusic != nil, let queue = library.musicQueue {
            actions.append(LibraryMenuAction(id: "shuffle", title: "Shuffle", enabled: !library.isChangingMusicQueue, checked: queue.shuffle) {
                library.setMusicQueueMode(shuffle: !queue.shuffle, session: session)
            })
            actions.append(LibraryMenuAction(id: "repeat", title: LocalizedStringKey(queue.repeatMode.title), enabled: !library.isChangingMusicQueue) {
                library.setMusicQueueMode(repeatMode: queue.repeatMode.next, session: session)
            })
        }
        if showsPlayer, session.source != nil {
            if session.canAttachSubtitleToNativeVideo {
                actions.append(LibraryMenuAction(id: "subtitles", title: "Add Subtitle File…") { subtitleRequest = UUID() })
            }
            if library.nowPlayingMusic != nil {
                actions.append(LibraryMenuAction(id: "nextTrack", title: "Next Track", enabled: library.canPlayNextMusic) {
                    library.playNextMusic(session: session)
                })
            } else if library.nowPlayingBook == nil && library.canPlayNext {
                actions.append(LibraryMenuAction(id: "nextVideo", title: "Play Next") { library.playNext(session: session) })
            }
            actions.append(LibraryMenuAction(id: "close", title: "Close Media") {
                library.stopPlayback(session: session)
                returnFromPlayer()
            })
        }
        return actions
    }
}
