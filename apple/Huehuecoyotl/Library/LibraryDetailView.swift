import SwiftUI

struct LibraryDetailView: View {
    @ObservedObject var library: MediaLibrary
    let itemID: Int64
    @Binding var preferredSeason: Int64?
    let play: (Int64) -> Void
    let showEpisode: (LibraryItem) -> Void
    let fixMatch: (LibraryItem) -> Void

    var body: some View {
        Group {
            if let detail = library.detail, detail.item.id == itemID {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        header(detail)
                        if !detail.seasons.isEmpty {
                            seasonBrowser(detail)
                        }
                    }
                    .frame(maxWidth: 850, alignment: .leading)
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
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
        let artwork = detail.item.kind == .episode ? detail.item.poster : detail.poster
        let poster = artwork.isEmpty ? detail.item.poster : artwork
        return HStack(alignment: .top, spacing: 20) {
            LibraryArtwork(path: poster, symbol: detail.item.kind == .movie ? "film" : "tv",
                           width: 144, height: detail.item.kind == .episode ? 81 : 216)
            VStack(alignment: .leading, spacing: 10) {
                if !detail.parentTitle.isEmpty {
                    Text(detail.parentTitle).foregroundStyle(.secondary)
                }
                Text(detail.item.title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                if !detail.originalTitle.isEmpty, detail.originalTitle != detail.item.title {
                    Text(detail.originalTitle).foregroundStyle(.secondary)
                }
                let facts = facts(for: detail)
                if !facts.isEmpty {
                    Text(facts.joined(separator: " · ")).foregroundStyle(.secondary)
                }
                if !detail.item.overview.isEmpty {
                    Text(detail.item.overview)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if !detail.cast.isEmpty {
                    let cast = detail.cast.prefix(6).formatted(.list(type: .and))
                    Text("Starring \(cast)").foregroundStyle(.secondary)
                }
                if detail.item.isWatched {
                    Label("Watched", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                if library.hasMetadataKey == false, movieOrShow, poster.isEmpty, detail.item.overview.isEmpty {
                    Text("Add a TMDB API key in Settings to download posters and metadata.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if detail.item.onDisk {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { actions(for: detail) }
                        VStack(alignment: .leading, spacing: 10) { actions(for: detail) }
                    }
                } else {
                    Text("Not in Library").foregroundStyle(.secondary)
                }
                if detail.item.kind == .show {
                    groupCopies(detail.item, exportTitle: "Save Show As…")
                }
                if movieOrShow {
                    Button("Fix Match…") { fixMatch(detail.item) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func actions(for detail: VideoDetail) -> some View {
        Button {
            play(detail.nextUp?.id ?? detail.item.id)
        } label: {
            Label(playTitle(for: detail), systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)

        Menu("Queue") {
            let entry = detail.nextUp ?? detail.item
            Button("Play Next") { library.enqueue(PlaybackQueueEntry(entry), next: true) }
            Button("Add to Queue") { library.enqueue(PlaybackQueueEntry(entry), next: false) }
        }

        if detail.item.kind == .movie || detail.item.kind == .episode {
            OfflineSaveButton(library: library, item: detail.item)
            if let file = detail.item.exportFile {
                SaveAsButton(library: library, file: file, itemID: detail.item.id)
            }
        }

        Button(detail.item.isWatched ? "Mark as Unwatched" : "Mark as Watched") {
            library.setWatched(!detail.item.isWatched, itemID: detail.item.id)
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
            Divider()
            HStack {
                Text("Episodes")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Season", selection: selection) {
                    ForEach(detail.seasons) { season in
                        Text(season.seasonTitle).tag(Optional(season.id))
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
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
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(library.episodes) { episode in
                        Divider()
                        episodeRow(episode)
                    }
                }
                if library.episodeTotal > library.episodePageSize {
                    episodePagination
                }
            }
        }
        .task(id: season?.id) {
            preferredSeason = season?.id
            library.selectSeason(season?.id)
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

    private func episodeRow(_ episode: LibraryItem) -> some View {
        HStack(spacing: 12) {
            Button {
                showEpisode(episode)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    LibraryArtwork(path: episode.poster, symbol: "tv", width: 112, height: 63)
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
        let resumes = item.progress > 0 && !item.isWatched
        if detail.nextUp != nil, let season = item.seasonNo, let episode = item.episodeNo {
            if item.isWatched { return String(localized: "Play Again") }
            return resumes ? String(localized: "Resume S\(season) E\(episode)")
                           : String(localized: "Play S\(season) E\(episode)")
        }
        if item.isWatched { return String(localized: "Play Again") }
        return resumes ? String(localized: "Resume") : String(localized: "Play")
    }
}
