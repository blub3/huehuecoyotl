import SwiftUI

enum ArtistNameChoice: String, Codable {
    case musicBrainz = "auto"
    case files
    case custom = "own"
}

struct ArtistNames: Decodable {
    let shown: String
    let files: String
    let musicbrainz: String
    let choice: ArtistNameChoice
    let own: String

    var hasMusicBrainzName: Bool { !musicbrainz.isEmpty }

    var initialChoice: ArtistNameChoice {
        choice == .musicBrainz && !hasMusicBrainzName ? .files : choice
    }
}

struct ArtistNameEdit: Identifiable {
    let id: Int64
    let names: ArtistNames
    var pending: UInt64?
    var error: String?
}

@MainActor
struct ArtistNameSheet: View {
    @ObservedObject var library: MediaLibrary
    let edit: ArtistNameEdit
    @State private var choice: ArtistNameChoice
    @State private var customName: String
    @FocusState private var customNameFocused: Bool

    init(library: MediaLibrary, edit: ArtistNameEdit) {
        self.library = library
        self.edit = edit
        _choice = State(initialValue: edit.names.initialChoice)
        _customName = State(initialValue: edit.names.own.isEmpty ? edit.names.shown : edit.names.own)
    }

    private var isSaving: Bool { library.artistNameEdit?.pending != nil }
    private var canSave: Bool {
        !isSaving && (choice != .custom || !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Artist Name").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                Picker("Display name", selection: $choice) {
                    if edit.names.hasMusicBrainzName {
                        nameOption("MusicBrainz", name: edit.names.musicbrainz).tag(ArtistNameChoice.musicBrainz)
                    }
                    nameOption("Name from Files", name: edit.names.files).tag(ArtistNameChoice.files)
                    Text("Custom Name").tag(ArtistNameChoice.custom)
                }
                .pickerStyle(.radioGroup)
                if choice == .custom {
                    TextField("Custom artist name", text: $customName)
                        .textFieldStyle(.roundedBorder)
                        .focused($customNameFocused)
                        .onSubmit { save() }
                }
                if !edit.names.hasMusicBrainzName {
                    Text("The MusicBrainz name becomes available when a match supplies one.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .disabled(isSaving)
            if let error = library.artistNameEdit?.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Cancel") { library.closeArtistNameEditor() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Spacer()
                if isSaving { ProgressView("Saving…").controlSize(.small) }
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(22)
        .frame(minWidth: 410, idealWidth: 475)
        .interactiveDismissDisabled(isSaving)
        .onAppear { customNameFocused = choice == .custom }
        .onChange(of: choice) { customNameFocused = $0 == .custom }
    }

    private func nameOption(_ label: LocalizedStringKey, name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
            Text(verbatim: name).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func save() {
        guard canSave else { return }
        library.saveArtistName(choice, customName: customName)
    }
}
