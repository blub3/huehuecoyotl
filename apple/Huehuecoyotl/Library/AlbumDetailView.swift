import SwiftUI

struct AlbumDetailView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let itemID: Int64
    var trackID: Int64? = nil
    var openArtist: ((Int64) -> Void)? = nil
    var openAlbum: ((Int64) -> Void)? = nil
    var openTrack: ((Int64, Int64) -> Void)? = nil
    @State private var showsFormats = false

    var body: some View {
        Group {
            if let album = library.album, album.id == itemID {
                GalleryPage {
                    if let trackID {
                        trackHeader(album, track: album.tracks.first { $0.id == trackID })
                    } else {
                        albumHeader(album)
                    }
                    if let error = library.detailError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                    trackList(album)
                    if !album.otherEditions.isEmpty { otherEditions(album) }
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
        return album.tracks.first { $0.id == trackID }?.title ?? album.title
    }

    private func albumHeader(_ album: MusicAlbum) -> some View {
        HStack(alignment: .center, spacing: 19) {
            cover(album)
            VStack(alignment: .leading, spacing: 9) {
                Text(album.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if !album.artist.isEmpty {
                    if let openArtist, album.artistId > 0 {
                        Button(album.artist) { openArtist(album.artistId) }.buttonStyle(.link)
                            .accessibilityHint("Show artist")
                    } else {
                        Text(album.artist).foregroundStyle(.secondary)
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

    private func trackHeader(_ album: MusicAlbum, track: MusicTrack?) -> some View {
        HStack(alignment: .center, spacing: 19) {
            cover(album)
            VStack(alignment: .leading, spacing: 9) {
                Text(track?.title ?? String(localized: "Track Unavailable"))
                    .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if let openAlbum {
                    Button(album.title) { openAlbum(album.id) }.buttonStyle(.link)
                } else {
                    Text(album.title).foregroundStyle(.secondary)
                }
                if let track {
                    HStack {
                        Text(track.artists.isEmpty ? album.artist : track.artists)
                        MusicDuration(milliseconds: track.durationMs)
                    }
                    .foregroundStyle(.secondary)
                    HStack {
                        Button { play(album, from: track.id) } label: { Label("Play Track", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent)
                            .disabled(track.fileId == 0 || !canPlay(album))
                        trackMenu(track, album: album)
                    }
                } else {
                    Text("Choose a format that includes this track.").foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cover(_ album: MusicAlbum) -> some View {
        LibraryArtwork(path: album.posterFull.isEmpty ? album.poster : album.posterFull,
                       symbol: "music.note", width: 132, height: 132)
    }

    private func trackList(_ album: MusicAlbum) -> some View {
        let discs = Dictionary(grouping: album.tracks, by: \.disc)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                GalleryHeading(title: trackID == nil ? "Tracks" : "More from This Album")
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
                        trackRow(track, album: album)
                    }
                }
            }
        }
    }

    private func trackRow(_ track: MusicTrack, album: MusicAlbum) -> some View {
        HStack(spacing: 10) {
            Button {
                if let openTrack { openTrack(album.id, track.id) }
                else { play(album, from: track.id) }
            } label: {
                HStack(spacing: 12) {
                    Text(track.number > 0 ? track.number.formatted() : "—").monospacedDigit()
                        .foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).fontWeight(track.id == trackID ? .semibold : .regular)
                        if !track.artists.isEmpty, track.artists != album.artist {
                            Text(track.artists).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    MusicDuration(milliseconds: track.durationMs)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(openTrack == nil && (track.fileId == 0 || !canPlay(album)))
            .accessibilityHint(openTrack == nil ? "Play from this track" : "Show track details")
            if openTrack != nil {
                Button { play(album, from: track.id) } label: {
                    Label("Play \(track.title)", systemImage: "play.fill").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .disabled(track.fileId == 0 || !canPlay(album))
            }
            trackMenu(track, album: album)
        }
        .padding(.vertical, 7)
    }

    private func trackMenu(_ track: MusicTrack, album: MusicAlbum) -> some View {
        Menu {
            if album.playable && track.fileId > 0 && !library.isSwitchingAlbumFormat {
                MusicEnqueueActions(library: library, session: session, itemID: track.id, versionID: album.versionId)
                Divider()
            }
            MusicMatchActions(library: library, itemID: track.id, kind: .track, title: track.title, artist: track.artists)
        } label: {
            Label("Track Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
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
