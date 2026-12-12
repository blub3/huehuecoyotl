import SwiftUI

struct ArtistDetailView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let itemID: Int64
    let showAlbum: (Int64) -> Void

    var body: some View {
        Group {
            if let artist = library.artist, artist.id == itemID {
                releases(artist)
            } else if let error = library.detailError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("Loading artist…")
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle(library.artist?.title ?? String(localized: "Artist"))
        .sheet(item: Binding(get: { library.artistNameEdit }, set: { edit in
            if edit == nil { library.closeArtistNameEditor() }
        })) { edit in
            ArtistNameSheet(library: library, edit: edit)
        }
    }

    private func releases(_ artist: MusicArtist) -> some View {
        let groups = Dictionary(grouping: artist.albums, by: \.releaseType)
        return List {
            HStack(alignment: .top, spacing: 18) {
                LibraryArtwork(path: artist.image, symbol: "person.crop.circle", width: 112, height: 112)
                VStack(alignment: .leading, spacing: 8) {
                    Text(artist.title)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Button("Edit Artist Name…") { library.editArtistName(artist) }
                    if !artist.biography.isEmpty {
                        Text(artist.biography).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if !artist.albums.isEmpty {
                        HStack {
                            Button {
                                library.playMusic(itemID: artist.id, session: session)
                            } label: {
                                Label("Play Artist", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(library.isPreparingMusicPlayback)
                            Button("Edit Tags…") { library.editMusicTags(artist.id) }
                        }
                    }
                    MusicMatchActions(library: library, itemID: artist.id, kind: .artist, title: artist.title)
                    Button("Merge with…") { library.beginArtistMerge(itemID: artist.id, name: artist.title) }
                }
            }
            .padding(.vertical, 12)

            ForEach(MusicArtist.Release.Kind.allCases, id: \.self) { kind in
                if let albums = groups[kind] {
                    releaseSection(kind.label, releases: albums)
                }
            }
            if !artist.appearsOn.isEmpty {
                releaseSection("Appears On", releases: artist.appearsOn)
            }
        }
    }

    private func releaseSection(_ label: LocalizedStringKey, releases: [MusicArtist.Release]) -> some View {
        Section(label) {
            ForEach(releases) { album in
                Button {
                    showAlbum(album.id)
                } label: {
                    HStack(spacing: 12) {
                        LibraryArtwork(path: album.poster, symbol: "music.note", width: 50, height: 50)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(album.title).font(.headline)
                            if let year = album.year {
                                Text(verbatim: String(year)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private extension MusicArtist.Release.Kind {
    var label: LocalizedStringKey {
        switch self {
        case .album: return "Albums"
        case .ep: return "EPs"
        case .single: return "Singles"
        case .compilation: return "Compilations"
        case .other: return "Other Releases"
        }
    }
}
