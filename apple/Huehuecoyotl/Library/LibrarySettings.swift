import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum LibrarySettingsSection: String, CaseIterable {
    case sources, metadata, storage, playback, renderers
#if COYOTL_MAC_APP_STORE
    case providerCredits
#endif

    var title: LocalizedStringKey {
        switch self {
        case .sources: "Sources"
        case .metadata: "Metadata"
        case .storage: "Storage"
        case .playback: "Playback"
        case .renderers: "Renderers"
#if COYOTL_MAC_APP_STORE
        case .providerCredits: "Legal & Credits"
#endif
        }
    }

    var icon: String {
        switch self {
        case .sources: "folder"
        case .metadata: "tag"
        case .storage: "internaldrive"
        case .playback: "play.circle"
        case .renderers: "rectangle.on.rectangle"
#if COYOTL_MAC_APP_STORE
        case .providerCredits: "info.circle"
#endif
        }
    }
}

struct LibrarySettings: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    @Binding var section: LibrarySettingsSection
    var showsNavigation = true
    var reviewSetup: (() -> Void)? = nil
    @State private var key = ""

    var body: some View {
        if showsNavigation {
            NavigationSplitView {
                List(LibrarySettingsSection.allCases, id: \.self, selection: Binding<LibrarySettingsSection?>(
                    get: { section },
                    set: { if let selected = $0 { section = selected } }
                )) { page in
                    Label(page.title, systemImage: page.icon).tag(page)
                }
                .listStyle(.sidebar)
                .navigationTitle("Settings")
                .navigationSplitViewColumnWidth(min: 140, ideal: 161, max: 190)
                .safeAreaInset(edge: .bottom) {
                    if let reviewSetup {
                        Button(action: reviewSetup) {
                            Label("Review Setup…", systemImage: "checklist")
                        }
                        .buttonStyle(.borderless)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } detail: {
                settingsPage.navigationTitle(section.title)
            }
            .frame(minWidth: 700, minHeight: 450)
        } else {
            settingsPage
        }
    }

    @ViewBuilder private var settingsPage: some View {
        switch section {
        case .sources: SourcesSettings(library: library, session: session)
        case .metadata: metadata
        case .storage: OfflineStorageSettings(library: library)
        case .playback: playback
        case .renderers: renderers
#if COYOTL_MAC_APP_STORE
        case .providerCredits: providerCredits
#endif
        }
    }

    private var renderers: some View {
        Form {
            Section("Video Playback") {
                Picker("Default Renderer", selection: $session.defaultVideoRenderer) {
                    ForEach(VideoRenderer.allCases) { renderer in
                        Text(renderer.title).tag(renderer)
                    }
                }
                Text("Automatic chooses a compatible renderer. A preferred renderer is used when it supports the video. You can override it for one video in Playback Options.")
                    .foregroundStyle(.secondary)
            }
            Section("Available Renderers") {
                LabeledContent("AVPlayer", value: String(localized: "Apple media playback"))
                LabeledContent("libmpv", value: String(localized: "Broad format support and external subtitles"))
            }
        }
        .formStyle(.grouped)
    }

    private var playback: some View {
        Form {
            Section("Music") {
                Picker("Music Output", selection: $session.musicAudioPreferences.deviceUID) {
                    Text("System Default").tag("")
                    if !session.musicAudioPreferences.deviceUID.isEmpty,
                       session.musicOutputDevices[session.musicAudioPreferences.deviceUID] == nil {
                        Text("Unavailable Device").tag(session.musicAudioPreferences.deviceUID)
                    }
                    ForEach(session.musicOutputDevices.keys.sorted(by: compareMusicDevices), id: \.self) { uid in
                        Text(session.musicOutputDevices[uid] ?? "").tag(uid)
                    }
                }
                if let music = session.music, let path = music.signalPath, !music.status.ended {
                    MusicSignalDetails(path: path, preferences: music.audioPreferences)
                }
                Toggle("Bit-perfect Music", isOn: $session.musicAudioPreferences.bitPerfect)
                Text("Requests exclusive access to the system audio output. App volume is fixed at 100%, speed at 1×, and ReplayGain is bypassed.")
                    .foregroundStyle(.secondary)
                Picker("ReplayGain", selection: $session.musicAudioPreferences.replayGain) {
                    ForEach(ReplayGainMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .disabled(session.musicAudioPreferences.bitPerfect)
                Text("Track adjusts each song’s loudness. Album applies the same gain across the album when the files include ReplayGain tags.")
                    .foregroundStyle(.secondary)
            }
            Section("Audiobooks") {
                Picker("Default Speed", selection: $library.audiobookPreferences.defaultSpeed) {
                    ForEach(AudiobookPreferences.speeds, id: \.self) { speed in
                        Text(PlaybackSpeed.title(speed)).tag(speed)
                    }
                }
                Picker("Skip Back", selection: $library.audiobookPreferences.skipBack) {
                    ForEach(AudiobookPreferences.backIntervals, id: \.self) { seconds in
                        Text("\(seconds) s").tag(seconds)
                    }
                }
                Picker("Skip Forward", selection: $library.audiobookPreferences.skipForward) {
                    ForEach(AudiobookPreferences.forwardIntervals, id: \.self) { seconds in
                        Text("\(seconds) s").tag(seconds)
                    }
                }
                Text("Books with a saved speed keep their own setting. Choose Use Default Speed in the audiobook player to reset a book.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func compareMusicDevices(_ first: String, _ second: String) -> Bool {
        let comparison = (session.musicOutputDevices[first] ?? "").localizedStandardCompare(
            session.musicOutputDevices[second] ?? "")
        return comparison == .orderedSame ? first < second : comparison == .orderedAscending
    }

    private var metadata: some View {
        Form {
            Section("Movie and Show Metadata") {
                if library.metadataKeyFromEnvironment {
                    Text("TMDB API key supplied by the environment")
                } else {
                    if library.metadataNeedsKeychainAccess {
                        Button("Use Saved Key…") { library.authorizeMetadataKey() }
                            .disabled(library.isSavingMetadataKey)
                    }
                    CredentialField(String(localized: "TMDB API key"), prompt: library.hasMetadataKey == true ? String(localized: "Enter replacement key") : String(localized: "Enter API key"), text: $key, secure: true)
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
#if COYOTL_MAC_APP_STORE
                if library.hasMetadataKey == false && !library.metadataNeedsKeychainAccess
                    && !library.isSavingMetadataKey && library.metadataMessage == nil {
                    LabeledContent("TMDB", value: String(localized: "No key configured"))
                }
#else
                Link("Get a TMDB API key", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
#endif
            }
            Section("Music and Audiobook Metadata") {
                Toggle("Look Up Metadata Online", isOn: Binding(
                    get: { library.audioMetadataOnline == true },
                    set: { library.setAudioMetadataOnline($0) }
                ))
                .disabled(library.audioMetadataRequest != nil)
#if COYOTL_MAC_APP_STORE
                Text("Music matching uses MusicBrainz. Album covers come from Cover Art Archive. Matched artists can get biographies from Wikipedia and portraits from Wikimedia Commons. Open Library provides book details and covers.")
                    .foregroundStyle(.secondary)
                if library.audioMetadataOnline == false {
                    Text("Online lookups are off. Saved artwork and details remain available.")
                        .foregroundStyle(.secondary)
                } else if library.audioMetadataOnline == true {
                    Text("Lookups send titles, names or media IDs to the relevant provider.")
                        .foregroundStyle(.secondary)
                }
#else
                Text("Uses MusicBrainz for music and Open Library for audiobook titles, authors, descriptions, and covers.")
                    .foregroundStyle(.secondary)
#endif
            }
#if !COYOTL_MAC_APP_STORE
            Section("Artist Pictures and Biographies") {
                Text("TheAudioDB supplies artist pictures and biographies. Fanart.tv supplies artist pictures, backgrounds, and logos. Each provider uses MusicBrainz IDs to find artists.")
                    .foregroundStyle(.secondary)
                if library.audioMetadataOnline == false {
                    Label("Turn on Look Up Metadata Online to fetch artist pictures and biographies.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                if let keys = library.artistMetadataKeys {
                    ForEach(ArtistMetadataProvider.allCases) { provider in
                        ArtistMetadataProviderSettings(library: library, provider: provider, status: keys[provider])
                    }
                } else if let message = library.artistMetadataMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                    Button("Try Again") { library.refreshArtistMetadataKeys() }
                } else {
                    ProgressView("Loading artist metadata settings…")
                }
            }
#endif
            MusicMatchingSettings(library: library)
#if COYOTL_MAC_APP_STORE
            Button("Provider Credits") { section = .providerCredits }
#else
            tmdbCredits
#endif
        }
        .formStyle(.grouped)
    }

#if COYOTL_MAC_APP_STORE
    private var providerCredits: some View {
        Form {
            Section("Metadata and artwork") {
                LabeledContent("MusicBrainz and Wikidata", value: String(localized: "Artist and release identity"))
                LabeledContent("Wikipedia", value: String(localized: "Artist biographies · CC BY-SA"))
                LabeledContent("Wikimedia Commons", value: String(localized: "Artist portraits · file-specific licenses"))
                LabeledContent("Cover Art Archive", value: String(localized: "Album covers · rights vary by image"))
                LabeledContent("Open Library", value: String(localized: "Book details and covers"))
            }
            tmdbCredits
        }
        .formStyle(.grouped)
    }
#endif

    private var tmdbCredits: some View {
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

    private func save() {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        library.updateMetadataKey(key)
        key = ""
    }
}

#if !COYOTL_MAC_APP_STORE
private struct ArtistMetadataProviderSettings: View {
    @ObservedObject var library: MediaLibrary
    let provider: ArtistMetadataProvider
    let status: ArtistMetadataKeys.Status
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            LabeledContent(provider.name) { Text(statusLabel) }
            HStack {
                CredentialField(String(localized: "API key"), prompt: String(localized: "Enter API key"), text: $key, secure: true)
                    .accessibilityLabel("\(provider.name) API key")
                    .onSubmit { save() }
                Button("Save Key") { save() }
                    .disabled(trimmedKey.isEmpty)
                if status == .unavailable {
                    Button("Use Saved Key…") { library.authorizeArtistMetadataKey(provider) }
                } else if status != .none {
                    Button("Remove Key", role: .destructive) {
                        library.setArtistMetadataKey("", provider: provider)
                    }
                }
            }
            .disabled(library.changingArtistMetadataProvider != nil)
            if library.changingArtistMetadataProvider == provider {
                ProgressView().controlSize(.small).accessibilityLabel("Updating \(provider.name) key")
            } else if library.artistMetadataMessageProvider == provider, let message = library.artistMetadataMessage {
                Text(message).foregroundStyle(.secondary)
            }
            switch provider {
            case .theAudioDB:
                Link("TheAudioDB API documentation", destination: URL(string: "https://www.theaudiodb.com/free_music_api")!)
            case .fanartTV:
                Link("Get a Fanart.tv API key", destination: URL(string: "https://fanart.tv/get-an-api-key/")!)
            }
        }
        .padding(.vertical, 3)
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var statusLabel: LocalizedStringKey {
        switch status {
        case .none: "No key configured"
        case .keystore: "Key saved in Keychain"
        case .session: "Key available for this session"
        case .rejected: "Key rejected by provider"
        case .unavailable: "Keychain access required"
        }
    }

    private func save() {
        guard !trimmedKey.isEmpty, library.changingArtistMetadataProvider == nil else { return }
        library.setArtistMetadataKey(trimmedKey, provider: provider)
        key = ""
    }
}

#endif

private struct OfflineStorageSettings: View {
    @ObservedObject var library: MediaLibrary
    @State private var showsFolderPicker = false
    @State private var confirmsClearing = false
    @State private var pickerError: String?

    var body: some View {
        Form {
            Section("Download Location") {
                if let storage = library.offlineStorage {
                    if storage.isDefault {
                        Text("Default Folder")
                    }
                    Text(storage.path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if library.offlineStorageNeedsAccess {
                        Text("Select this folder again to restore access.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView("Loading storage…")
                }
                HStack {
                    Button("Choose Folder…") { showsFolderPicker = true }
                    Button("Use Default") {
                        pickerError = nil
                        library.setOfflineStorageFolder(nil)
                    }
                    .disabled(library.offlineStorage?.isDefault != false)
                }
                .disabled(library.isChangingOfflineStorage || library.offlineStorage == nil)
                Text("Changing the folder applies to new downloads. Existing copies stay where they are.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Saved Copies") {
                if let storage = library.offlineStorage {
                    LabeledContent("Space Used", value: size(storage.usedBytes))
                }
                Button("Clear Offline Copies…", role: .destructive) { confirmsClearing = true }
                    .disabled(!library.canClearOfflineStorage)
            }
            if library.isChangingOfflineStorage {
                ProgressView("Updating storage…")
            } else if let error = pickerError ?? library.offlineStorageError {
                Label(error, systemImage: "exclamationmark.triangle")
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $showsFolderPicker, allowedContentTypes: [.folder]) { result in
            pickerError = nil
            switch result {
            case .success(let folder): library.setOfflineStorageFolder(folder)
            case .failure(let error): pickerError = error.localizedDescription
            }
        }
        .confirmationDialog("Clear All Offline Copies?", isPresented: $confirmsClearing, titleVisibility: .visible) {
            Button("Clear Offline Copies", role: .destructive) {
                pickerError = nil
                library.clearOfflineStorage()
            }
        } message: {
            Text("This removes saved copies from all download locations (\(size(library.offlineStorage?.usedBytes ?? 0))). Your original media stays in place.")
        }
    }

    private func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}


struct SetupReviewVersion {
    static func identity(version: String, build: String) -> String {
        "\(version) (\(build))"
    }

    static var current: String {
        let info = Bundle.main.infoDictionary
        return identity(version: info?["CFBundleShortVersionString"] as? String ?? "",
                        build: info?["CFBundleVersion"] as? String ?? "")
    }
}

struct SetupWizard: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let isUpdate: Bool
    let finish: () -> Void
    @State private var step: Step = .sources

    private enum Step: Int, CaseIterable {
        case sources, metadata, storage, ready
        var title: LocalizedStringKey {
            switch self {
            case .sources: "Sources"
            case .metadata: "Metadata"
            case .storage: "Storage"
            case .ready: "Ready"
            }
        }
        var section: LibrarySettingsSection? {
            switch self {
            case .sources: .sources
            case .metadata: .metadata
            case .storage: .storage
            case .ready: nil
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(isUpdate ? "Review Setup" : "Get Started").font(.headline)
                    ForEach(Step.allCases, id: \.self) { page in
                        Button { step = page } label: {
                            HStack {
                                Image(systemName: page.rawValue < step.rawValue
                                      ? "checkmark.circle.fill" : "\(page.rawValue + 1).circle")
                                Text(page.title)
                                Spacer()
                            }
                            .padding(8)
                            .background(page == step ? Color.accentColor.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(page == step ? .isSelected : [])
                    }
                    Spacer()
                }
                .padding(16)
                .frame(width: 162)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(.bar)
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(heading).font(.title2.bold())
                        Text(explanation).foregroundStyle(.secondary)
                    }
                    .padding(20)
                    if let section = step.section {
                        LibrarySettings(library: library, session: session, section: .constant(section),
                                        showsNavigation: false)
                            .id(step)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            LabeledContent("Sources", value: String(localized: "\(library.sources.count) folders"))
                            LabeledContent("Movie and Show Metadata",
                                           value: library.hasMetadataKey == true ? String(localized: "Configured") : String(localized: "Optional"))
                            LabeledContent("Storage", value: library.offlineStorageNeedsAccess
                                           ? String(localized: "Needs attention") : String(localized: "Ready"))
                            Text("You can change these choices later in Settings.").foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(20)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Divider()
            HStack {
                Button("Later", action: finish).buttonStyle(.borderless)
                Spacer()
                Button("Back") {
                    if let previous = Step(rawValue: step.rawValue - 1) { step = previous }
                }
                .disabled(step == .sources)
                Button(step == .ready ? "Open Library" : "Continue") {
                    if let next = Step(rawValue: step.rawValue + 1) { step = next }
                    else { finish() }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(minWidth: 690, idealWidth: 770, minHeight: 470, idealHeight: 540)
    }

    private var heading: LocalizedStringKey {
        switch step {
        case .sources: isUpdate ? "Review your sources" : "Where is your media?"
        case .metadata: "Make your library richer"
        case .storage: "Choose offline storage"
        case .ready: isUpdate ? "Your setup is reviewed" : "Your library is ready"
        }
    }

    private var explanation: LocalizedStringKey {
        switch step {
        case .sources: isUpdate ? "Your saved sources are retained. Update sign-in only when needed." : "Choose folders on this Mac or connect to a network share."
        case .metadata: "Choose online metadata and configure optional credentials for this edition."
        case .storage: "Review where downloaded media is stored and how much space is available."
        case .ready: "Your existing preferences are kept."
        }
    }
}
