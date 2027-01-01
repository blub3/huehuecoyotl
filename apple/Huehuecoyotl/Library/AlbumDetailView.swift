import SwiftUI

struct AlbumDetailView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let itemID: Int64
    var trackID: Int64? = nil
    var openArtist: ((Int64) -> Void)? = nil
    var openAlbum: ((Int64) -> Void)? = nil
    @State private var expandedTrack: String?
    @State private var showsFormats = false

    var body: some View {
        Group {
            if let album = library.album, album.id == itemID {
                ScrollViewReader { proxy in
                    GalleryPage(maxWidth: GalleryWidth.detail) {
                        albumHeader(album)
                        if let trackID, !album.tracks.contains(where: { $0.id == trackID }) {
                            Label("Choose a format that includes this track.", systemImage: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        if let error = library.detailError {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        }
                        trackList(album)
                        if !album.otherEditions.isEmpty { otherEditions(album) }
                    }
                    .task(id: trackID) {
                        if let trackID {
                            expandedTrack = "album-\(trackID)"
                            proxy.scrollTo(trackID, anchor: .center)
                        }
                    }
                }
                .sheet(isPresented: $showsFormats) {
                    GalleryFormatSheet(heading: "Audio Formats", title: album.title,
                                       choices: album.versions.map(\.galleryChoice), selected: album.versionId,
                                       select: { library.selectAlbumFormat($0) })
                }
            } else if let error = library.detailError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else {
                ProgressView("Loading album…")
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle(title)
    }

    private var title: String {
        guard let album = library.album, album.id == itemID else { return String(localized: "Album") }
        return album.title
    }

    private func albumHeader(_ album: MusicAlbum) -> some View {
        HStack(alignment: .center, spacing: 19) {
            cover(album)
            VStack(alignment: .leading, spacing: 9) {
                Text(album.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if !album.artist.isEmpty {
                    if let openArtist, album.artistId > 0 {
                        Button(album.artistCredit ?? album.artist) { openArtist(album.artistId) }.buttonStyle(.link)
                            .accessibilityHint("Show primary artist")
                    } else {
                        Text(album.artistCredit ?? album.artist).foregroundStyle(.secondary)
                    }
                }
                let facts = [album.year.map(String.init) ?? "", album.releaseType.localizedCapitalized, album.genre,
                             String(localized: "\(album.tracks.count) tracks")].filter { !$0.isEmpty }
                Text(facts.joined(separator: " · ")).foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack { albumActions(album) }
                    VStack(alignment: .leading) { albumActions(album) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func albumActions(_ album: MusicAlbum) -> some View {
        Button { play(album) } label: { Label("Play Album", systemImage: "play.fill") }
            .buttonStyle(.borderedProminent)
            .disabled(!canPlay(album))
            .accessibilityIdentifier("gallery-play-album")
        if let version = album.versions.first(where: { $0.id == album.versionId }) {
            if version.saved {
                Label("Saved Offline", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else if version.online, version.sourceKind != "local", let file = album.tracks.first?.fileId, file > 0 {
                Button {
                    library.saveOffline(itemID: album.id, fileID: file)
                } label: { Label("Save Offline", systemImage: "arrow.down.circle") }
                .disabled(library.isSwitchingAlbumFormat || library.isChangingOfflineCopy(for: album.id))
            }
        }
        Menu {
            if album.playable && !library.isSwitchingAlbumFormat {
                MusicEnqueueActions(library: library, session: session, itemID: album.id, versionID: album.versionId)
                Divider()
            }
            Button("Edit Tags…") { library.editMusicTags(album.id) }
            MusicMatchActions(library: library, itemID: album.id, kind: .album, title: album.title, artist: album.artist)
        } label: { Label("More Actions", systemImage: "ellipsis.circle") }
        .fixedSize()
    }

    private func cover(_ album: MusicAlbum) -> some View {
        LibraryArtwork(path: album.posterFull.isEmpty ? album.poster : album.posterFull,
                       symbol: "music.note", width: 132, height: 132)
    }

    private func trackList(_ album: MusicAlbum) -> some View {
        let discs = Dictionary(grouping: album.tracks, by: \.disc)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                GalleryHeading(title: "Tracks")
                Spacer()
                if library.isSwitchingAlbumFormat {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading audio format")
                }
                if let version = album.versions.first(where: { $0.id == album.versionId }) {
                    if album.versions.count > 1 {
                        Button {
                            showsFormats = true
                        } label: {
                            Label(version.galleryChoice.title, systemImage: "opticaldisc")
                        }
                        .help("Choose Audio Format")
                        .accessibilityIdentifier("gallery-audio-formats")
                    } else {
                        Label(version.galleryChoice.title, systemImage: "opticaldisc").foregroundStyle(.secondary)
                    }
                }
            }
            if album.tracks.isEmpty { Text("No tracks available").foregroundStyle(.secondary) }
            ForEach(discs.keys.sorted(), id: \.self) { disc in
                VStack(alignment: .leading, spacing: 0) {
                    if discs.count > 1 {
                        Text("Disc \(disc)").font(.headline).padding(.bottom, 6)
                    }
                    ForEach(discs[disc] ?? []) { track in
                        Divider()
                        trackRow(track, album: album).id(track.id)
                    }
                }
            }
        }
    }

    private func trackRow(_ track: MusicTrack, album: MusicAlbum) -> some View {
        let current = library.nowPlayingMusic?.id == track.id && library.nowPlayingMusicFileID == track.fileId
        let version = album.versions.first { $0.id == album.versionId }
        let availability: LocalizedStringKey? = track.fileId == 0 ? "Unavailable in this format"
            : version?.online == false ? "Source offline" : nil
        return MusicTrackRow(identifier: "album-\(track.id)", title: track.title,
                             subtitle: track.artists == album.artist ? "" : track.artists, number: track.number,
                             durationMs: track.durationMs,
                             playback: current ? .init(status: session.music?.status) : nil,
                             information: .init(artist: track.artists.isEmpty ? album.artist : track.artists,
                                                release: album.title, format: version?.galleryChoice.title ?? "",
                                                availability: availability),
                             expandedTrack: $expandedTrack, canPlay: track.fileId > 0 && canPlay(album)) {
            guard track.fileId > 0, canPlay(album) else { return }
            library.playMusic(itemID: album.id, startingAt: track.id, versionID: album.versionId,
                              fileID: track.fileId, session: session, presentsPlayer: false)
        } actions: {
            trackActions(track, album: album)
        }
    }

    @ViewBuilder
    private func trackActions(_ track: MusicTrack, album: MusicAlbum) -> some View {
        if album.playable && track.fileId > 0 && !library.isSwitchingAlbumFormat {
            MusicEnqueueActions(library: library, session: session, itemID: track.id, versionID: album.versionId)
            Divider()
        }
        MusicMatchActions(library: library, itemID: track.id, kind: .track, title: track.title, artist: track.artists)
    }

    private func otherEditions(_ album: MusicAlbum) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GalleryHeading(title: "Other Releases")
            ForEach(album.otherEditions) { edition in
                Divider()
                Button { openAlbum?(edition.id) } label: {
                    HStack(spacing: 12) {
                        LibraryArtwork(path: edition.poster, symbol: "opticaldisc", width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(edition.title).font(.headline)
                            let facts = [edition.year.map(String.init) ?? "", String(localized: "\(edition.tracks) tracks")]
                            Text(facts.filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(openAlbum == nil)
            }
        }
    }

    private func canPlay(_ album: MusicAlbum) -> Bool {
        album.playable && !library.isPreparingMusicPlayback && !library.isSwitchingAlbumFormat
    }

    private func play(_ album: MusicAlbum, from trackID: Int64? = nil) {
        guard canPlay(album) else { return }
        library.playMusic(itemID: album.id, startingAt: trackID, versionID: album.versionId, session: session)
    }
}

private extension MusicAlbumFormat {
    var galleryChoice: GalleryFormatChoice {
        var quality: [String] = []
        if !codec.isEmpty { quality.append(codec.uppercased()) }
        if bitDepth > 0 && lossless { quality.append(String(localized: "\(bitDepth)‑bit")) }
        if sampleRate > 0 && (lossless || bitrate == 0) {
            let rate = (Double(sampleRate) / 1000).formatted(.number.precision(.fractionLength(0...2)))
            quality.append(String(localized: "\(rate) kHz"))
        }
        if bitrate > 0 && !lossless { quality.append(String(localized: "\(bitrate) kbps")) }
        let title = quality.isEmpty ? String(localized: "Audio File") : quality.joined(separator: " · ")
        let type = hires ? String(localized: "Hi-Res Lossless") : lossless ? String(localized: "Lossless") : ""
        let availability = saved ? String(localized: "Saved Offline") : ""
        let details = [edition, type, sourceName, String(localized: "\(tracks) tracks"), availability]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return GalleryFormatChoice(id: id, title: title, details: details, size: size, available: online || saved)
    }
}

struct MusicDuration: View {
    let milliseconds: Int64

    var body: some View {
        if milliseconds > 0 {
            let seconds = milliseconds / 1_000
            Text("\(seconds / 60):\(String(format: "%02lld", seconds % 60))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}
