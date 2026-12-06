import AppKit
import SwiftUI

struct LibrarySettings: View {
    @ObservedObject var library: MediaLibrary
    @State private var key = ""

    var body: some View {
        Form {
            Section("Movie and Show Metadata") {
                if library.metadataKeyFromEnvironment {
                    Text("TMDB API key supplied by the environment")
                } else {
                    SecureField(library.hasMetadataKey == true ? "Replace TMDB API key" : "TMDB API key", text: $key)
                        .onSubmit { save() }
                    Button("Save Key") { save() }
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || library.isSavingMetadataKey)
                    if library.hasMetadataKey == true {
                        Button("Remove Key", role: .destructive) { library.updateMetadataKey(nil) }
                            .disabled(library.isSavingMetadataKey)
                    }
                }
                if library.isSavingMetadataKey {
                    ProgressView("Checking key…")
                } else if let message = library.metadataMessage {
                    Text(message)
                } else if library.hasMetadataKey == true {
                    Label("TMDB connected", systemImage: "checkmark.circle")
                }
                Link("Get a TMDB API key", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
            }
            Section("Credits") {
                if let url = Bundle.main.url(forResource: "tmdb-blue-short", withExtension: "png"),
                   let logo = NSImage(contentsOf: url) {
                    Image(nsImage: logo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 115)
                        .accessibilityLabel("TMDB logo")
                }
                if let noticeURL = Bundle.main.url(forResource: "NOTICE", withExtension: nil),
                   let notices = try? String(contentsOf: noticeURL, encoding: .utf8),
                   let credit = notices.components(separatedBy: "\n\n")
                    .first(where: { $0.hasPrefix("This product uses the TMDB API") }) {
                    Text(credit.replacingOccurrences(of: "\n", with: " "))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
    }

    private func save() {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        library.updateMetadataKey(key)
        key = ""
    }
}
