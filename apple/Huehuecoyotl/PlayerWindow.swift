@preconcurrency import AVFoundation
import AVKit
import HuehuecoyotlPlayback
import SwiftUI
import UniformTypeIdentifiers

struct PlayerWindow: View {
    @ObservedObject var session: MacPlaybackSession
    @ObservedObject var library: MediaLibrary
    let visible: Bool
    let subtitleRequest: UUID
    let openFile: () -> Void
    let openURL: () -> Void
    @ObservedObject var videoPresentation: VideoFullscreenPresentation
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
        .background { VideoFullscreenWindowAttachment(presentation: videoPresentation) }
        .ignoresSafeArea(videoPresentation.isActive ? .container : [])
        .navigationTitle(visible ? (session.source?.title ?? "Huehuecoyotl") : "")
        .onChange(of: subtitleRequest) { _ in
            if visible, session.canAttachSubtitleToNativeVideo { openSubtitle() }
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
                      changeSpeed: { session.changePlaybackSpeed($0) },
                      presentation: videoPresentation).id(mkv.id)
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
                               isVideo: session.canAttachSubtitleToNativeVideo, presentation: videoPresentation,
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
    let isVideo: Bool
    @ObservedObject var presentation: VideoFullscreenPresentation
    let speeds: [Double]
    @State private var chapters: [PlaybackChapter] = []

    var body: some View {
        let item = ready ? player.currentItem : nil
        VStack(spacing: 0) {
            NativePlayerView(player: player, speeds: speeds)
                .overlay(alignment: .topTrailing) {
                    if ready, presentation.isActive, presentation.showsControls {
                        auxiliaryControls
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            .padding(12)
                    }
                }
            if ready, !presentation.isActive { auxiliaryControls }
        }
        .background(Color.black)
        .task(id: item.map(ObjectIdentifier.init)) {
            chapters = []
            guard let item else { return }
            let loaded = await PlaybackChapter.load(from: item.asset)
            guard !Task.isCancelled, player.currentItem === item else { return }
            chapters = loaded
        }
    }

    private var auxiliaryControls: some View {
        HStack {
            if !chapters.isEmpty {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let position = player.currentTime().seconds
                    ChapterControls(chapters: chapters, current: PlaybackChapter.current(in: chapters, at: position),
                                    position: position) { chapter in
                        player.seek(to: CMTime(seconds: chapter.start, preferredTimescale: 1_000),
                                    toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                }
            }
            if !presentation.isActive { Spacer(minLength: 0) }
            NativeAirPlayPicker(player: player)
                .frame(width: 30, height: 24)
            if isVideo || presentation.isActive { VideoFullscreenButton(presentation: presentation) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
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
        view.showsFullScreenToggleButton = false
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


struct NativeAirPlayPicker: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.player = player
        view.toolTip = String(localized: "Choose an AirPlay output for this player")
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

struct VideoFullscreenButton: View {
    @ObservedObject var presentation: VideoFullscreenPresentation

    var body: some View {
        let title: LocalizedStringKey = presentation.isActive ? "Exit Full Screen" : "Enter Full Screen"
        Button {
            if presentation.isActive { presentation.exit() }
            else { presentation.enter() }
        } label: {
            Label(title, systemImage: presentation.isActive
                  ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .labelStyle(.iconOnly)
        }
        .help(presentation.isActive ? "Exit Full Screen" : "Enter Full Screen")
        .accessibilityIdentifier("video-fullscreen")
    }
}

// Fullscreen changes the presentation of the current window. The SwiftUI player
// and its native renderer remain in the same hierarchy for the entire transition.
@MainActor
final class VideoFullscreenPresentation: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var showsControls = true

    private weak var window: NSWindow?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var idleTask: Task<Void, Never>?
    private var previousMouseEvents = false
    private var ownsFullscreen = false
    private var entering = false
    private var exitAfterEnter = false
    private var exiting = false
    private var menuDepth = 0
    private var cursorHidden = false

    func attach(to window: NSWindow?) {
        guard self.window !== window else { return }
        restore()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        self.window = window
        guard let window else { return }
        observe(NSWindow.didEnterFullScreenNotification, object: window) { presentation in
            presentation.entering = false
            if presentation.exitAfterEnter { presentation.exit() }
            else { presentation.activity() }
        }
        observe(NSWindow.didExitFullScreenNotification, object: window) { $0.restore() }
        observe(NSWindow.didBecomeKeyNotification, object: window) { $0.activity() }
        observe(NSWindow.didResignKeyNotification, object: window) { $0.reveal() }
        observe(NSWindow.willCloseNotification, object: window) { $0.attach(to: nil) }
        // AppKit reports fullscreen transition failure through the window delegate,
        // so also inspect the resulting window state after the transition.
        observe(NSMenu.didBeginTrackingNotification, object: nil) { presentation in
            guard presentation.isActive, presentation.window?.isKeyWindow == true else { return }
            presentation.menuDepth += 1
            presentation.reveal()
        }
        observe(NSMenu.didEndTrackingNotification, object: nil) { presentation in
            presentation.menuDepth = max(0, presentation.menuDepth - 1)
            presentation.activity()
        }
    }

    func enter() {
        guard let window, !isActive else { return }
        isActive = true
        previousMouseEvents = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        ownsFullscreen = !window.styleMask.contains(.fullScreen)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .scrollWheel, .keyDown
        ]) { [weak self] event in
            guard let self, event.window === self.window, self.isActive else { return event }
            if event.type == .keyDown {
                self.reveal()
                if event.keyCode == 53, self.menuDepth == 0, self.window?.attachedSheet == nil {
                    self.exit()
                    return nil
                }
            } else {
                self.activity()
            }
            return event
        }
        if ownsFullscreen {
            entering = true
            window.toggleFullScreen(nil)
            Task { @MainActor [weak self, weak window] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let self, let window, self.window === window, self.entering else { return }
                if window.styleMask.contains(.fullScreen) {
                    self.entering = false
                    if self.exitAfterEnter { self.exit() } else { self.activity() }
                } else {
                    self.restore()
                }
            }
        } else {
            activity()
        }
    }

    func exit() {
        guard isActive, !exiting else { return }
        if entering {
            exitAfterEnter = true
            return
        }
        reveal()
        if ownsFullscreen, let window, window.styleMask.contains(.fullScreen) {
            exiting = true
            window.toggleFullScreen(nil)
        } else {
            restore()
        }
    }

    private func activity() {
        guard isActive else { return }
        reveal()
        guard !entering, !exiting, menuDepth == 0 else { return }
        idleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            guard let self, let window = self.window, window.isKeyWindow,
                  window.attachedSheet == nil, !NSWorkspace.shared.isVoiceOverEnabled else { return }
            self.showsControls = false
            if window.contentView?.frame.contains(window.mouseLocationOutsideOfEventStream) == true {
                NSCursor.hide()
                self.cursorHidden = true
            }
        }
    }

    private func reveal() {
        idleTask?.cancel()
        idleTask = nil
        showsControls = true
        if cursorHidden { NSCursor.unhide(); cursorHidden = false }
    }

    private func restore() {
        reveal()
        if isActive { window?.acceptsMouseMovedEvents = previousMouseEvents }
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        ownsFullscreen = false
        entering = false
        exitAfterEnter = false
        exiting = false
        menuDepth = 0
        isActive = false
    }

    private func observe(_ name: Notification.Name, object: AnyObject?,
                         action: @escaping @MainActor (VideoFullscreenPresentation) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) {
            [weak self] _ in
            Task { @MainActor [weak self] in
                if let self { action(self) }
            }
        })
    }
}

struct VideoFullscreenWindowAttachment: NSViewRepresentable {
    let presentation: VideoFullscreenPresentation

    func makeNSView(context: Context) -> Attachment {
        let view = Attachment()
        view.presentation = presentation
        return view
    }

    func updateNSView(_ view: Attachment, context: Context) {}

    static func dismantleNSView(_ view: Attachment, coordinator: ()) {
        view.presentation?.attach(to: nil)
    }

    final class Attachment: NSView {
        weak var presentation: VideoFullscreenPresentation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.presentation?.attach(to: self.window)
            }
        }
    }
}
