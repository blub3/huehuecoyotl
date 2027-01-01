import SwiftUI

struct MusicMatchingStatus: Decodable, Equatable {
    let total: Int
    let matched: Int
    let review: Int
    let none: Int
    let locked: Int
    let artists: Int
    let artistsLocked: Int
    let blocked: String
    let inFlight: Bool
    let run: MusicRematchRun?

    var isBusy: Bool { run?.isActive == true || inFlight }
    var canStart: Bool { blocked.isEmpty && !isBusy && (total > 0 || artists > 0) }
}

struct MusicRematchRun: Decodable, Equatable {
    enum State: String, Decodable { case waiting, running, done, stopped }

    let state: State
    let total: Int
    let done: Int
    let newly: Int
    let changed: Int
    let review: Int
    let notFound: Int

    var isActive: Bool { state == .waiting || state == .running }
}

struct MusicReviewAlbum: Decodable, Identifiable {
    let id: Int64
    let artist: String
    let trackCount: Int
    let revision: Int64
    let search: MusicMatchSearch
}

struct MusicMatchingSettings: View {
    @ObservedObject var library: MediaLibrary
    @State private var showsOptions = false
    @State private var showsReview = false

    var body: some View {
        Section("MusicBrainz Matching") {
            if let status = library.musicMatchingStatus {
                LabeledContent("Music Library", value: "\(status.total) albums, \(status.artists) artists")
                LabeledContent("Album Matches", value: "\(status.matched) matched, \(status.review) to review, \(status.none) unmatched")
                LabeledContent("Manual Album and Artist Matches", value: (status.locked + status.artistsLocked).formatted())
                if let run = status.run {
                    runStatus(run, inFlight: status.inFlight)
                }
                if !status.blocked.isEmpty || library.audioMetadataOnline == false {
                    Text(status.run?.isActive == true
                         ? "Rematching is paused. Turn on Look Up Metadata Online to continue."
                         : "Turn on Look Up Metadata Online to rematch your music library.")
                        .foregroundStyle(.secondary)
                }
                if status.run?.isActive == true {
                    Button("Stop Rematching") { library.stopMusicRematch() }
                        .disabled(library.isChangingMusicRematch)
                } else {
                    Button("Match Music Again…") { showsOptions = true }
                        .disabled(!library.canStartMusicRematch)
                }
            } else if library.musicMatchingError == nil {
                ProgressView("Checking the music library…")
            }
            Button {
                showsReview = true
            } label: {
                if let count = library.musicMatchingStatus?.review, count > 0 {
                    Text("Review Matches (\(count))…")
                } else {
                    Text("Review Matches…")
                }
            }
            .disabled(library.musicMatching != nil || library.matching != nil)
            .accessibilityIdentifier("reviewMusicMatches")
            if library.isChangingMusicRematch {
                ProgressView().controlSize(.small).accessibilityLabel("Updating the rematch")
            }
            if let error = library.musicMatchingError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showsOptions) {
            MusicRematchOptions(library: library)
        }
        .sheet(isPresented: $showsReview) {
            MusicReviewSheet(library: library)
        }
        .task(id: library.musicMatchingStatus?.isBusy == true || library.isChangingMusicRematch) {
            while !Task.isCancelled {
                library.refreshMusicMatching()
                let active = library.musicMatchingStatus?.isBusy == true || library.isChangingMusicRematch
                try? await Task.sleep(nanoseconds: active ? 1_000_000_000 : 5_000_000_000)
            }
        }
        .onChange(of: library.audioMetadataOnline) { _ in library.refreshMusicMatching() }
    }

    @ViewBuilder
    private func runStatus(_ run: MusicRematchRun, inFlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            switch run.state {
            case .waiting:
                Text("Waiting for the current library rematch to finish.")
            case .running:
                ProgressView(value: Double(run.done), total: Double(max(1, run.total))) {
                    Text("Matching \(run.done) of \(run.total)")
                }
            case .done:
                Text(run.total == 0 ? "No items eligible for this selection." : "Finished · \(run.done) of \(run.total) processed")
            case .stopped:
                Text(inFlight ? "Stopping after the current lookup…" : "Stopped · \(run.done) of \(run.total) processed")
            }
            if run.done > 0 {
                Text("\(run.newly) newly matched · \(run.changed) changed · \(run.review) to review · \(run.notFound) no match found")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct MusicReviewSheet: View {
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if let flow = library.musicMatching, flow.reviewRevision != nil {
                MusicMatchSheet(library: library, flow: flow, close: { library.closeMusicMatching() },
                                openMetadataSettings: { dismiss() })
                    .id(flow.itemID)
            } else {
                queue
            }
        }
        .interactiveDismissDisabled(library.musicMatching?.isUpdating == true)
        .onAppear { library.openMusicReview() }
        .onDisappear { library.closeMusicReview() }
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review MusicBrainz Matches").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if library.audioMetadataOnline == false, library.musicReviewAlbums?.isEmpty == false {
                Label("Turn on Look Up Metadata Online in Settings to preview and save a match.",
                      systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
            if let error = library.musicReviewError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                Button("Retry") { library.refreshMusicReview() }
            }
            if let albums = library.musicReviewAlbums {
                if albums.isEmpty {
                    Text("No uncertain MusicBrainz album matches to review.").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    List(albums) { album in albumRow(album) }
                        .listStyle(.plain)
                }
            } else {
                if library.musicReviewError == nil { ProgressView("Loading matches to review…") }
                Spacer()
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(minWidth: 615, idealWidth: 690, minHeight: 450, idealHeight: 550)
    }

    private func albumRow(_ album: MusicReviewAlbum) -> some View {
        Button {
            library.beginMusicReviewMatching(album)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "opticaldisc").font(.title2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(album.search.current.title).font(.headline)
                    if !album.artist.isEmpty { Text(album.artist).foregroundStyle(.secondary) }
                    Text("\(album.trackCount) tracks · \(album.search.candidates.count) suggestions")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(library.audioMetadataOnline != true || library.matching != nil || library.musicMatching != nil)
    }
}

private struct MusicRematchOptions: View {
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var all = false
    @State private var keepManualMatches = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Match Music Again").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Picker("Scope", selection: $all) {
                Text("Unmatched and Uncertain").tag(false)
                Text("All Albums and Artists").tag(true)
            }
            .pickerStyle(.radioGroup)
            Text("MusicBrainz matches albums first, then artists.").foregroundStyle(.secondary)
            Toggle("Keep Manual Matches", isOn: $keepManualMatches)
            if !keepManualMatches {
                Text("A confident match may replace a manual match in this run.").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(keepManualMatches ? "Start Rematching" : "Start Including Manual Matches") {
                    library.startMusicRematch(all: all, includeLocked: !keepManualMatches)
                    dismiss()
                }
                .disabled(!library.canStartMusicRematch)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(minWidth: 420, idealWidth: 480)
    }
}
