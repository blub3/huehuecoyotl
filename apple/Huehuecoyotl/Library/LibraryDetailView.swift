import SwiftUI

struct LibraryDetailView: View {
    @ObservedObject var library: MediaLibrary
    let itemID: Int64
    @Binding var preferredSeason: Int64?
    var restoredEpisodeOffset = 0
    let play: (Int64) -> Void
    let showEpisode: (LibraryItem) -> Void
    let fixMatch: (LibraryItem) -> Void
    var playFile: ((Int64, Int64) -> Void)? = nil
    var relatedEpisodes: [LibraryItem] = []
    @State private var selectedFileID: Int64?
    @State private var showsFormats = false

    var body: some View {
        Group {
            if let detail = library.detail, detail.item.id == itemID {
                GalleryPage {
                    header(detail)
                    if let file = selectedFile(in: detail) {
                        playbackFile(detail)
                        MediaInformationDisclosure {
                            MediaInformationView(file: file).id(file.id)
                        }
                        .id(itemID)
                    }
                    if !detail.seasons.isEmpty {
                        seasonBrowser(detail)
                        MediaInformationDisclosure {
                            ShowMediaInformation(library: library).id(bestSeason(in: detail)?.id)
                        }
                        .id(itemID)
                    }
                    if detail.item.kind == .episode {
                        let siblings = relatedEpisodes.filter { $0.id != detail.item.id }
                        if !siblings.isEmpty {
                            VStack(alignment: .leading, spacing: 9) {
                                GalleryHeading(title: "More Episodes")
                                episodeRows(siblings)
                            }
                        }
                    }
                }
                .sheet(isPresented: $showsFormats) {
                    GalleryFormatSheet(heading: "Playback Files", title: detail.item.title,
                                       choices: detail.files.map(\.galleryChoice), selected: selectedFile(in: detail)?.id,
                                       select: { selectedFileID = $0 })
                }
            } else if let error = library.detailError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                ProgressView("Loading details…")
            }
        }
        .navigationTitle(library.detail?.item.title ?? String(localized: "Details"))
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
    }

    private func header(_ detail: VideoDetail) -> some View {
        let movieOrShow = detail.item.kind == .movie || detail.item.kind == .show
        let poster = detail.poster.isEmpty ? detail.item.poster : detail.poster
        let artwork = detail.backdrop.isEmpty ? poster : detail.backdrop
        return GalleryHero(title: detail.item.title, artwork: artwork, symbol: detail.item.gallerySymbol) {
            if !detail.parentTitle.isEmpty || !facts(for: detail).isEmpty {
                Text(([detail.parentTitle] + facts(for: detail)).filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(.white.opacity(0.86))
            }
            if !detail.originalTitle.isEmpty, detail.originalTitle != detail.item.title {
                Text(detail.originalTitle).foregroundStyle(.white.opacity(0.86))
            }
            if !detail.item.overview.isEmpty {
                Text(detail.item.overview).frame(maxWidth: 620, alignment: .leading).textSelection(.enabled)
            }
            if !detail.cast.isEmpty {
                Text("Starring \(detail.cast.prefix(6).formatted(.list(type: .and)))")
                    .font(.callout).foregroundStyle(.white.opacity(0.84))
            }
            if detail.item.isWatched { Label("Watched", systemImage: "checkmark.circle.fill").font(.callout) }
            if detail.item.onDisk {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actions(for: detail) }
                    VStack(alignment: .leading, spacing: 8) { actions(for: detail) }
                }
            } else {
                Text("Not in Library").foregroundStyle(.white.opacity(0.86))
            }
            if detail.item.kind == .show { groupCopies(detail.item, exportTitle: "Save Show As…") }
            if !detail.item.onDisk, movieOrShow {
                Button("Fix Match…") { fixMatch(detail.item) }
            }
            if library.hasMetadataKey == false, movieOrShow, artwork.isEmpty, detail.item.overview.isEmpty {
                Text("Add a TMDB API key in Settings to download posters and metadata.").font(.callout)
            }
        }
    }

    @ViewBuilder
    private func actions(for detail: VideoDetail) -> some View {
        let entry = detail.nextUp ?? detail.item
        let file = selectedFile(in: detail)
        Button {
            if detail.nextUp == nil, selectedFileID != nil, let file, let playFile { playFile(entry.id, file.id) }
            else { play(entry.id) }
        } label: { Label(playTitle(for: detail), systemImage: "play.fill") }
        .buttonStyle(.borderedProminent)
        .disabled(selectedFileID != nil && file?.isAvailable == false)
        .accessibilityIdentifier("gallery-play-video")

        if [.movie, .episode, .video].contains(detail.item.kind), selectedFileID == nil || file?.sourceKind != "local" {
            OfflineSaveButton(library: library, item: detail.item, fileID: selectedFileID)
        }
        Menu {
            let queued = PlaybackQueueEntry(entry, fileID: selectedFileID == nil ? nil : file?.id)
            Button("Play Next") { library.enqueue(queued, next: true) }
            Button("Add to Queue") { library.enqueue(queued, next: false) }
            if let export = selectedFileID == nil ? detail.item.exportFile : file?.export {
                SaveAsButton(library: library, file: export, itemID: detail.item.id)
            }
            Button(detail.item.isWatched ? "Mark as Unwatched" : "Mark as Watched") {
                library.setWatched(!detail.item.isWatched, itemID: detail.item.id)
            }
            if detail.item.kind == .movie || detail.item.kind == .show {
                Button("Fix Match…") { fixMatch(detail.item) }
            }
        } label: { Label("More Actions", systemImage: "ellipsis.circle") }
        .fixedSize()
    }

    private func selectedFile(in detail: VideoDetail) -> VideoLibraryFile? {
        detail.playbackFile(selectedID: selectedFileID)
    }

    @ViewBuilder
    private func playbackFile(_ detail: VideoDetail) -> some View {
        if let file = selectedFile(in: detail) {
            VStack(alignment: .leading, spacing: 9) {
                GalleryHeading(title: "Playback File")
                HStack {
                    if detail.files.count > 1, playFile != nil {
                        Button { showsFormats = true } label: {
                            Label(file.galleryChoice.title, systemImage: "film")
                        }
                        .help("Choose Playback File")
                        .accessibilityIdentifier("gallery-video-files")
                    } else {
                        Label(file.galleryChoice.title, systemImage: "film")
                    }
                    if !file.galleryChoice.details.isEmpty {
                        Text(file.galleryChoice.details).font(.callout).foregroundStyle(.secondary)
                    }
                    if !file.isAvailable { Text("Unavailable").font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func seasonBrowser(_ detail: VideoDetail) -> some View {
        let season = bestSeason(in: detail)
        let selection = Binding(
            get: { season?.id },
            set: {
                preferredSeason = $0
                library.selectSeason($0)
            }
        )
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                GalleryHeading(title: "Episodes")
                Spacer()
                if detail.seasons.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        if detail.seasons.count <= 5 {
                            HStack(spacing: 3) {
                                ForEach(detail.seasons) { choice in
                                    GallerySeasonButton(choice: choice, selected: choice.id == season?.id) {
                                        selection.wrappedValue = choice.id
                                    }
                                }
                            }
                            .padding(3)
                            .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                            .fixedSize()
                        }
                        Picker("Season", selection: selection) {
                            ForEach(detail.seasons) { choice in
                                Text(choice.seasonTitle).tag(Optional(choice.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .fixedSize()
                    }
                } else if let season {
                    Text(season.seasonTitle).foregroundStyle(.secondary)
                }
            }
            if let season, !season.overview.isEmpty {
                Text(season.overview).foregroundStyle(.secondary)
            }
            if let season, season.onDisk {
                HStack {
                    Button {
                        play(season.id)
                    } label: {
                        Label("Play Season", systemImage: "play.fill")
                    }
                    Button(season.isWatched ? "Mark Season as Unwatched" : "Mark Season as Watched") {
                        library.setWatched(!season.isWatched, itemID: season.id)
                    }
                }
                groupCopies(season, exportTitle: "Save Season As…")
            }
            if let error = library.episodeError {
                Label(error, systemImage: "exclamationmark.triangle")
            } else if library.episodes.isEmpty {
                if library.isLoadingEpisodes {
                    ProgressView("Loading episodes…")
                } else {
                    Text("No episodes found").foregroundStyle(.secondary)
                }
            } else {
                episodeRows(library.episodes)
                if library.episodeTotal > library.episodePageSize {
                    episodePagination
                }
            }
        }
        .task(id: season?.id) {
            preferredSeason = season?.id
            library.selectSeason(season?.id, episodeOffset: restoredEpisodeOffset)
        }
    }

    private func groupCopies(_ item: LibraryItem, exportTitle: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            OfflineGroupControl(library: library, item: item)
            if item.onDisk {
                SaveAsButton(library: library, file: nil, itemID: item.id, title: exportTitle)
            }
        }
    }

    private func episodeRows(_ episodes: [LibraryItem]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(episodes) { episode in
                Divider()
                episodeRow(episode)
            }
        }
    }

    private func episodeRow(_ episode: LibraryItem) -> some View {
        HStack(spacing: 12) {
            Button {
                showEpisode(episode)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    LibraryArtwork(path: episode.poster, symbol: "tv", width: 86, height: 49)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(episodeTitle(episode))
                            .font(.headline)
                        if !episode.overview.isEmpty {
                            Text(episode.overview)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if let minutes = episode.runtimeMin, minutes > 0 {
                            Text("\(minutes) min").foregroundStyle(.secondary)
                        }
                        if episode.isWatched {
                            Label("Watched", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.secondary)
                        } else if episode.progress > 0 {
                            ProgressView(value: min(episode.progress, 1))
                                .frame(maxWidth: 135)
                                .accessibilityLabel("Watched progress")
                        }
                        if !episode.onDisk {
                            Text("Not in Library").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("gallery-episode-\(episode.id)")

            if episode.onDisk {
                Button {
                    play(episode.id)
                } label: {
                    Label(episode.progress > 0 && !episode.isWatched ? "Resume" : "Play", systemImage: "play.fill")
                        .labelStyle(.iconOnly)
                }
                .help(episode.progress > 0 && !episode.isWatched ? "Resume Episode" : "Play Episode")
                .contextMenu {
                    if let file = episode.exportFile {
                        SaveAsButton(library: library, file: file, itemID: episode.id)
                    }
                    Button("Play Next") { library.enqueue(PlaybackQueueEntry(episode), next: true) }
                    Button("Add to Queue") { library.enqueue(PlaybackQueueEntry(episode), next: false) }
                    Button(episode.isWatched ? "Mark as Unwatched" : "Mark as Watched") {
                        library.setWatched(!episode.isWatched, itemID: episode.id)
                    }
                }
                OfflineSaveButton(library: library, item: episode)
            }
        }
        .padding(.vertical, 8)
    }

    private var episodePagination: some View {
        HStack {
            Button("Previous") {
                library.requestEpisodes(at: max(0, library.episodeOffset - library.episodePageSize))
            }
            .disabled(library.isLoadingEpisodes || library.episodeOffset == 0)
            Spacer()
            Text("\(library.episodeOffset + 1)–\(library.episodeOffset + library.episodes.count) of \(library.episodeTotal)")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Next") {
                library.requestEpisodes(at: library.episodeOffset + library.episodePageSize)
            }
            .disabled(library.isLoadingEpisodes || library.episodeOffset + library.episodes.count >= library.episodeTotal)
        }
    }

    private func bestSeason(in detail: VideoDetail) -> LibraryItem? {
        detail.seasons.first { $0.id == preferredSeason }
            ?? detail.seasons.first { $0.seasonNo == detail.nextUp?.seasonNo }
            ?? detail.seasons.first(where: \.onDisk)
            ?? detail.seasons.first
    }

    private func facts(for detail: VideoDetail) -> [String] {
        var facts: [String] = []
        if let season = detail.item.seasonNo, let episode = detail.item.episodeNo {
            facts.append(String(localized: "Season \(season), Episode \(episode)"))
        }
        if let year = detail.item.year { facts.append(String(year)) }
        if let minutes = detail.runtimeMin, minutes > 0 {
            facts.append(String(localized: "\(minutes) min"))
        }
        if let rating = detail.rating, rating > 0 {
            let score = rating.formatted(.number.precision(.fractionLength(1)))
            facts.append(String(localized: "TMDB \(score)/10"))
        }
        facts.append(contentsOf: detail.genres)
        return facts
    }

    private func episodeTitle(_ episode: LibraryItem) -> String {
        guard let number = episode.episodeNo else { return episode.title }
        return String(localized: "\(number). \(episode.title)")
    }

    private func playTitle(for detail: VideoDetail) -> String {
        let item = detail.nextUp ?? detail.item
        let resumes = !item.isWatched && (selectedFileID != nil && detail.nextUp == nil
            ? (selectedFile(in: detail)?.positionMs ?? 0) > 0 : item.progress > 0)
        if detail.nextUp != nil, let season = item.seasonNo, let episode = item.episodeNo {
            if item.isWatched { return String(localized: "Play Again") }
            return resumes ? String(localized: "Resume S\(season) E\(episode)")
                           : String(localized: "Play S\(season) E\(episode)")
        }
        if item.isWatched { return String(localized: "Play Again") }
        return resumes ? String(localized: "Resume") : String(localized: "Play")
    }
}

private struct GallerySeasonButton: View {
    let choice: LibraryItem
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            Text(choice.seasonTitle)
                .font(.callout.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(selected ? Color.accentColor.opacity(0.16) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("gallery-season-\(choice.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension VideoLibraryFile {
    var galleryChoice: GalleryFormatChoice {
        let suffix = (export.name as NSString).pathExtension.uppercased()
        let container = suffix.isEmpty ? format : suffix
        let dimensions: String
        if let width, let height, width > 0 && height > 0 {
            dimensions = "\(width)×\(height)"
        } else {
            dimensions = ""
        }
        let facts = [container, dimensions, hdr].filter { !$0.isEmpty }
        let title = facts.isEmpty ? export.name : facts.joined(separator: " · ")
        let availability = saved ? String(localized: "Saved Offline") : ""
        let info = [codec.uppercased(), edition, sourceName, availability]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return GalleryFormatChoice(id: id, title: title, details: info, size: size, available: isAvailable)
    }
}
