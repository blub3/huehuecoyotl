import SwiftUI

struct AlbumMatchCandidate: Decodable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let date: String?
    let year: Int?
    let country: String?
    let label: String?
    let formats: [String]
    let type: String?
    let tracks: Int?
    let localTracks: Int
    let image: String
    let current: Bool

    var coverURL: URL? {
        guard let url = URL(string: image), url.scheme == "https", url.host == "coverartarchive.org" else { return nil }
        return url
    }

    var edition: String {
        [date ?? year.map(String.init), country, label, formats.joined(separator: " + ")]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

struct AlbumMatchSearch: Decodable {
    struct Current: Decodable {
        let title: String
        let state: String
        let locked: Bool
        let releaseId: String?

        var link: URL? {
            guard let releaseId, let uuid = UUID(uuidString: releaseId) else { return nil }
            return URL(string: "https://musicbrainz.org/release/\(uuid.uuidString.lowercased())")
        }
    }

    let current: Current
    let candidates: [AlbumMatchCandidate]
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

struct AlbumMatchFlow {
    let itemID: Int64
    let title: String
    let artist: String
    var pending: LibraryMatchPending?
    var search: AlbumMatchSearch?
    var candidate: AlbumMatchCandidate?
    var preview: AlbumMatchPreview?
    var completedID: Int64?
    var error: String?

    var isUpdating: Bool { pending?.action == .matchChoose }
}

@MainActor
struct AlbumMatchSheet: View {
    @ObservedObject var library: MediaLibrary
    let close: @MainActor () -> Void
    let openMetadataSettings: @MainActor () -> Void
    let onApplied: @MainActor (Int64) -> Void

    @State private var title: String
    @State private var artist: String
    @FocusState private var titleFocused: Bool

    init(library: MediaLibrary, flow: AlbumMatchFlow,
         close: @escaping @MainActor () -> Void,
         openMetadataSettings: @escaping @MainActor () -> Void,
         onApplied: @escaping @MainActor (Int64) -> Void) {
        self.library = library
        self.close = close
        self.openMetadataSettings = openMetadataSettings
        self.onApplied = onApplied
        _title = State(initialValue: flow.title)
        _artist = State(initialValue: flow.artist)
    }

    private var flow: AlbumMatchFlow? { library.albumMatching }
    private var canSearch: Bool {
        library.audioMetadataOnline == true && flow?.pending == nil &&
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fix MusicBrainz Match").font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if library.audioMetadataOnline == true || flow?.isUpdating == true {
                if let candidate = flow?.candidate {
                    review(candidate)
                } else {
                    searchControls
                    searchResults
                }
            } else if library.audioMetadataOnline == false {
                Text("Turn on Look Up Metadata Online in Metadata settings to search MusicBrainz.")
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
        .task {
            titleFocused = true
            if flow?.search == nil { search() }
        }
        .onChange(of: library.audioMetadataOnline) { enabled in
            if enabled == true && flow?.search == nil { search() }
        }
        .onChange(of: flow?.completedID) { id in
            if let id { onApplied(id) }
        }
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
                    if let link = current.link { Link("Current Release", destination: link) }
                }
            } else if let title = flow?.title {
                Text(title).font(.headline)
            }
            HStack(spacing: 10) {
                TextField("Album title or MusicBrainz link", text: $title)
                    .focused($titleFocused)
                    .onSubmit { search() }
                TextField("Artist (optional)", text: $artist)
                    .frame(maxWidth: 200)
                    .onSubmit { search() }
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
                Text("No releases found. Try another spelling or leave the artist field blank.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(results.candidates) { candidate in
                    Button {
                        library.previewAlbumMatch(candidate)
                    } label: {
                        HStack(spacing: 12) {
                            releaseSummary(candidate)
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

    private func releaseSummary(_ candidate: AlbumMatchCandidate) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: candidate.coverURL) { phase in
                ZStack {
                    Rectangle().fill(.quaternary)
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note").foregroundStyle(.secondary)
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
                if !candidate.artist.isEmpty { Text(candidate.artist).foregroundStyle(.secondary) }
                let details = [candidate.type?.localizedCapitalized ?? "", candidate.edition]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                if !details.isEmpty {
                    Text(details).font(.callout).foregroundStyle(.secondary)
                }
                if let tracks = candidate.tracks {
                    Text("Release tracks: \(tracks) · Library tracks: \(candidate.localTracks)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func review(_ candidate: AlbumMatchCandidate) -> some View {
        releaseSummary(candidate)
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
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
                .disabled(flow?.isUpdating == true)
            Spacer()
            if library.audioMetadataOnline == true && flow?.candidate != nil {
                Button("Back to Results") { library.leaveAlbumMatchPreview() }
                    .disabled(flow?.isUpdating == true)
                Button("Use This Release") { library.chooseAlbumMatch() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(flow?.preview == nil || flow?.pending != nil)
            }
            if flow?.isUpdating == true {
                ProgressView("Saving match…").controlSize(.small)
            }
        }
    }

    private func search() {
        guard canSearch else { return }
        library.searchAlbumMatches(title: title, artist: artist)
    }
}
