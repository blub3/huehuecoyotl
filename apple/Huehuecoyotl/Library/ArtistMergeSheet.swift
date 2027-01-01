import SwiftUI

struct ArtistMergeCandidate: Decodable, Identifiable {
    let id: Int64
    let name: String
    let albums: Int
    let songs: Int
    let matched: Bool
    let why: String
    let blocked: Bool
}

struct ArtistMergeCandidates: Decodable {
    let likely: [ArtistMergeCandidate]
    let others: [ArtistMergeCandidate]
}

struct ArtistMergePreview: Decodable {
    let keep: ArtistMergeCandidate
    let drop: ArtistMergeCandidate
    let albums: Int
    let songs: Int
    let playlistEntries: Int
    let plays: Int
    let refusal: String?
}

struct ArtistMergeReceipt: Decodable, Equatable {
    let keep: Int64
    let drop: Int64
    let keepName: String
    let dropName: String
    let undoMs: UInt64
}

enum ArtistMergeReply: Decodable {
    case candidates(ArtistMergeCandidates)
    case preview(ArtistMergePreview)
    case merged(ArtistMergeReceipt)
    case undone

    private enum Key: CodingKey { case kind, data }
    private enum Kind: String, Decodable {
        case mergeCandidates, mergePreview, artistMerged, artistMergeUndone
    }

    init(from decoder: Decoder) throws {
        let response = try decoder.container(keyedBy: Key.self)
        switch try response.decode(Kind.self, forKey: .kind) {
        case .mergeCandidates: self = .candidates(try response.decode(ArtistMergeCandidates.self, forKey: .data))
        case .mergePreview: self = .preview(try response.decode(ArtistMergePreview.self, forKey: .data))
        case .artistMerged: self = .merged(try response.decode(ArtistMergeReceipt.self, forKey: .data))
        case .artistMergeUndone: self = .undone
        }
    }
}

struct ArtistMergeFlow {
    let artistID: Int64
    let name: String
    var pending: UInt64?
    var candidates: ArtistMergeCandidates?
    var other: ArtistMergeCandidate?
    var preview: ArtistMergePreview?
    var keepID: Int64?
    var isMerging = false
    var error: String?
}

struct ArtistMergeSheet: View {
    @ObservedObject var library: MediaLibrary
    let artistName: String
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var flow: ArtistMergeFlow? { library.artistMerge }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Merge Artists").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let other = flow?.other {
                review(other)
            } else {
                picker
            }
            if let error = flow?.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Cancel") { library.closeArtistMerge() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(flow?.isMerging == true)
                Spacer()
                if flow?.other != nil {
                    if flow?.isMerging == true {
                        ProgressView("Merging…").controlSize(.small)
                    }
                    Button("Back") {
                        library.leaveArtistMergePreview()
                        searchFocused = true
                    }
                    .disabled(flow?.isMerging == true)
                    Button("Merge Artists") { library.confirmArtistMerge() }
                        .buttonStyle(.borderedProminent)
                        .disabled(flow?.pending != nil || flow?.preview == nil || flow?.preview?.refusal != nil)
                }
            }
        }
        .padding(22)
        .frame(minWidth: 520, idealWidth: 590, minHeight: 400, idealHeight: 480)
        .interactiveDismissDisabled(flow?.isMerging == true)
        .onAppear { searchFocused = true }
        .task(id: query) {
            if !query.isEmpty { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard !Task.isCancelled else { return }
            library.searchArtistMergeCandidates(query)
        }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Find another entry for \(artistName).").foregroundStyle(.secondary)
            TextField("Search artists in your library", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit { library.searchArtistMergeCandidates(query) }
            if let results = flow?.candidates, !results.likely.isEmpty || !results.others.isEmpty {
                List {
                    if !results.likely.isEmpty { candidates("Likely Duplicates", results.likely) }
                    if !results.others.isEmpty { candidates("Other Artists", results.others) }
                }
                .listStyle(.plain)
                .disabled(flow?.pending != nil)
            } else {
                if flow?.pending != nil {
                    ProgressView("Finding artists…")
                } else if flow?.candidates != nil {
                    Text(query.isEmpty ? "Search by name to find another artist." : "No artists found.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private func candidates(_ heading: LocalizedStringKey, _ rows: [ArtistMergeCandidate]) -> some View {
        Section(heading) {
            ForEach(rows) { artist in
                Button {
                    library.previewArtistMerge(with: artist)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(artist.name).font(.headline)
                            artistCounts(artist)
                            if artist.blocked {
                                Text("Different MusicBrainz artist").font(.callout).foregroundStyle(.secondary)
                            } else if artist.why == "same MusicBrainz ID" {
                                Text("Same MusicBrainz artist").font(.callout).foregroundStyle(.secondary)
                            } else if artist.why == "similar name" {
                                Text("Similar name").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func artistCounts(_ artist: ArtistMergeCandidate) -> some View {
        Text("\(artist.albums) albums · \(artist.songs) tracks")
            .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func review(_ other: ArtistMergeCandidate) -> some View {
        if let preview = flow?.preview {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let refusal = preview.refusal {
                        Label(refusal.contains("MusicBrainz")
                              ? "These entries have different MusicBrainz matches. Correct any wrong match before merging."
                              : "These artist entries can’t be merged.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Keep this artist", selection: Binding(
                            get: { flow?.keepID ?? preview.keep.id }, set: library.chooseArtistToKeep
                        )) {
                            ForEach([preview.keep, preview.drop]) { artist in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(artist.name)
                                    artistCounts(artist)
                                    if artist.matched {
                                        Text("MusicBrainz match").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .tag(artist.id)
                            }
                        }
                        .pickerStyle(.radioGroup)
                        .disabled(flow?.isMerging == true)
                        Divider()
                        Text("After Merging").font(.headline)
                        LabeledContent("Albums", value: preview.albums.formatted())
                        LabeledContent("Tracks", value: preview.songs.formatted())
                        LabeledContent("Playlist entries", value: preview.playlistEntries.formatted())
                        LabeledContent("Recorded plays", value: preview.plays.formatted())
                        Text("Your tracks stay on their albums and their files stay intact. The library remembers the merge when you scan again.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 4)
            }
        } else {
            if flow?.pending != nil { ProgressView("Comparing \(artistName) and \(other.name)…") }
            Spacer()
        }
    }
}
