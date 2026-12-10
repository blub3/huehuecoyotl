import SwiftUI

struct LibraryCatalogView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let searchAll: Bool
    let showItem: (Int64) -> Void
    let showSources: () -> Void
    let addMusicFolder: () -> Void

    var body: some View {
        Group {
            if searchAll {
                searchResults
                    .navigationTitle("Search")
                    .searchable(text: Binding(get: { library.searchText }, set: { library.search($0) }),
                                placement: .toolbar, prompt: "Search movies and shows")
            } else {
                collection
                    .navigationTitle(library.collection.title)
                    .searchable(text: option(\.text), placement: .toolbar,
                                prompt: Text(library.collection.searchPrompt))
                    .toolbar {
                        if library.collection == .album {
                            Button(action: addMusicFolder) {
                                Label("Add Music Folder…", systemImage: "folder.badge.plus")
                            }
                            .disabled(library.isChangingSource)
                        }
                        Menu {
                            Picker("Sort", selection: option(\.sort)) {
                                ForEach(CatalogSort.allCases, id: \.self) { sort in
                                    Text(sort.label).tag(sort)
                                }
                            }
                        } label: {
                            Label(library.options.sort.label, systemImage: "arrow.up.arrow.down")
                        }
                        .help("Sort library")

                        if library.collection != .album {
                            Menu {
                                Picker("Filter", selection: option(\.filter)) {
                                    ForEach(CatalogFilter.allCases, id: \.self) { filter in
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
                List(library.items) { item in catalogRow(item) }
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
        } else {
            switch options.filter {
            case .unwatched: title = "No unwatched titles"
            case .saved: title = "No titles saved offline"
            case .all:
                switch library.collection {
                case .movie: title = "No movies found"
                case .show: title = "No shows found"
                case .album: title = "No albums found"
                }
            }
        }
        return VStack(spacing: 12) {
            Text(title).font(.title2)
            if options.terms.isEmpty, options.filter == .all {
                if library.collection == .album {
                    Button("Add Music Folder…", action: addMusicFolder)
                        .disabled(library.isChangingSource)
                } else {
                    Button("Show Sources", action: showSources)
                }
            } else {
                Button("Show All") { library.setOptions(CatalogOptions(sort: options.sort)) }
            }
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        let terms = library.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let movies = library.searchResults[.movie] ?? []
        let shows = library.searchResults[.show] ?? []
        if terms.isEmpty {
            Label("Search movies and shows", systemImage: "magnifyingglass")
                .foregroundStyle(.secondary)
        } else if movies.isEmpty, shows.isEmpty {
            if library.isSearching {
                ProgressView("Searching…")
            } else {
                Text("No matches for “\(terms)”").font(.title2)
            }
        } else {
            List {
                if !movies.isEmpty {
                    Section("Movies") { ForEach(movies) { item in catalogRow(item) } }
                }
                if !shows.isEmpty {
                    Section("Shows") { ForEach(shows) { item in catalogRow(item) } }
                }
            }
        }
    }

    private func catalogRow(_ item: LibraryItem) -> some View {
        Button {
            showItem(item.id)
        } label: {
            HStack(spacing: 12) {
                let isAlbum = item.kind == .album
                let symbol = isAlbum ? "music.note" : (item.kind == .show ? "tv" : "film")
                LibraryArtwork(path: item.poster, symbol: symbol, width: isAlbum ? 54 : 42, height: isAlbum ? 54 : 63)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).foregroundStyle(.secondary)
                    }
                    if let year = item.year {
                        Text(verbatim: String(year)).foregroundStyle(.secondary)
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
                    Label("Watched", systemImage: "checkmark.circle.fill")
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
                Button("Play Album") { library.playMusic(albumID: item.id, session: session) }
                    .disabled(library.isPreparingPlayback)
            } else if item.onDisk {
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
}

private extension CatalogSort {
    var label: LocalizedStringKey {
        switch self {
        case .title: return "A–Z"
        case .added: return "Recently Added"
        case .year: return "Year"
        }
    }
}

private extension CatalogFilter {
    var label: LocalizedStringKey {
        switch self {
        case .all: return "All"
        case .unwatched: return "Unwatched"
        case .saved: return "Saved Offline"
        }
    }
}
