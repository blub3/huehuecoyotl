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

struct MusicMatchingSettings: View {
    @ObservedObject var library: MediaLibrary
    @State private var showsOptions = false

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
