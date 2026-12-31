import AppKit
import SwiftUI
import HuehuecoyotlPlayback
import UniformTypeIdentifiers

@main
@MainActor
struct HuehuecoyotlApp: App {
    @NSApplicationDelegateAdaptor(PlayerAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var showsFilePicker = false
    @State private var showsURLEntry = false
    @State private var fileError: String?
    @State private var settingsSection: LibrarySettingsSection = .sources
    @AppStorage("setupReviewVersion") private var setupReviewVersion = ""
    @State private var showsSetup = false
    @State private var setupIsUpdate = false

    var body: some Scene {
        let session = appDelegate.session
        Window("Huehuecoyotl", id: "player") {
            LibraryWindow(
                library: appDelegate.library,
                session: session,
                openFile: { showsFilePicker = true },
                openURL: { showsURLEntry = true },
                openSettings: {
                    settingsSection = .sources
                    openWindow(id: "settings")
                },
                openMetadataSettings: {
                    settingsSection = .metadata
                    openWindow(id: "settings")
                }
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
                    appDelegate.library.open($0, session: session)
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
            .sheet(isPresented: $showsSetup, onDismiss: {
                setupReviewVersion = SetupReviewVersion.current
            }) {
                SetupWizard(library: appDelegate.library, session: session, isUpdate: setupIsUpdate) {
                    showsSetup = false
                }
            }
            .task {
                let existingCatalog = appDelegate.library.hasExistingCatalog
                appDelegate.library.start(session: session)
                if setupReviewVersion != SetupReviewVersion.current {
                    setupIsUpdate = !setupReviewVersion.isEmpty || existingCatalog
                    showsSetup = true
                }
            }
            .onDisappear { appDelegate.library.stopPlayback(session: session) }
        }
        .defaultSize(width: 920, height: 600)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Huehuecoyotl") { openWindow(id: "about") }
            }
            CommandGroup(replacing: .newItem) {
                Button("Open File…") { showsFilePicker = true }
                    .keyboardShortcut("o")
                Button("Open URL…") { showsURLEntry = true }
                    .keyboardShortcut("l")
            }
            PlaybackSpeedCommands(session: session)
            LibraryCommands()
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { openWindow(id: "settings") }.keyboardShortcut(",")
            }
        }

        Window("Settings", id: "settings") {
            LibrarySettings(library: appDelegate.library, session: session, section: $settingsSection,
                            reviewSetup: {
                setupIsUpdate = true
                openWindow(id: "player")
                showsSetup = true
            })
                .task { appDelegate.library.start(session: session) }
        }
        .defaultSize(width: 780, height: 525)

        Window("About Huehuecoyotl", id: "about") {
            HuehuecoyotlAbout {
#if COYOTL_MAC_APP_STORE
                settingsSection = .providerCredits
#else
                settingsSection = .metadata
#endif
                openWindow(id: "settings")
            }
        }
        .defaultSize(width: 350, height: 330)
        .windowResizability(.contentSize)

        WindowGroup("Artist Artwork", id: "artist-artwork", for: Int64.self) { $artist in
            if let artist {
                ArtistArtworkWindow(library: appDelegate.library, session: session, artistID: artist)
            }
        }
        .defaultSize(width: 820, height: 615)
    }

    private func openFile(_ url: URL) {
        guard let source = MediaSource(fileURL: url) else {
            fileError = String(localized: "Choose an audio or video file.")
            return
        }
        appDelegate.library.open(source, session: appDelegate.session)
    }
}

@MainActor
private final class PlayerAppDelegate: NSObject, NSApplicationDelegate {
    let session = MacPlaybackSession()
    let library = MediaLibrary()

    func application(_ application: NSApplication, open urls: [URL]) {
        if let source = urls.lazy.compactMap({ MediaSource(fileURL: $0) }).first {
            library.open(source, session: session)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        library.stopPlayback(session: session)
        Task {
            await library.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private struct HuehuecoyotlAbout: View {
    let openCredits: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 82, height: 82)
                .accessibilityHidden(true)
            Text("Huehuecoyotl").font(.title2.bold())
            Text("Version \(SetupReviewVersion.current)")
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("Developed by Björn Blankenhagen")
            Link("blub3.com", destination: URL(string: "https://blub3.com")!)
#if !COYOTL_MAC_APP_STORE
            Link(destination: URL(string: "https://github.com/sponsors/blub3")!) {
                Label("Sponsor development", systemImage: "heart")
            }
#endif
            Divider().padding(.vertical, 4)
            Button("Legal & Credits…", action: openCredits)
        }
        .padding(28)
        .frame(minWidth: 350)
    }
}
