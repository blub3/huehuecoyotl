import SwiftUI

struct VideoMatchSheet: View {
    @ObservedObject var library: MediaLibrary
    let item: LibraryItem
    let onApplied: @MainActor (Int64) -> Void

    @State private var query: String
    @State private var year: String
    @State private var kind: VideoMatchKind
    @State private var files: [FileSelection] = []
    @FocusState private var queryFocused: Bool

    private struct FileSelection: Identifiable {
        let file: VideoMatchPreview.File
        var included: Bool
        var season: String
        var episode: String

        var id: Int64 { file.fileId }

        init(_ file: VideoMatchPreview.File) {
            self.file = file
            included = file.fixed || file.on
            season = file.season.map(String.init) ?? ""
            episode = file.episode.map(String.init) ?? ""
        }

        var choice: LibraryMatchChoice.File {
            LibraryMatchChoice.File(fileId: id, season: Int(season), episode: Int(episode))
        }
    }

    init(library: MediaLibrary, item: LibraryItem, onApplied: @escaping @MainActor (Int64) -> Void) {
        self.library = library
        self.item = item
        self.onApplied = onApplied
        _query = State(initialValue: item.title)
        _year = State(initialValue: item.year.map(String.init) ?? "")
        _kind = State(initialValue: item.kind == .show ? .show : .movie)
    }

    private var flow: VideoMatchFlow? { library.matching }
    private var yearText: String { year.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var yearValid: Bool { yearText.isEmpty || Int(yearText).map { (1...9999).contains($0) } == true }
    private var canSearch: Bool {
        library.hasMetadataKey == true && flow?.pending == nil && yearValid
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fix Match").font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if let candidate = flow?.candidate {
                review(candidate)
            } else {
                currentMatch
                if library.hasMetadataKey == true {
                    searchControls
                    searchResults
                } else if library.hasMetadataKey == false {
                    Text("Add a TMDB API key in Huehuecoyotl → Settings to search for matches.")
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ProgressView("Checking TMDB settings…")
                    Spacer()
                }
            }
            if let error = flow?.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
            Divider()
            footer
        }
        .padding(22)
        .frame(minWidth: 570, idealWidth: 630, minHeight: 420, idealHeight: 530)
        .interactiveDismissDisabled(flow?.isUpdating == true)
        .onAppear { queryFocused = true }
        .onChange(of: flow?.preview) { preview in files = preview?.files.map(FileSelection.init) ?? [] }
        .onChange(of: flow?.completedID) { id in
            if let id { onApplied(id) }
        }
    }

    private var currentMatch: some View {
        VStack(alignment: .leading, spacing: 3) {
            let current = flow?.search?.current
            let title = current?.title ?? item.title
            if let currentYear = current?.year ?? item.year {
                Text("Current library entry · \(title) (\(String(currentYear)))")
            } else {
                Text("Current library entry · \(title)")
            }
            if let current, current.state == "matched" {
                Text(current.locked ? "Chosen manually" : "Matched automatically")
                    .font(.callout)
            }
            if let message = flow?.message {
                Text(message).font(.callout)
            }
        }
        .foregroundStyle(.secondary)
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Match type", selection: $kind) {
                    ForEach(VideoMatchKind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                TextField("Title, TMDB link, or IMDb ID", text: $query)
                    .focused($queryFocused)
                    .onSubmit { search() }
                TextField("Year", text: $year)
                    .frame(width: 64)
                    .onSubmit { search() }
                Button("Search") { search() }
                    .disabled(!canSearch)
            }
            if !yearValid {
                Text("Enter a year from 1 to 9999, or leave it blank.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(flow?.isUpdating == true)
    }

    @ViewBuilder
    private var searchResults: some View {
        if flow?.pending?.action == .matchSearch {
            ProgressView("Searching TMDB…")
            Spacer()
        } else if flow?.pending?.action == .matchAgain {
            ProgressView("Matching again…")
            Spacer()
        } else if let results = flow?.search {
            if results.candidates.isEmpty {
                Text("No matches found. Try another title or clear the year.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(results.candidates, id: \.key) { candidate in
                    Button {
                        library.previewMatch(candidate)
                    } label: {
                        candidateRow(candidate)
                    }
                    .buttonStyle(.plain)
                    .disabled(candidate.current || flow?.pending != nil)
                }
                .listStyle(.plain)
            }
        } else {
            Spacer()
        }
    }

    private func candidateRow(_ candidate: VideoMatchCandidate) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: candidate.posterURL) { phase in
                ZStack {
                    Rectangle().fill(.quaternary)
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: candidate.kind.symbol).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 42, height: 63)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(candidate.title).font(.headline)
                let year = candidate.year.map { " · \($0)" } ?? ""
                Text(candidate.kind.title + year).foregroundStyle(.secondary)
                if !candidate.overview.isEmpty {
                    Text(candidate.overview).lineLimit(2)
                }
            }
            Spacer()
            if candidate.current {
                Label("Current Match", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }

    private func review(_ candidate: VideoMatchCandidate) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                candidateRow(candidate)
                if let preview = flow?.preview {
                    Text(explanation(for: preview.change))
                    if let merge = preview.merge {
                        Label("This selection combines the entry with “\(merge)” in your library.",
                              systemImage: "arrow.triangle.merge")
                    }
                    if let missing = preview.missing, !missing.isEmpty {
                        Label("These episodes are missing from the selected TMDB listing. Their files stay in your library.",
                              systemImage: "exclamationmark.triangle")
                        Text(missing.joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                    if preview.change != .none {
                        fileList(preview.change)
                    }
                } else if flow?.pending?.action == .matchPreview {
                    ProgressView("Checking the match…")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(flow?.isUpdating == true)
    }

    private func fileList(_ change: VideoMatchPreview.Change) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach($files) { $file in
                HStack(spacing: 8) {
                    Toggle(isOn: $file.included) {
                        Text(file.file.name).lineLimit(1).truncationMode(.middle)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(file.file.fixed)
                    Spacer()
                    if change == .toShow {
                        TextField("Season", text: $file.season)
                            .accessibilityLabel("Season for \(file.file.name)")
                            .frame(width: 58)
                            .disabled(!file.included)
                        TextField("Episode", text: $file.episode)
                            .accessibilityLabel("Episode for \(file.file.name)")
                            .frame(width: 58)
                            .disabled(!file.included)
                    }
                }
            }
            if change == .toShow, files.contains(where: { needsNumbers($0) }) {
                Text("Enter a season and episode number for every included file.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        HStack {
            if flow?.candidate != nil {
                Button("Back") { library.leaveMatchPreview() }
                    .disabled(flow?.isUpdating == true)
                Spacer()
                if flow?.pending?.action == .matchChoose {
                    ProgressView().controlSize(.small)
                }
                Button("Apply Match") {
                    library.chooseMatch(files: files.filter(\.included).map(\.choice))
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canApply)
            } else {
                Button("Cancel") { library.closeMatching() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(flow?.isUpdating == true)
                Spacer()
                if library.hasMetadataKey == true {
                    Button("Match Automatically Again") { library.matchAutomaticallyAgain() }
                        .disabled(flow?.pending != nil)
                }
            }
        }
    }

    private var canApply: Bool {
        guard let preview = flow?.preview, flow?.pending == nil, library.hasMetadataKey == true else { return false }
        if preview.change == .none { return true }
        let included = files.filter(\.included)
        return !included.isEmpty && (preview.change == .toMovie || !included.contains(where: { needsNumbers($0) }))
    }

    private func needsNumbers(_ file: FileSelection) -> Bool {
        guard file.included else { return false }
        let choice = file.choice
        return choice.season.map { (1...99).contains($0) } != true
            || choice.episode.map { (1...999).contains($0) } != true
    }

    private func search() {
        guard canSearch else { return }
        library.searchMatches(text: query, year: Int(yearText), kind: kind)
    }

    private func explanation(for change: VideoMatchPreview.Change) -> String {
        switch change {
        case .toShow: return String(localized: "The included files will become episodes of the selected show.")
        case .toMovie: return String(localized: "The included files will become versions of the selected movie.")
        case .none:
            return item.kind == .show
                ? String(localized: "Apply the new TMDB details and match episodes by season and episode number. Watch history stays with the episodes.")
                : String(localized: "Apply the new TMDB details and keep the movie’s files, versions, and watch history.")
        }
    }
}
