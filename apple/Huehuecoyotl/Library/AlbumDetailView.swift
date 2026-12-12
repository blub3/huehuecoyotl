import SwiftUI

struct AlbumDetailView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let itemID: Int64
    var openArtist: ((Int64) -> Void)? = nil

    var body: some View {
        Group {
            if let album = library.album, album.id == itemID {
                trackList(album)
            } else if let error = library.detailError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("Loading album…")
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle(library.album?.title ?? String(localized: "Album"))
    }

    private func trackList(_ album: MusicAlbum) -> some View {
        let discs = Dictionary(grouping: album.tracks, by: \.disc)
        return List {
            HStack(alignment: .top, spacing: 18) {
                LibraryArtwork(path: album.posterFull.isEmpty ? album.poster : album.posterFull,
                               symbol: "music.note", width: 112, height: 112)
                VStack(alignment: .leading, spacing: 8) {
                    Text(album.title)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    if !album.artist.isEmpty {
                        if let openArtist, album.artistId > 0 {
                            Button(album.artist) { openArtist(album.artistId) }
                                .buttonStyle(.link)
                                .font(.title3)
                                .accessibilityHint("Show artist")
                        } else {
                            Text(album.artist).font(.title3)
                        }
                    }
                    let facts = [album.year.map(String.init) ?? "", album.genre].filter { !$0.isEmpty }
                    if !facts.isEmpty {
                        Text(facts.joined(separator: " · ")).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button {
                            play(album)
                        } label: {
                            Label("Play Album", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!album.playable || library.isPreparingMusicPlayback)
                        Button("Add to Playlist…") { library.choosePlaylist(for: album.id) }
                            .disabled(!album.playable || library.isChangingPlaylist)
                        Button("Edit Tags…") { library.editMusicTags(album.id) }
                    }
                    MusicMatchActions(library: library, itemID: album.id, kind: .album,
                                     title: album.title, artist: album.artist)
                }
            }
            .padding(.vertical, 12)

            if album.tracks.isEmpty {
                Text("No tracks available").foregroundStyle(.secondary)
            }
            ForEach(discs.keys.sorted(), id: \.self) { disc in
                Section {
                    ForEach(discs[disc] ?? []) { track in
                        Button {
                            play(album, from: track.id)
                        } label: {
                            trackRow(track, albumArtist: album.artist)
                        }
                        .buttonStyle(.plain)
                        .disabled(!album.playable || track.fileId == 0 || library.isPreparingMusicPlayback)
                        .accessibilityHint("Play from this track")
                        .contextMenu {
                            if album.playable && track.fileId != 0 {
                                MusicEnqueueActions(library: library, session: session, itemID: track.id,
                                                    versionID: album.versionId)
                            }
                            MusicMatchActions(library: library, itemID: track.id, kind: .track,
                                             title: track.title, artist: track.artists)
                        }
                    }
                } header: {
                    Text(discs.count > 1 ? LocalizedStringKey("Disc \(disc)") : "Tracks")
                }
            }
        }
    }

    private func trackRow(_ track: MusicTrack, albumArtist: String) -> some View {
        HStack(spacing: 12) {
            if track.number > 0 {
                Text(track.number, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 24, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                if !track.artists.isEmpty, track.artists != albumArtist {
                    Text(track.artists).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            MusicDuration(milliseconds: track.durationMs)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }

    private func play(_ album: MusicAlbum, from trackID: Int64? = nil) {
        library.playMusic(itemID: album.id, startingAt: trackID, versionID: album.versionId, session: session)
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
