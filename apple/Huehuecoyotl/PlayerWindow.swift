@preconcurrency import AVFoundation
import AVKit
import HuehuecoyotlPlayback
import SwiftUI
import UniformTypeIdentifiers

struct PlayerWindow: View {
    @ObservedObject var session: MacPlaybackSession
    @ObservedObject var library: MediaLibrary
    let visible: Bool
    let openFile: () -> Void
    let openURL: () -> Void
    let showQueue: () -> Void
    let close: () -> Void
    @State private var showsSubtitlePicker = false
    @State private var subtitleTarget: UUID?
    @State private var subtitleImportError: String?

    private static let subtitleTypes = ["srt", "ass", "ssa", "vtt", "sub", "idx", "sup"].compactMap {
        UTType(filenameExtension: $0, conformingTo: .data)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let track = library.nowPlayingMusic {
                HStack(spacing: 14) {
                    LibraryArtwork(path: track.poster, symbol: "music.note", width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.title2.bold())
                        let credit = [track.artists, track.album].filter { !$0.isEmpty }.joined(separator: " · ")
                        if !credit.isEmpty { Text(credit).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                .padding()
                Divider()
            }
            playback
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle(visible ? (session.source?.title ?? "Huehuecoyotl") : "")
        .toolbar {
            if visible, session.source != nil {
                Button(action: openFile) {
                    Label("Open File…", systemImage: "folder")
                }
                Button(action: openURL) {
                    Label("Open URL…", systemImage: "link")
                }
                if session.canAttachSubtitleToNativeVideo {
                    Button {
                        openSubtitle()
                    } label: {
                        Label("Add Subtitle File…", systemImage: "captions.bubble")
                    }
                }
                if library.nowPlayingMusic != nil {
                    MusicQueueModeControls(library: library, session: session)
                    Button {
                        library.playNextMusic(session: session)
                    } label: {
                        Label("Next Track", systemImage: "forward.end.fill")
                    }
                    .disabled(!library.canPlayNextMusic)
                    Button(action: showQueue) {
                        Label("Music Queue", systemImage: "music.note.list")
                    }
                } else if library.nowPlayingBook == nil {
                    if library.canPlayNext {
                        Button {
                            library.playNext(session: session)
                        } label: {
                            Label("Play Next", systemImage: "forward.end.fill")
                        }
                    }
                    Button {
                        showQueue()
                    } label: {
                        Label("Playback Queue", systemImage: "list.bullet")
                    }
                }
                Button(action: close) {
                    Label("Close Media", systemImage: "eject")
                }
            }
        }
        .fileImporter(isPresented: $showsSubtitlePicker, allowedContentTypes: Self.subtitleTypes) { result in
            guard subtitleTarget == session.mediaID else { return }
            switch result {
            case .success(let url): session.addSubtitle(url)
            case .failure(let error): subtitleImportError = error.localizedDescription
            }
        }
        .alert("Couldn’t open the subtitle file", isPresented: Binding(
            get: { subtitleImportError != nil },
            set: { if !$0 { subtitleImportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(subtitleImportError ?? "")
        }
    }

    @ViewBuilder
    private var playback: some View {
        if let book = library.nowPlayingBook {
            AudiobookPlayer(library: library, session: session, book: book).id(book.bookId)
        } else if let music = session.music {
            if let message = music.status.failure {
                playbackError(title: music.source?.title ?? String(localized: "Music"), message: message)
            } else {
                CatalogMusicControls(playback: music, session: session) {
                    if music.status.ended { library.resumeMusicQueue(session: session) }
                    else { session.togglePlayback() }
                }
            }
        } else if let mkv = session.mkv {
            MKVPlayer(playback: mkv, openSubtitle: { openSubtitle() },
                      changeSpeed: { session.changePlaybackSpeed($0) }).id(mkv.id)
        } else {
            switch session.native.state {
            case .idle:
                if library.isPreparingPlayback {
                    ProgressView("Opening media…")
                } else {
                    welcome
                }
            case .loading, .ready:
                NativePlayback(player: session.native.player, ready: session.native.state.isReady,
                               speeds: PlaybackSpeed.choices(current: session.playbackSpeed,
                                                             in: session.native.state.isReady
                                                                ? session.playbackSpeedRange : PlaybackSpeed.range))
                    .overlay {
                        if case .loading = session.native.state {
                            ProgressView("Opening media…")
                                .padding()
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                                .allowsHitTesting(false)
                        }
                    }
            case .failed(let source, let message):
                playbackError(title: source.title, message: message)
            }
        }
    }

    private func openSubtitle() {
        subtitleTarget = session.mediaID
        showsSubtitlePicker = true
    }

    private var welcome: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 108, height: 108)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Huehuecoyotl")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Play a video, an audio file, or an HTTPS stream.")
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("Open File…", action: openFile)
                    .buttonStyle(.borderedProminent)
                Button("Open URL…", action: openURL)
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(32)
    }

    private func playbackError(title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Couldn’t play \(title)")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
        .frame(maxWidth: 420)
        .padding(28)
    }
}

private struct NativePlayback: View {
    let player: AVPlayer
    let ready: Bool
    let speeds: [Double]
    @State private var chapters: [PlaybackChapter] = []

    var body: some View {
        let item = ready ? player.currentItem : nil
        VStack(spacing: 0) {
            NativePlayerView(player: player, speeds: speeds)
            if ready, !chapters.isEmpty {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let position = player.currentTime().seconds
                    ChapterControls(chapters: chapters, current: PlaybackChapter.current(in: chapters, at: position),
                                    position: position) { chapter in
                        player.seek(to: CMTime(seconds: chapter.start, preferredTimescale: 1_000),
                                    toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                }
                .padding(8)
            }
        }
        .task(id: item.map(ObjectIdentifier.init)) {
            chapters = []
            guard let item else { return }
            let loaded = await PlaybackChapter.load(from: item.asset)
            guard !Task.isCancelled, player.currentItem === item else { return }
            chapters = loaded
        }
    }
}

extension PlaybackChapter {
    static func load(from asset: AVAsset) async -> [Self] {
        var groups = (try? await asset.loadChapterMetadataGroups(
            bestMatchingPreferredLanguages: Locale.preferredLanguages + ["und"]
        )) ?? []
        if groups.isEmpty, let locale = (try? await asset.load(.availableChapterLocales))?.first {
            groups = (try? await asset.loadChapterMetadataGroups(
                withTitleLocale: locale, containingItemsWithCommonKeys: []
            )) ?? []
        }
        var chapters: [Self] = []
        for (index, group) in groups.enumerated() {
            guard !Task.isCancelled else { return [] }
            let start = group.timeRange.start.seconds
            guard start.isFinite, start >= 0 else { continue }
            let titleItem = group.items.first { $0.commonKey == .commonKeyTitle }
            let title = try? await titleItem?.load(.stringValue)
            chapters.append(Self(id: index, title: title ?? "", start: start))
        }
        return chapters.sorted { $0.start < $1.start }
    }
}

private extension PlaybackSession.State {
    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

private struct NativePlayerView: NSViewRepresentable {
    let player: AVPlayer
    let speeds: [Double]

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        configureSpeeds(on: view)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
        configureSpeeds(on: view)
    }

    @MainActor
    private func configureSpeeds(on view: AVPlayerView) {
        guard view.speeds.map(\.rate) != speeds.map(Float.init) else { return }
        view.speeds = speeds.map { AVPlaybackSpeed(rate: Float($0), localizedName: PlaybackSpeed.title($0)) }
    }
}
