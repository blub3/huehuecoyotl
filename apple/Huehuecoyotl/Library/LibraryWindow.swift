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
    @State private var relatedEpisodes: [LibraryItem] = []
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
        var trackID: Int64? = nil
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
                .id(page.trackID ?? page.id)
                .toolbar { backButton }
        } else if let itemID = selectedEpisodeID ?? selectedTitleID {
            LibraryDetailView(library: library, itemID: itemID, preferredSeason: $preferredSeason,
                              play: { library.play(itemID: $0, session: session) },
                              showEpisode: { showEpisode($0) },
                              fixMatch: { library.beginMatching($0) },
                              playFile: { library.play(itemID: $0, session: session, fileID: $1) },
                              relatedEpisodes: relatedEpisodes)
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
        let book = library.nowPlayingBook
        let track = library.nowPlayingMusic
        let recent = library.recent.first { $0.title == title }
        let artwork = book?.poster ?? track?.poster ?? recent?.poster ?? ""
        let symbol = book != nil ? "headphones" : (track == nil ? "play.rectangle" : "music.note")
        return HStack(spacing: 12) {
            Button { utility = .player } label: {
                HStack(spacing: 8) {
                    LibraryArtwork(path: artwork, symbol: symbol, width: 36, height: 36)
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
            Spacer(minLength: 3)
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
            if book == nil {
                Button { openQueue(track == nil ? .queue : .musicQueue) } label: {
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
        relatedEpisodes = []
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
            AlbumDetailView(library: library, session: session, itemID: page.id, trackID: page.trackID,
                            openArtist: { showCatalogDetailPage($0, kind: .artist) },
                            openAlbum: { showCatalogDetailPage($0, kind: .album) },
                            openTrack: { showCatalogDetailPage($0, kind: .album, trackID: $1) })
        }
    }

    private var backButton: some View {
        Button(action: backFromDetails) { Label("Back", systemImage: "chevron.left") }
            .help("Back")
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
                Button("Details") { showTitle(item.id) }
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
                        utility = .player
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

    private func showTitle(_ itemID: Int64) {
        if selectedTitleID != itemID {
            selectedTitleID = itemID
            preferredSeason = nil
        }
        selectedEpisodeID = nil
        relatedEpisodes = []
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
            if let album = item.parentId { showCatalogDetailPage(album, kind: .album, trackID: item.id) }
            else if utility == .search { library.playMusic(itemID: item.id, session: session) }
            else { library.playTracks(startingAt: item.id, session: session) }
        default: showTitle(item.id)
        }
    }

    private func finishMusicMatching() {
        guard let flow = library.musicMatching, flow.reviewRevision == nil, !flow.isUpdating else { return }
        library.closeMusicMatching()
        guard let itemID = flow.completedID, flow.kind != .track else { return }
        let kind: MediaLibrary.DetailKind = flow.kind == .artist ? .artist : .album
        if itemID != flow.itemID, catalogDetails.last?.kind == kind, catalogDetails.last?.id == flow.itemID {
            catalogDetails.removeLast()
        }
        showCatalogDetailPage(itemID, kind: kind)
    }

    private func showCatalogDetailPage(_ id: Int64, kind: MediaLibrary.DetailKind, trackID: Int64? = nil) {
        let page = CatalogDetailPage(id: id, kind: kind, trackID: trackID)
        if let position = catalogDetails.firstIndex(of: page) {
            catalogDetails.removeSubrange(catalogDetails.index(after: position)..<catalogDetails.endIndex)
        } else {
            catalogDetails.append(page)
        }
        library.showDetails(page.id, kind: page.kind)
    }

    private func showEpisode(_ item: LibraryItem) {
        if selectedEpisodeID == nil { relatedEpisodes = library.episodes }
        selectedEpisodeID = item.id
        library.showDetails(item.id)
    }

    private func backFromDetails() {
        if !catalogDetails.isEmpty {
            _ = catalogDetails.popLast()
            library.showDetails(catalogDetails.last?.id, kind: catalogDetails.last?.kind ?? .video)
        } else if selectedEpisodeID != nil {
            selectedEpisodeID = nil
            relatedEpisodes = []
            library.showDetails(selectedTitleID)
        } else {
            selectedTitleID = nil
            preferredSeason = nil
            library.showDetails(nil)
        }
    }
}
