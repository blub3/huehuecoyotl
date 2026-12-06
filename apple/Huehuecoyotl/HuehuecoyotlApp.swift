import AppKit
import SwiftUI
import HuehuecoyotlPlayback
import UniformTypeIdentifiers

@main
@MainActor
struct HuehuecoyotlApp: App {
    @NSApplicationDelegateAdaptor(PlayerAppDelegate.self) private var appDelegate
    @State private var showsFilePicker = false
    @State private var showsURLEntry = false
    @State private var fileError: String?

    var body: some Scene {
        let session = appDelegate.session
        Window("Huehuecoyotl", id: "player") {
            LibraryWindow(
                library: appDelegate.library,
                session: session,
                openFile: { showsFilePicker = true },
                openURL: { showsURLEntry = true }
            )
            .fileImporter(isPresented: $showsFilePicker, allowedContentTypes: [
                .audiovisualContent, UTType(importedAs: "org.matroska.mkv", conformingTo: .movie)
            ]) { result in
                switch result {
                case .success(let url):
                    openFile(url)
                case .failure(let error):
                    fileError = error.localizedDescription
                }
            }
            .sheet(isPresented: $showsURLEntry) {
                OpenURLSheet {
                    appDelegate.library.cancelPendingPlayback()
                    session.open($0)
                }
            }
            .alert("Couldn’t open file", isPresented: Binding(
                get: { fileError != nil },
                set: { if !$0 { fileError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(fileError ?? "")
            }
            .task { await appDelegate.library.run(session: session) }
            .onDisappear { session.close() }
        }
        .defaultSize(width: 920, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open File…") { showsFilePicker = true }
                    .keyboardShortcut("o")
                Button("Open URL…") { showsURLEntry = true }
                    .keyboardShortcut("l")
            }
        }
    }

    private func openFile(_ url: URL) {
        guard let source = MediaSource(fileURL: url) else {
            fileError = String(localized: "Choose an audio or video file.")
            return
        }
        appDelegate.library.cancelPendingPlayback()
        appDelegate.session.open(source)
    }
}

@MainActor
private final class PlayerAppDelegate: NSObject, NSApplicationDelegate {
    let session = MacPlaybackSession()
    let library = MediaLibrary()

    func application(_ application: NSApplication, open urls: [URL]) {
        if let source = urls.lazy.compactMap({ MediaSource(fileURL: $0) }).first {
            library.cancelPendingPlayback()
            session.open(source)
        }
    }
}
