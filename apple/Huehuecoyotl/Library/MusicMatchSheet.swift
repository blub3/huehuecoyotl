import SwiftUI

enum MusicMatchKind: String {
    case album, artist, track

    var entity: String {
        switch self {
        case .album: return "release"
        case .artist: return "artist"
        case .track: return "recording"
        }
    }

    var symbol: String { self == .artist ? "person.crop.circle" : "music.note" }

    func link(to id: String?) -> URL? {
        guard let id, let uuid = UUID(uuidString: id) else { return nil }
        return URL(string: "https://musicbrainz.org/\(entity)/\(uuid.uuidString.lowercased())")
    }
}

struct MusicMatchCandidate: Decodable, Identifiable {
    struct Comparison: Decodable {
        let label: String
        let ok: Bool
    }

    let id: String
    let title: String
    let artist: String?
    let date: String?
    let year: Int?
    let country: String?
    let label: String?
    let formats: [String]?
    let savedDetails: String?
    let type: String?
    let tracks: Int?
    let localTracks: Int?
    let image: String?
    let current: Bool
    let begin: String?
    let end: String?
    let albums: Int?
    let ofAlbums: Int?
    let lengthMs: Int64?
    let release: String?
    let fit: String?
    let good: Bool?
    let compare: [Comparison]?

    var coverURL: URL? {
        guard let image, let url = URL(string: image), url.scheme == "https",
              url.host == "coverartarchive.org" else { return nil }
        return url
    }

    func metadata(for kind: MusicMatchKind) -> String {
        let details: [String?]
        switch kind {
        case .album:
            details = [type?.localizedCapitalized, date ?? year.map(String.init), country, label,
                       formats?.joined(separator: " + ")]
        case .artist:
            details = [type, country, [begin, end].compactMap { $0 }.joined(separator: " – ")]
        case .track:
            details = [release, year.map(String.init)]
        }
        return details
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    var recordingFit: String? {
        guard let fit else { return nil }
        let parts = fit.split(separator: ":", maxSplits: 1)
        if parts.count == 2 {
            let detail = String(parts[1])
            switch parts[0] {
            case "lengthAgrees": return String(localized: "Length agrees: \(detail)")
            case "lengthDiffers": return String(localized: "Length differs by \(detail)")
            default: break
            }
        }
        return fit == "otherArtist" ? String(localized: "Different artist") : nil
    }
}

struct MusicMatchSearch: Decodable {
    struct Current: Decodable {
        let title: String
        let state: String
        let locked: Bool
        let releaseId: String?
        let musicBrainzId: String?
    }

    let current: Current
    let candidates: [MusicMatchCandidate]
}

struct AlbumMatchPreview: Decodable {
    struct Track: Decodable {
        let disc: Int
        let position: Int
        let title: String
        let length: String?
        let theirs: String?
        let theirLength: String?
        let ok: Bool
    }

    let tracks: [Track]
    let agree: Int
    let total: Int
    let extra: Int
}

struct MusicMatchFlow {
    enum Mode { case manual, automatic }

    let itemID: Int64
    let kind: MusicMatchKind
    let title: String
    let artist: String
    var mode: Mode
    var reviewRevision: Int64?
    var pending: LibraryMatchPending?
    var search: MusicMatchSearch?
    var candidate: MusicMatchCandidate?
    var preview: AlbumMatchPreview?
    var completedID: Int64?
    var rematchResult: LibraryMatchOutcome.Result?
    var error: String?

    var isUpdating: Bool { pending?.action == .matchChoose || pending?.action == .matchAgain }
    var canChoose: Bool { candidate != nil && pending == nil && (kind != .album || preview != nil) }
}

struct MusicMatchActions: View {
    let library: MediaLibrary
    let itemID: Int64
    let kind: MusicMatchKind
    let title: String
    var artist = ""

    var body: some View {
        Group {
            Button("Fix MusicBrainz Match…") {
                library.beginMusicMatching(itemID: itemID, kind: kind, title: title, artist: artist)
            }
            Button("Match Again Automatically…") {
                library.beginMusicMatching(itemID: itemID, kind: kind, title: title, artist: artist, mode: .automatic)
            }
        }
    }
}

@MainActor
struct MusicMatchSheet: View {
    @ObservedObject var library: MediaLibrary
    let kind: MusicMatchKind
    let close: @MainActor () -> Void
    let openMetadataSettings: @MainActor () -> Void

    @State private var title: String
    @State private var artist: String
    @FocusState private var titleFocused: Bool

    init(library: MediaLibrary, flow: MusicMatchFlow,
         close: @escaping @MainActor () -> Void,
         openMetadataSettings: @escaping @MainActor () -> Void) {
        self.library = library
        kind = flow.kind
        self.close = close
        self.openMetadataSettings = openMetadataSettings
        _title = State(initialValue: flow.title)
        _artist = State(initialValue: flow.artist)
    }

    private var flow: MusicMatchFlow? { library.musicMatching }
    private var isAutomatic: Bool { flow?.mode == .automatic }
    private var isReview: Bool { flow?.reviewRevision != nil }
    private var sheetTitle: LocalizedStringKey {
        if isReview { return "Review MusicBrainz Match" }
        return isAutomatic ? "Match Again Automatically" : "Fix MusicBrainz Match"
    }
    private var searchPlaceholder: LocalizedStringKey {
        switch kind {
        case .album: return "Album title or MusicBrainz link"
        case .artist: return "Artist name or MusicBrainz link"
        case .track: return "Track title or MusicBrainz link"
        }
    }

    private var chooseTitle: LocalizedStringKey {
        switch kind {
        case .album: return "Use This Release"
        case .artist: return "Use This Artist"
        case .track: return "Use This Recording"
        }
    }

    private var canSearch: Bool {
        !isAutomatic && library.audioMetadataOnline == true && flow?.pending == nil &&
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(sheetTitle).font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if library.audioMetadataOnline == true || flow?.isUpdating == true {
                if isAutomatic {
                    automaticStatus
                } else if let candidate = flow?.candidate {
                    review(candidate)
                } else {
                    if flow?.rematchResult == .review {
                        Text("Several matches fit. Review the results before choosing.")
                            .foregroundStyle(.secondary)
                    }
                    searchControls
                    searchResults
                }
            } else if library.audioMetadataOnline == false {
                Text("Turn on Look Up Metadata Online in Metadata settings to use MusicBrainz.")
                    .foregroundStyle(.secondary)
                Button("Open Metadata Settings…") { openMetadataSettings() }
                Spacer()
            } else {
                ProgressView("Checking metadata settings…")
                Spacer()
            }
            if let error = flow?.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Divider()
            footer
        }
        .padding(22)
        .frame(minWidth: 615, idealWidth: 690, minHeight: 450, idealHeight: 550)
        .interactiveDismissDisabled(flow?.isUpdating == true)
        .task { start() }
        .onChange(of: library.audioMetadataOnline) { enabled in
            if enabled == true { start() }
        }
        .onChange(of: isAutomatic) { automatic in titleFocused = !automatic }
        .onChange(of: flow?.completedID) { id in
            if id != nil && !isAutomatic { close() }
        }
    }

    private func start() {
        if isAutomatic {
            if flow?.error == nil { library.rematchMusic() }
        } else {
            titleFocused = true
            if flow?.search == nil { search() }
        }
    }

    @ViewBuilder
    private var automaticStatus: some View {
        if let flow {
            Text(flow.title).font(.headline)
            if flow.pending?.action == .matchAgain {
                ProgressView("Looking up the match in MusicBrainz…")
            } else {
                switch flow.rematchResult {
                case .locked:
                    Label("This match was chosen manually.", systemImage: "lock")
                    Text("A confident MusicBrainz match can replace your choice.").foregroundStyle(.secondary)
                case .newly, .changed:
                    Label("MusicBrainz match updated.", systemImage: "checkmark.circle")
                case .unchanged:
                    Label("The current match is up to date.", systemImage: "checkmark.circle")
                case .notFound:
                    Text("No confident MusicBrainz match found.").foregroundStyle(.secondary)
                case .review, nil:
                    EmptyView()
                }
            }
        }
        Spacer()
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let current = flow?.search?.current {
                HStack {
                    Text(current.title).font(.headline)
                    if current.locked {
                        Label("Chosen Manually", systemImage: "lock")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else if current.state == "matched" {
                        Text("Matched Automatically").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let link = kind.link(to: current.musicBrainzId ?? current.releaseId) {
                        Link(kind == .album ? "Current Release" : "Current Match", destination: link)
                    }
                }
            } else if let title = flow?.title {
                Text(title).font(.headline)
            }
            HStack(spacing: 10) {
                TextField(searchPlaceholder, text: $title)
                    .focused($titleFocused)
                    .onSubmit { search() }
                if kind != .artist {
                    TextField("Artist (optional)", text: $artist)
                        .frame(maxWidth: 200)
                        .onSubmit { search() }
                }
                Button("Search") { search() }.disabled(!canSearch)
            }
            .disabled(flow?.pending != nil)
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        if flow?.pending?.action == .matchSearch {
            ProgressView("Searching MusicBrainz…")
            Spacer()
        } else if let results = flow?.search {
            if results.candidates.isEmpty {
                Text(kind == .artist ? "No artists found. Try another spelling or paste a MusicBrainz artist link."
                     : "No matches found. Try another spelling or leave the artist field blank.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(results.candidates) { candidate in
                    Button {
                        library.previewMusicMatch(candidate)
                    } label: {
                        HStack(spacing: 12) {
                            candidateSummary(candidate)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
                }
                .listStyle(.plain)
            }
        } else {
            Spacer()
        }
    }

    private func candidateSummary(_ candidate: MusicMatchCandidate) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: candidate.coverURL) { phase in
                ZStack {
                    Rectangle().fill(.quaternary)
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: kind.symbol).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 50, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(candidate.title).font(.headline)
                    if candidate.current {
                        Text("Current Match").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let artist = candidate.artist, !artist.isEmpty { Text(artist).foregroundStyle(.secondary) }
                if let savedDetails = candidate.savedDetails, !savedDetails.isEmpty {
                    Text(savedDetails).font(.callout).foregroundStyle(.secondary)
                }
                let details = candidate.metadata(for: kind)
                if !details.isEmpty || candidate.lengthMs != nil {
                    HStack {
                        if !details.isEmpty { Text(details) }
                        if let duration = candidate.lengthMs { MusicDuration(milliseconds: duration) }
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                if let tracks = candidate.tracks, let localTracks = candidate.localTracks {
                    Text("Release tracks: \(tracks) · Library tracks: \(localTracks)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let count = candidate.albums, let total = candidate.ofAlbums, total > 0 {
                    fitLabel(Text("\(count) of \(total) library albums match"), matches: count > 0)
                }
                if let fit = candidate.recordingFit {
                    fitLabel(Text(fit), matches: candidate.good == true)
                }
            }
        }
    }

    private func fitLabel(_ title: Text, matches: Bool) -> some View {
        Label {
            title
        } icon: {
            Image(systemName: matches ? "checkmark.circle" : "exclamationmark.circle")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func review(_ candidate: MusicMatchCandidate) -> some View {
        HStack(alignment: .top) {
            candidateSummary(candidate)
            Spacer()
            if let link = kind.link(to: candidate.id) { Link("View on MusicBrainz", destination: link) }
        }
        if kind == .album {
            albumComparison
        } else {
            if let rows = candidate.compare, !rows.isEmpty {
                List {
                    Section("Library → MusicBrainz") {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            fitLabel(Text(row.label), matches: row.ok)
                        }
                    }
                }
                .listStyle(.plain)
            } else {
                Spacer()
            }
            if kind == .artist {
                Text("Choosing this artist locks the match and refreshes the artist’s metadata.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Choosing this recording locks the match in your library and preserves the file’s tags.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var albumComparison: some View {
        if let preview = flow?.preview {
            HStack {
                Text("\(preview.agree) of \(preview.total) library tracks match")
                    .font(.headline)
                Spacer()
                if preview.extra > 0 {
                    Text("Additional release tracks: \(preview.extra)").foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("Library").frame(maxWidth: .infinity, alignment: .leading)
                Text("MusicBrainz").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption.bold())
            .foregroundStyle(.secondary)
            List {
                ForEach(Array(preview.tracks.enumerated()), id: \.offset) { _, track in
                    comparisonRow(track)
                }
            }
            .listStyle(.plain)
            Text("Choosing a release locks the album’s match for future lookups.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if flow?.pending?.action == .matchPreview {
            ProgressView("Comparing track lists…")
            Spacer()
        } else {
            Spacer()
        }
    }

    private func comparisonRow(_ track: AlbumMatchPreview.Track) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Disc \(track.disc), track \(track.position)").font(.caption).foregroundStyle(.secondary)
                Text(track.title)
                if let length = track.length { Text(length).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                if let title = track.theirs {
                    Label(title, systemImage: track.ok ? "checkmark.circle" : "exclamationmark.circle")
                        .accessibilityHint(track.ok ? "Matches the library track" : "Differs from the library track")
                } else {
                    Label("Track Missing", systemImage: "minus.circle").foregroundStyle(.secondary)
                }
                if let length = track.theirLength { Text(length).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    private var footer: some View {
        HStack {
            Button(closeTitle) { close() }
                .keyboardShortcut(.cancelAction)
                .disabled(flow?.isUpdating == true)
            Spacer()
            if isAutomatic && library.audioMetadataOnline == true && flow?.pending == nil {
                if flow?.rematchResult == .locked {
                    Button("Match Again") { library.rematchMusic(replaceManualMatch: true) }
                } else if flow?.rematchResult == .notFound {
                    Button("Choose a Match…") { library.openMusicMatchSearch() }
                } else if flow?.error != nil {
                    Button("Try Again") { library.rematchMusic() }
                }
            } else if !isAutomatic && library.audioMetadataOnline == true && flow?.candidate != nil {
                Button("Back to Results") { library.leaveMusicMatchPreview() }
                    .disabled(flow?.isUpdating == true)
                Button(chooseTitle) { library.chooseMusicMatch() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(flow?.canChoose != true)
            }
            if flow?.pending?.action == .matchChoose {
                ProgressView("Saving match…").controlSize(.small)
            }
        }
    }

    private var closeTitle: LocalizedStringKey {
        if isReview { return "Back to Review List" }
        if isAutomatic && flow?.pending == nil {
            return flow?.rematchResult == .locked ? "Keep My Choice" : "Done"
        }
        return "Cancel"
    }

    private func search() {
        guard canSearch else { return }
        library.searchMusicMatches(title: title, artist: artist)
    }
}
