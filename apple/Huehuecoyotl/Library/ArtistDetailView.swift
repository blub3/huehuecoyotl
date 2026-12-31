import SwiftUI

struct ArtistDetailView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let itemID: Int64
    let openMetadataSettings: () -> Void
    let showAlbum: (Int64) -> Void
    @Environment(\.openWindow) private var openWindow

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
        .task(id: artworkIdentity) {
            if artworkIdentity != nil { _ = try? await library.loadArtistArtwork(itemID) }
        }
        .sheet(item: Binding(get: { library.artistNameEdit }, set: { edit in
            if edit == nil { library.closeArtistNameEditor() }
        })) { edit in
            ArtistNameSheet(library: library, edit: edit)
        }
    }

    private var artworkIdentity: [String]? {
        guard let artist = library.artist, artist.id == itemID, let subject = artist.artworkSubject else { return nil }
        return [String(itemID), subject, artist.background ?? "", artist.image, artist.biography]
    }

    private func releases(_ artist: MusicArtist) -> some View {
        let groups = Dictionary(grouping: artist.albums, by: \.releaseType)
        let artwork = library.artistArtwork[artist.id].flatMap { $0.subject == artist.artworkSubject ? $0 : nil }
        return ArtistGalleryPage { viewportWidth in
            VStack(alignment: .leading, spacing: 24) {
                artistHeader(artist)
                ArtistBiographyView(biography: artist.biography, credit: artist.biographyCredit, article: artist.biographyArticle).id(artist.id)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ArtistPageArtwork(picture: artwork?.pageBackground, position: artwork?.pagePosition ?? 0.65,
                                        viewportWidth: viewportWidth))
            if !artist.albums.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    GalleryHeading(title: "Discography")
                    ForEach(MusicArtist.Release.Kind.allCases, id: \.self) { kind in
                        if let albums = groups[kind] {
                            releaseSection(kind.label, releases: albums, section: kind.rawValue)
                        }
                    }
                }
            }
            if !artist.appearsOn.isEmpty { releaseSection("Appears On", releases: artist.appearsOn, section: "appearances") }
        }
    }

    private func artistHeader(_ artist: MusicArtist) -> some View {
        HStack(alignment: .center, spacing: 19) {
            LibraryArtwork(path: artist.image, symbol: "person.crop.circle", width: 132, height: 132)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 9) {
                Text(artist.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if !artist.albums.isEmpty {
                    Text("\(artist.albums.count) releases").foregroundStyle(.secondary)
                }
                HStack {
                    if !artist.albums.isEmpty {
                        Button { library.playMusic(itemID: artist.id, session: session) } label: {
                            Label("Play Artist", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(library.isPreparingMusicPlayback)
                    }
                    Menu {
                        Button("Artist Artwork…") { openWindow(id: "artist-artwork", value: artist.id) }
                        Divider()
                        Button("Edit Artist Name…") { library.editArtistName(artist) }
                        if !artist.albums.isEmpty { Button("Edit Tags…") { library.editMusicTags(artist.id) } }
                        MusicMatchActions(library: library, itemID: artist.id, kind: .artist, title: artist.title)
                        Button("Merge with…") { library.beginArtistMerge(itemID: artist.id, name: artist.title) }
                        Button("Artist Metadata Settings…", action: openMetadataSettings)
                    } label: { Label("More Actions", systemImage: "ellipsis.circle") }
                    .fixedSize()
                }
                if let credit = artist.portraitCredit {
                    ArtistPortraitCredit(credit: credit)
                }
            }
        }
    }

    private func releaseSection(_ label: LocalizedStringKey, releases: [MusicArtist.Release], section: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(label).font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 125, maximum: 205), spacing: 14, alignment: .top)],
                      alignment: .leading, spacing: 16) {
                ForEach(Array(releases.enumerated()), id: \.element.id) { index, album in
                    Button { showAlbum(album.id) } label: {
                        GalleryTile(title: album.title, subtitle: album.year.map(String.init) ?? "",
                                    artwork: album.poster, symbol: "music.note", shape: .square)
                    }
                    .buttonStyle(.plain)
                    .galleryScrollItem(album.id, index: index, section: section)
                }
            }
        }
    }

}

struct ArtistBiographyView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    let biography: String
    var credit: ArtistMetadataCredit? = nil
    var article: URL? = nil

    var body: some View {
        let fullText = biography.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fullText.isEmpty {
            let preview = Self.excerpt(from: fullText)
            VStack(alignment: .leading, spacing: 7) {
                Text("About the Artist").font(.headline).accessibilityAddTraits(.isHeader)
                Text(expanded ? fullText : preview)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: GalleryWidth.prose, alignment: .leading)
                if preview != fullText {
                    Button(expanded ? "Show Less" : "Read More") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
                    }
                    .buttonStyle(.link)
                    .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                    .accessibilityIdentifier("artist-biography-toggle")
                }
                if let credit {
                    VStack(alignment: .leading, spacing: 2) {
                        if let article {
                            Link("Read on Wikipedia", destination: article)
                        }
                        Link(credit.author, destination: credit.source)
                        HStack(spacing: 5) {
                            Link(credit.license, destination: credit.licenseUrl)
                            if credit.changes != nil || (!expanded && preview != fullText) {
                                Text("· Excerpt shortened").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .font(.caption)
                }
            }
        }
    }

    static func excerpt(from text: String) -> String {
        let firstParagraph = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let limit = 360
        guard firstParagraph.count > limit else { return firstParagraph }
        let prefix = firstParagraph.prefix(limit)
        let lastSpace = prefix.lastIndex(where: \.isWhitespace)
        return (lastSpace.map { String(prefix[..<$0]) } ?? String(prefix)) + "…"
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
