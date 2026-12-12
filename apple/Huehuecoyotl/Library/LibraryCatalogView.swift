import SwiftUI

struct LibraryCatalogView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let searchAll: Bool
    let showItem: (LibraryItem) -> Void
    let showSources: () -> Void
    let selectSection: (MediaLibrary.Collection) -> Void
    let showAlbum: (Int64) -> Void

    var body: some View {
        Group {
            if searchAll {
                searchResults
                    .navigationTitle("Search")
                    .searchable(text: Binding(get: { library.searchText }, set: { library.search($0) }),
                                placement: .toolbar, prompt: "Search the library")
            } else if library.collection == .playlist {
                VStack(spacing: 0) {
                    mediaSections
                    MusicPlaylistsView(library: library, session: session, showAlbum: showAlbum)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    if library.collection.isMusic || library.collection.isAudiobook { mediaSections }
                    collection
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                    .navigationTitle(catalogTitle)
                    .searchable(text: option(\.text), placement: .toolbar,
                                prompt: Text(library.collection.searchPrompt))
                    .toolbar {
                        if library.collection.isMusic || library.collection.isAudiobook {
                            Button(action: showSources) {
                                Label("Sources Settings", systemImage: "folder.badge.plus")
                            }
                            .disabled(library.isChangingSource)
                        }
                        if library.collection == .track {
                            Button {
                                library.playTracks(session: session)
                            } label: {
                                Label("Play Tracks", systemImage: "play.fill")
                            }
                            .disabled(library.items.isEmpty || library.isLoadingPage || library.isPreparingMusicPlayback)
                        }
                        if library.collection.sorts.count > 1 {
                            Menu {
                                Picker("Sort", selection: option(\.sort)) {
                                    ForEach(library.collection.sorts, id: \.self) { sort in
                                        Text(sort.label(for: library.collection)).tag(sort)
                                    }
                                }
                            } label: {
                                Label(library.options.sort.label(for: library.collection), systemImage: "arrow.up.arrow.down")
                            }
                            .help("Sort library")
                        }
                        if !library.collection.filters.isEmpty {
                            musicFilterMenu
                        } else if !library.collection.statusFilters.isEmpty {
                            Menu {
                                Picker("Filter", selection: option(\.filter)) {
                                    ForEach(library.collection.statusFilters, id: \.self) { filter in
                                        Text(filter.label).tag(filter)
                                    }
                                }
                            } label: {
                                Label(library.options.filter.label, systemImage: "line.3.horizontal.decrease.circle")
                            }
                            .help("Filter library")
                        }
                    }
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
    }

    private var catalogTitle: LocalizedStringKey {
        if library.collection.isMusic { return "Music" }
        if library.collection.isAudiobook { return "Audiobooks" }
        return library.collection.title
    }

    private var mediaSections: some View {
        let sections = library.collection.isMusic
            ? MediaLibrary.Collection.musicSections : MediaLibrary.Collection.audiobookSections
        return Picker(catalogTitle, selection: Binding(get: { library.collection }, set: selectSection)) {
            ForEach(sections, id: \.self) { section in
                Text(section.title).tag(section)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 340)
        .padding(.vertical, 10)
    }

    private var musicFilterMenu: some View {
        Menu {
            ForEach(library.collection.filters, id: \.self) { filter in
                Toggle(filter.label, isOn: Binding(
                    get: { library.options.musicFilters.contains(filter) },
                    set: { enabled in
                        var options = library.options
                        if enabled { options.musicFilters.insert(filter) }
                        else { options.musicFilters.remove(filter) }
                        library.setOptions(options)
                    }
                ))
            }
        } label: {
            Label("Filter", systemImage: library.options.musicFilters.isEmpty
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .help("Filter library")
    }

    private func option<Value>(_ keyPath: WritableKeyPath<CatalogOptions, Value>) -> Binding<Value> {
        Binding {
            library.options[keyPath: keyPath]
        } set: { value in
            var options = library.options
            options[keyPath: keyPath] = value
            library.setOptions(options)
        }
    }

    @ViewBuilder
    private var collection: some View {
        if library.items.isEmpty {
            if library.isLoadingPage {
                ProgressView(library.options.terms.isEmpty ? "Loading library…" : "Searching…")
            } else {
                emptyCollection
            }
        } else {
            VStack(spacing: 0) {
                List(library.items) { item in
                    if item.kind == .track {
                        trackRow(item)
                    } else {
                        catalogRow(item)
                    }
                }
                    .id(library.offset)
                if library.total > library.pageSize {
                    Divider()
                    HStack {
                        Button("Previous") {
                            library.requestPage(at: max(0, library.offset - library.pageSize))
                        }
                        .disabled(library.offset == 0 || library.isLoadingPage)
                        Spacer()
                        Text("\(library.offset + 1)–\(library.offset + library.items.count) of \(library.total)")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Next") { library.requestPage(at: library.offset + library.pageSize) }
                            .disabled(library.offset + library.items.count >= library.total || library.isLoadingPage)
                    }
                    .padding(12)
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
    private var searchResults: some View {
        let terms = library.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let sections: [MediaLibrary.Collection] = [.movie, .show, .album, .artist, .track, .audiobook, .bookSeries]
        if terms.isEmpty {
            Label("Search the library", systemImage: "magnifyingglass")
                .foregroundStyle(.secondary)
        } else if sections.allSatisfy({ library.searchResults[$0]?.isEmpty != false }) {
            if library.isSearching {
                ProgressView("Searching…")
            } else {
                Text("No matches for “\(terms)”").font(.title2)
            }
        } else {
            List {
                ForEach(sections, id: \.self) { section in
                    if let matches = library.searchResults[section], !matches.isEmpty {
                        Section(section.title) {
                            ForEach(matches) { item in
                                if section == .track { trackRow(item) }
                                else { catalogRow(item) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func catalogRow(_ item: LibraryItem) -> some View {
        Button {
            showItem(item)
        } label: {
            HStack(spacing: 12) {
                let music = item.kind == .album || item.kind == .artist
                let symbol = switch item.kind {
                case .album: "music.note"
                case .artist: "person.crop.circle"
                case .show: "tv"
                case .audiobook: "headphones"
                case .bookSeries: "books.vertical"
                case .person: "person.crop.circle"
                default: "film"
                }
                LibraryArtwork(path: item.poster, symbol: symbol, width: music ? 54 : 42, height: music ? 54 : 63)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).foregroundStyle(.secondary)
                    }
                    if let year = item.year {
                        Text(verbatim: String(year)).foregroundStyle(.secondary)
                    }
                    if item.kind == .artist {
                        HStack(spacing: 8) {
                            Text(item.albums == 1 ? "1 album" : "\(item.albums) albums")
                            if item.hiresAlbums > 0 { Text("\(item.hiresAlbums) Hi-Res") }
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if item.saved {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Saved Offline")
                        .help("Saved Offline")
                }
                if item.isWatched {
                    Label(item.kind == .audiobook ? "Finished" : "Watched", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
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
        Button {
            showItem(item)
        } label: {
            HStack(spacing: 12) {
                LibraryArtwork(path: item.poster, symbol: "music.note", width: 44, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline)
                    let credit = [item.artist, item.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !credit.isEmpty { Text(credit).foregroundStyle(.secondary) }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    MusicDuration(milliseconds: item.durationMs)
                    let plays = item.plays == 1 ? String(localized: "1 play") : String(localized: "\(item.plays) plays")
                    let format = [item.format, item.plays > 0 ? plays : ""]
                        .filter { !$0.isEmpty }.joined(separator: " · ")
                    if !format.isEmpty { Text(format).font(.callout).foregroundStyle(.secondary) }
                }
                Image(systemName: "play.fill").accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Play from this track")
        .disabled(!item.onDisk || library.isLoadingPage || library.isPreparingMusicPlayback)
        .contextMenu {
            if item.onDisk {
                MusicEnqueueActions(library: library, session: session, itemID: item.id)
            }
            if let albumID = item.parentId {
                Button("Show Album") { showAlbum(albumID) }
            }
            MusicMatchActions(library: library, itemID: item.id, kind: .track, title: item.title, artist: item.artist)
        }
    }
}

private extension CatalogSort {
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

private extension MusicFilter {
    var label: LocalizedStringKey {
        switch self {
        case .credited: return "Include Track Artists"
        case .hires: return "Hi-Res"
        case .lossless: return "Lossless"
        case .unplayed: return "Never Played"
        }
    }
}

private extension CatalogFilter {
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
