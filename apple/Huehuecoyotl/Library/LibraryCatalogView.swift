import SwiftUI

struct LibraryCatalogView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    struct SearchResults {
        let query: String
        let groups: [LibrarySearchGroup]
        let loading: Bool
    }

    var search: SearchResults? = nil
    let showItem: (LibraryItem) -> Void
    let showSources: () -> Void
    let selectSection: (MediaLibrary.Collection) -> Void
    let showAlbum: (Int64, Int64?) -> Void
    let openPlaylist: (MusicPlaylistCard) -> Void
    @Binding var createsPlaylist: Bool
    @State private var expandedTrack: String?

    var body: some View {
        Group {
            if let search {
                searchPage(search).navigationTitle("Search Results")
            } else {
                browsePage.navigationTitle(library.collection == .playlist ?
                    (library.musicPlaylist?.card.title ?? String(localized: "Music")) : String(localized: catalogTitle))
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
    }

    private var browsePage: some View {
        VStack(spacing: 0) {
            if library.collection.isMusic || library.collection.isAudiobook { mediaSections }
            if library.collection == .playlist {
                MusicPlaylistsView(library: library, session: session, showAlbum: showAlbum,
                                   openPlaylist: openPlaylist, createsPlaylist: $createsPlaylist)
            } else {
                collection
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func searchPage(_ search: SearchResults) -> some View {
        if search.groups.isEmpty {
            if search.loading {
                ProgressView("Searching…")
            } else if search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("Search the library", systemImage: "magnifyingglass").foregroundStyle(.secondary)
            } else {
                Text("No matches for “\(search.query)”").font(.title2)
            }
        } else {
            GalleryPage {
                ForEach(search.groups) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        GalleryHeading(title: "\(group.kind.searchGroupTitle)")
                        if group.kind == .playlist {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(group.hits) { hit in
                                    if case .playlist(let card) = hit {
                                        LibrarySearchResultRow(hit: hit) { openPlaylist(card) }
                                    }
                                }
                            }
                            .frame(maxWidth: GalleryWidth.detail, alignment: .leading)
                        } else {
                            let items: [LibraryItem] = group.hits.compactMap { hit in
                                if case .item(let item) = hit { item } else { nil }
                            }
                            if group.kind == .track { trackRows(items) }
                            else { catalogGrid(items) }
                        }
                    }
                }
            }
        }
    }

    private var catalogTitle: LocalizedStringResource {
        if library.collection.isMusic { return "Music" }
        if library.collection.isAudiobook { return "Audiobooks" }
        return library.collection.title
    }

    private var mediaSections: some View {
        let sections = library.collection.isMusic
            ? MediaLibrary.Collection.musicSections : MediaLibrary.Collection.audiobookSections
        return Picker(selection: Binding(get: { library.collection }, set: selectSection)) {
            ForEach(sections, id: \.self) { section in
                Text(section.title).tag(section)
            }
        } label: { Text(catalogTitle) }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 340)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var collection: some View {
        if library.items.isEmpty {
            if library.isLoadingPage {
                ProgressView(library.options.terms.isEmpty ? "Loading library…" : "Searching…")
            } else if let error = library.catalogPages.error {
                LibraryBatchFooter(loading: false, error: error) { library.loadCatalogPage(retry: true) }
            } else {
                emptyCollection
            }
        } else {
            GalleryPage(maxWidth: library.collection == .track ? GalleryWidth.detail : .infinity,
                        loadNextBatch: library.catalogPages.shouldPrefetch ? { library.loadCatalogPage() } : nil) {
                GalleryHeading(title: "\(library.collection.title)")
                if library.collection == .track {
                    trackRows(library.items)
                } else {
                    catalogGrid(library.items)
                }
                LibraryBatchFooter(loading: library.isLoadingPage, error: library.catalogPages.error) {
                    library.loadCatalogPage(retry: true)
                }
            }
        }
    }

    private var emptyCollection: some View {
        let options = library.options
        let title: LocalizedStringKey
        if !options.terms.isEmpty {
            title = "No matches for “\(options.terms)”"
        } else if !options.musicFilters.isEmpty {
            title = "No matches for these filters"
        } else {
            switch options.filter {
            case .unwatched: title = "No unwatched titles"
            case .saved: title = "No titles saved offline"
            case .unread: title = "No unread audiobooks"
            case .inProgress: title = "No audiobooks in progress"
            case .finished: title = "No finished audiobooks"
            case .all:
                switch library.collection {
                case .movie: title = "No movies found"
                case .show: title = "No shows found"
                case .episode: title = "No episodes found"
                case .album: title = "No albums found"
                case .artist: title = "No artists found"
                case .track: title = "No tracks found"
                case .playlist: title = "No playlists found"
                case .audiobook: title = "No audiobooks found"
                case .author: title = "No authors found"
                case .bookSeries: title = "No series found"
                case .narrator: title = "No narrators found"
                }
            }
        }
        return VStack(spacing: 12) {
            Text(title).font(.title2)
            if options.terms.isEmpty, options.queryFilter.isEmpty {
                Button("Open Sources Settings…", action: showSources)
                    .disabled(library.isChangingSource)
            } else {
                Button("Show All") { library.setOptions(CatalogOptions(sort: options.sort)) }
            }
        }
    }

    @ViewBuilder
    private func catalogGrid(_ items: [LibraryItem]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135, maximum: 220), spacing: 14, alignment: .top)],
                  alignment: .leading, spacing: 16) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                catalogTile(item)
                    .id(item.id)
                    .galleryScrollItem(item.id, index: index, section: item.kind.rawValue)
            }
        }
    }

    private func trackRows(_ items: [LibraryItem]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                VStack(spacing: 0) {
                    Divider()
                    trackRow(item)
                }
                .id(item.id)
                .galleryScrollItem(item.id, index: index, section: item.kind.rawValue)
            }
        }
        .frame(maxWidth: GalleryWidth.detail, alignment: .leading)
    }

    private func catalogTile(_ item: LibraryItem) -> some View {
        Button { showItem(item) } label: {
            GalleryTile(title: item.title, subtitle: item.gallerySubtitle, artwork: item.poster,
                        symbol: item.gallerySymbol, shape: item.galleryShape,
                        progress: item.progress, saved: item.saved,
                        completed: item.isWatched ? (item.kind == .audiobook ? "Finished" : "Watched") : nil)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library-item-\(item.kind.rawValue)-\(item.id)")
        .contextMenu {
            if item.kind == .album {
                Button("Play Album") { library.playMusic(itemID: item.id, session: session) }
                    .disabled(library.isPreparingMusicPlayback)
                MusicEnqueueActions(library: library, session: session, itemID: item.id)
                MusicMatchActions(library: library, itemID: item.id, kind: .album, title: item.title,
                                 artist: item.artist.isEmpty ? item.subtitle : item.artist)
            } else if item.kind == .artist {
                Button("Play Artist") { library.playMusic(itemID: item.id, session: session) }
                    .disabled(item.albums == 0 || library.isPreparingMusicPlayback)
                if item.albums > 0 {
                    MusicEnqueueActions(library: library, session: session, itemID: item.id)
                }
                MusicMatchActions(library: library, itemID: item.id, kind: .artist, title: item.title)
                Button("Merge with…") { library.beginArtistMerge(itemID: item.id, name: item.title) }
            } else if item.kind == .audiobook {
                Button("Play Audiobook") { library.playBook(item.id, session: session) }
                    .disabled(library.isPreparingPlayback)
            } else if item.onDisk && item.kind != .person && item.kind != .bookSeries {
                Button("Play") { library.play(itemID: item.id, session: session) }
                if item.kind == .movie {
                    Button("Play Next") { library.enqueue(PlaybackQueueEntry(item), next: true) }
                    Button("Add to Queue") { library.enqueue(PlaybackQueueEntry(item), next: false) }
                }
                Button(item.isWatched ? "Mark as Unwatched" : "Mark as Watched") {
                    library.setWatched(!item.isWatched, itemID: item.id)
                }
            }
        }
    }

    private func trackRow(_ item: LibraryItem) -> some View {
        let credit = [item.artist, item.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
        let current = library.nowPlayingMusic?.id == item.id
        return MusicTrackRow(identifier: search == nil ? "catalog-\(item.id)" : "search-\(item.id)",
                             title: item.title, subtitle: credit, artwork: item.poster,
                             durationMs: item.durationMs, format: item.format,
                             playback: current ? .init(status: session.music?.status) : nil,
                             information: .init(artist: item.artist, release: item.subtitle, format: item.format,
                                                availability: item.onDisk ? nil : "Unavailable",
                                                showRelease: item.parentId.map { id in { showAlbum(id, nil) } }),
                             expandedTrack: $expandedTrack,
                             canPlay: item.onDisk && search?.loading != true &&
                                !library.isPreparingMusicPlayback) {
            if search != nil {
                library.playMusic(itemID: item.id, startingAt: item.id, session: session, presentsPlayer: false)
            } else {
                library.playTracks(startingAt: item.id, session: session, presentsPlayer: false)
            }
        } actions: {
            if item.onDisk {
                MusicEnqueueActions(library: library, session: session, itemID: item.id)
            }
            if let albumID = item.parentId {
                Button("Show Album") { showAlbum(albumID, nil) }
            }
            MusicMatchActions(library: library, itemID: item.id, kind: .track, title: item.title, artist: item.artist)
        }
    }
}

extension CatalogSort {
    func label(for collection: MediaLibrary.Collection) -> LocalizedStringKey {
        switch self {
        case .title: return collection == .track ? "Title" : "A–Z"
        case .added: return "Recently Added"
        case .year: return "Year"
        case .artist: return "Artist"
        case .album: return "Album"
        case .duration: return "Duration"
        case .quality: return "Quality"
        case .plays: return "Plays"
        }
    }
}

extension MusicFilter {
    var label: LocalizedStringKey {
        switch self {
        case .credited: return "Include Track Artists"
        case .hires: return "Hi-Res"
        case .lossless: return "Lossless"
        case .unplayed: return "Never Played"
        }
    }
}

extension CatalogFilter {
    var label: LocalizedStringKey {
        switch self {
        case .all: return "All"
        case .unwatched: return "Unwatched"
        case .saved: return "Saved Offline"
        case .unread: return "Unread"
        case .inProgress: return "In Progress"
        case .finished: return "Finished"
        }
    }
}
