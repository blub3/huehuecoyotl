import SwiftUI
import UniformTypeIdentifiers

enum MusicTagScope: String, CaseIterable, Encodable {
    case track, album, artist

    var title: LocalizedStringKey {
        switch self {
        case .track: "This Track"
        case .album: "This Album"
        case .artist: "Artist’s Albums"
        }
    }
}

enum MusicTagField: String, CaseIterable {
    case title, artist, albumArtist, album, year, genre, disc

    var title: LocalizedStringKey {
        switch self {
        case .title: "Title"
        case .artist: "Artist"
        case .albumArtist: "Album Artist"
        case .album: "Album"
        case .year: "Year or Date"
        case .genre: "Genre"
        case .disc: "Disc"
        }
    }
}

struct MusicTagScopes: Decodable {
    let track: Int64?
    let trackTitle: String
    let album: Int64?
    let albumTitle: String
    let artist: Int64?
    let artistName: String

    subscript(scope: MusicTagScope) -> Int64? {
        switch scope {
        case .track: track
        case .album: album
        case .artist: artist
        }
    }

    func name(for scope: MusicTagScope) -> String {
        switch scope {
        case .track: trackTitle
        case .album: albumTitle
        case .artist: artistName
        }
    }
}

struct MusicTagValues: Decodable {
    struct Field: Decodable {
        let value: String
        let several: Bool
        let sample: [String]
        let allowed: Bool
    }

    let files: Int
    let unreadable: Int
    let fields: [String: Field]
    let canonical: [String: String]?
}

struct MusicTagTarget: Codable {
    let fileId: Int64
    let file: String
    let size: Int64
    let mtime: Int64
}

struct MusicTagPreview: Decodable {
    struct Change: Decodable {
        let file: String
        let field: String
        let before: String
        let after: String
    }

    struct Source: Decodable, Hashable, Identifiable {
        let id: Int64
        let name: String
        let root: String
    }

    let willChange: Int
    let same: Int
    let readOnly: Int
    let offline: Int
    let inArchive: Int
    let omittedRows: Int
    let rows: [Change]
    let targets: [MusicTagTarget]
    let localSources: [Source]
}

struct MusicTagResult: Decodable {
    struct Issue: Decodable {
        let file: String
        let reason: String?
    }

    let updated: Int
    let same: Int
    let failed: [Issue]
    let readOnly: [Issue]
    let offline: [Issue]
}

enum MusicTagReply: Decodable {
    case plan(MusicTagScopes)
    case values(MusicTagValues)
    case preview(MusicTagPreview)
    case result(MusicTagResult)

    private enum CodingKeys: String, CodingKey { case kind, data }
    private enum Kind: String, Decodable { case tagPlan, tagValues, tagPreview, tagResult }
    private struct Plan: Decodable { let scopes: MusicTagScopes }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .tagPlan: self = .plan(try container.decode(Plan.self, forKey: .data).scopes)
        case .tagValues: self = .values(try container.decode(MusicTagValues.self, forKey: .data))
        case .tagPreview: self = .preview(try container.decode(MusicTagPreview.self, forKey: .data))
        case .tagResult: self = .result(try container.decode(MusicTagResult.self, forKey: .data))
        }
    }
}

struct MusicTagRequest: Encodable {
    enum Action: String, Encodable { case plan, values, preview, write }

    let action: Action
    var item: Int64?
    var scope: MusicTagScope?
    var scopeId: Int64?
    var changes: [String: String]?
    var writeIds: Bool?
    var targets: [MusicTagTarget]?
    var writableSources: [Int64]?
}

@MainActor
final class MusicTagEditor: ObservableObject {
    @Published private(set) var scopes: MusicTagScopes?
    @Published private(set) var scope: MusicTagScope = .track
    @Published private(set) var values: MusicTagValues?
    @Published private(set) var preview: MusicTagPreview?
    @Published private(set) var result: MusicTagResult?
    @Published private(set) var pending: MusicTagRequest.Action?
    @Published private(set) var problem: String?
    @Published var changes: [String: String] = [:]
    @Published var writeIds = false
    @Published private var grants: [MusicTagPreview.Source: SecurityScopedGrant] = [:]
    private var requestID: UInt64?
    private var confirmedEdit: MusicTagRequest?
    private var writeWaiters: [CheckedContinuation<Void, Never>] = []
    private let submit: (MusicTagRequest) -> UInt64?

    init(submit: @escaping (MusicTagRequest) -> UInt64?) {
        self.submit = submit
    }

    var isWriting: Bool { pending == .write }
    var canPreview: Bool {
        pending == nil && values != nil && (!enteredChanges.isEmpty || writeIds)
    }
    var sourcesNeedingAccess: [MusicTagPreview.Source] {
        preview?.localSources.filter { grants[$0] == nil } ?? []
    }

    private var enteredChanges: [String: String] {
        changes.compactMapValues { text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    func open(_ itemID: Int64) {
        send(MusicTagRequest(action: .plan, item: itemID))
    }

    func select(_ scope: MusicTagScope) {
        guard pending == nil, let scopeID = scopes?[scope] else { return }
        self.scope = scope
        values = nil
        changes = [:]
        writeIds = false
        grants = [:]
        send(MusicTagRequest(action: .values, scope: scope, scopeId: scopeID))
    }

    func fillFromMusicBrainz() {
        guard let values, let canonical = values.canonical else { return }
        changes.merge(canonical.filter { key, value in
            values.fields[key]?.allowed == true && !value.isEmpty
        }) { _, proposed in proposed }
    }

    func review() {
        guard canPreview, let scopeID = scopes?[scope] else { return }
        let request = MusicTagRequest(action: .preview, scope: scope, scopeId: scopeID,
                                      changes: enteredChanges, writeIds: writeIds)
        confirmedEdit = request
        send(request)
    }

    func back() {
        guard pending == nil else { return }
        preview = nil
        confirmedEdit = nil
        problem = nil
    }

    func grantAccess(to source: MusicTagPreview.Source, folder: URL) {
        guard pending == nil, preview?.localSources.contains(source) == true else { return }
        do {
            let grant = try SecurityScopedGrant(url: folder, requiresScope: false)
            let expected = URL(fileURLWithPath: source.root, isDirectory: true)
            guard grant.url.standardizedFileURL.resolvingSymlinksInPath().path ==
                    expected.standardizedFileURL.resolvingSymlinksInPath().path else {
                problem = String(localized: "Choose the original source folder shown in the preview.")
                return
            }
            grants[source] = grant
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    func reportPickerError(_ error: Error) {
        problem = error.localizedDescription
    }

    func save() {
        guard pending == nil, let preview, let edit = confirmedEdit,
              !preview.targets.isEmpty, sourcesNeedingAccess.isEmpty else { return }
        send(MusicTagRequest(action: .write, scope: edit.scope, scopeId: edit.scopeId,
                             changes: edit.changes, writeIds: edit.writeIds, targets: preview.targets,
                             writableSources: preview.localSources.map(\.id)))
    }

    func receive(_ reply: MusicTagReply, id: UInt64) {
        guard requestID == id else { return }
        finishRequest()
        switch reply {
        case .plan(let scopes):
            self.scopes = scopes
            if let first = MusicTagScope.allCases.first(where: { scopes[$0] != nil }) {
                select(first)
            } else {
                problem = String(localized: "There are no editable music tags for this item.")
            }
        case .values(let values):
            self.values = values
        case .preview(let preview):
            self.preview = preview
        case .result(let result):
            self.result = result
            grants = [:]
        }
    }

    @discardableResult
    func fail(id: UInt64?, message: String?) -> Bool {
        guard let requestID, id == nil || id == requestID else { return false }
        let writing = isWriting
        finishRequest()
        if writing { back() }
        problem = message ?? String(localized: "The music tags could not be updated.")
        return true
    }

    func waitForWrite() async {
        guard isWriting else { return }
        await withCheckedContinuation { writeWaiters.append($0) }
    }

    private func send(_ request: MusicTagRequest) {
        problem = nil
        requestID = submit(request)
        if requestID != nil {
            pending = request.action
        } else {
            problem = String(localized: "The music library is unavailable.")
        }
    }

    private func finishRequest() {
        requestID = nil
        pending = nil
        for waiter in writeWaiters { waiter.resume() }
        writeWaiters.removeAll()
    }
}

@MainActor
struct MusicTagEditorSheet: View {
    @ObservedObject var editor: MusicTagEditor
    let close: @MainActor () -> Void
    @State private var showsFolderPicker = false
    @State private var selectedSource: MusicTagPreview.Source?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(heading).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Form {
                if let result = editor.result {
                    resultFields(result)
                } else if let preview = editor.preview {
                    previewFields(preview)
                } else {
                    editFields
                }
            }
            .formStyle(.grouped)
            if let problem = editor.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
            HStack {
                if editor.result == nil {
                    Button("Cancel") { close() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(editor.isWriting)
                }
                Spacer()
                if editor.isWriting {
                    ProgressView("Saving tags…").controlSize(.small)
                } else if editor.result != nil {
                    Button("Done") { close() }.keyboardShortcut(.defaultAction)
                } else if let preview = editor.preview {
                    Button("Back") { editor.back() }
                    Button("Save Tags") { editor.save() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(preview.targets.isEmpty || !editor.sourcesNeedingAccess.isEmpty)
                } else {
                    Button("Review Changes") { editor.review() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!editor.canPreview)
                }
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
        .interactiveDismissDisabled(editor.isWriting)
        .fileImporter(isPresented: $showsFolderPicker, allowedContentTypes: [.folder]) { result in
            defer { selectedSource = nil }
            guard let source = selectedSource else { return }
            switch result {
            case .success(let folder): editor.grantAccess(to: source, folder: folder)
            case .failure(let error): editor.reportPickerError(error)
            }
        }
    }

    private var heading: LocalizedStringKey {
        if editor.result != nil { return "Tag Edit Results" }
        if editor.preview != nil { return "Review Tag Changes" }
        return "Edit Music Tags"
    }

    @ViewBuilder
    private var editFields: some View {
        if let scopes = editor.scopes {
            Section("Scope") {
                Picker("Edit", selection: Binding(get: { editor.scope }, set: { editor.select($0) })) {
                    ForEach(MusicTagScope.allCases.filter { scopes[$0] != nil }, id: \.self) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .disabled(editor.pending != nil)
                if !scopes.name(for: editor.scope).isEmpty {
                    Text(scopes.name(for: editor.scope)).foregroundStyle(.secondary)
                }
            }
        }
        if let values = editor.values {
            Section {
                ForEach(MusicTagField.allCases, id: \.self) { field in
                    if let info = values.fields[field.rawValue], info.allowed {
                        TextField(text: Binding(
                            get: { editor.changes[field.rawValue] ?? info.value },
                            set: { editor.changes[field.rawValue] = $0 }
                        ), prompt: info.several ? Text("Multiple values") : nil) {
                            Text(field.title)
                        }
                        .help(info.several ? info.sample.joined(separator: ", ") : "")
                    }
                }
                if values.canonical != nil {
                    Button("Fill from MusicBrainz") { editor.fillFromMusicBrainz() }
                    Toggle("Write MusicBrainz IDs, ISRCs, and Barcode", isOn: $editor.writeIds)
                }
            } header: {
                Text("Tags")
            } footer: {
                Text("Edits apply to \(values.files) files in this scope. Empty fields keep their current values.")
                if values.unreadable > 0 { Text("Unreadable files: \(values.unreadable)") }
            }
            .disabled(editor.pending != nil)
        }
        if editor.pending != nil { ProgressView(editor.pending == .preview ? "Preparing preview…" : "Reading tags…") }
    }

    @ViewBuilder
    private func previewFields(_ preview: MusicTagPreview) -> some View {
        Section {
            LabeledContent("Files to Update", value: preview.willChange.formatted())
            skipped("Already Up to Date", count: preview.same)
            skipped("Read-only", count: preview.readOnly)
            skipped("Offline or Unreadable", count: preview.offline)
            skipped("Inside Archives", count: preview.inArchive)
        }
        if !editor.sourcesNeedingAccess.isEmpty {
            Section("Folder Write Access") {
                ForEach(editor.sourcesNeedingAccess) { source in
                    LabeledContent {
                        Button("Choose Folder…") {
                            selectedSource = source
                            showsFolderPicker = true
                        }
                    } label: {
                        Text(source.name.isEmpty ? source.root : source.name)
                        Text(source.root).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
        if !preview.rows.isEmpty {
            Section("Changes") {
                ForEach(Array(preview.rows.enumerated()), id: \.offset) { _, change in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(change.file).font(.caption).foregroundStyle(.secondary)
                        if let field = MusicTagField(rawValue: change.field) {
                            Text(field.title).bold()
                        }
                        if !change.before.isEmpty {
                            Text(change.before).foregroundStyle(.secondary).strikethrough()
                                .accessibilityLabel("Before: \(change.before)")
                        }
                        Text(change.after).accessibilityLabel("After: \(change.after)")
                    }
                    .textSelection(.enabled)
                }
                if preview.omittedRows > 0 {
                    Text("Additional changes: \(preview.omittedRows)").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func resultFields(_ result: MusicTagResult) -> some View {
        Section {
            LabeledContent("Files Updated", value: result.updated.formatted())
            skipped("Already Up to Date", count: result.same)
        }
        issueSection("Read-only", issues: result.readOnly)
        issueSection("Offline", issues: result.offline)
        issueSection("Failed", issues: result.failed)
    }

    @ViewBuilder
    private func skipped(_ title: LocalizedStringKey, count: Int) -> some View {
        if count > 0 { LabeledContent(title, value: count.formatted()) }
    }

    @ViewBuilder
    private func issueSection(_ title: LocalizedStringKey, issues: [MusicTagResult.Issue]) -> some View {
        if !issues.isEmpty {
            Section(title) {
                ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                    VStack(alignment: .leading) {
                        Text(issue.file)
                        switch issue.reason {
                        case "changed": Text("The file changed after it was scanned or previewed. Rescan the folder and try again.")
                        case "gone": Text("The file is missing.")
                        case "archive": Text("The file is inside a read-only archive.")
                        case let reason?: Text(reason)
                        case nil: EmptyView()
                        }
                    }
                }
            }
        }
    }
}
