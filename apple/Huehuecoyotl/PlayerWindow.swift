@preconcurrency import AVFoundation
import AVKit
import CoreAudio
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
            UnifiedVideoPlayback(session: session, presentation: videoPresentation, openSubtitle: openSubtitle,
                                 nextEpisode: nextEpisode) {
                MKVVideo(playback: mkv, reservesSubtitleSpace: mkv.status.ready &&
                         (!videoPresentation.isActive || videoPresentation.showsControls)).id(mkv.id)
            }
            .alert("Couldn’t load subtitles", isPresented: Binding(
                get: { mkv.subtitleError != nil },
                set: { if !$0 { mkv.dismissSubtitleError() } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(mkv.subtitleError ?? "")
            }
        } else {
            switch session.native.state {
            case .idle:
                if library.isPreparingPlayback {
                    ProgressView("Opening media…")
                } else {
                    welcome
                }
            case .loading, .ready:
                let isVideo = session.canAttachSubtitleToNativeVideo
                Group {
                    if session.isOpeningVideo || isVideo {
                        UnifiedVideoPlayback(session: session, presentation: videoPresentation,
                                             openSubtitle: openSubtitle, nextEpisode: nextEpisode) {
                            NativePlayerView(player: session.native.player,
                                             speeds: PlaybackSpeed.choices(current: session.playbackSpeed,
                                                                           in: session.playbackSpeedRange),
                                             showsNativeControls: false)
                        }
                    } else {
                        NativeAudioPlayback(player: session.native.player, ready: session.native.state.isReady,
                                            speeds: PlaybackSpeed.choices(current: session.playbackSpeed,
                                                                          in: session.playbackSpeedRange))
                    }
                }
                .overlay {
                    if !session.isOpeningVideo, case .loading = session.native.state {
                        ProgressView("Opening media…")
                            .padding()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .allowsHitTesting(false)
                    }
                }
            case .failed(let source, let message):
                if session.isOpeningVideo {
                    UnifiedVideoPlayback(session: session, presentation: videoPresentation, openSubtitle: openSubtitle,
                                         nextEpisode: nextEpisode) { Color.black }
                } else {
                    playbackError(title: source.title, message: message)
                }
            }
        }
    }

    private var nextEpisode: (() -> Void)? {
        guard library.followingEpisode != nil, !library.isPreparingPlayback else { return nil }
        return { library.playFollowingEpisode(session: session) }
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

/// Shared video controls. The renderer remains attached through fullscreen and transport updates.
struct UnifiedVideoPlayback<Video: View>: View {
    @ObservedObject var session: MacPlaybackSession
    @ObservedObject var presentation: VideoFullscreenPresentation
    var showsVideoControls = true
    let openSubtitle: () -> Void
    let nextEpisode: (() -> Void)?
    @ViewBuilder let video: () -> Video
    @State private var showsOutput = false
    @State private var seekPosition: Double?
    @State private var audioGroup: AVMediaSelectionGroup?
    @State private var subtitleGroup: AVMediaSelectionGroup?
    @State private var nativeChapters: [PlaybackChapter] = []
    @FocusState private var focusWithinPanel: Bool

    private var ready: Bool {
        if let mkv = session.mkv { return mkv.status.ready }
        if case .ready = session.native.state { return true }
        return false
    }

    private var nativeItem: AVPlayerItem? {
        session.mkv == nil && ready && showsVideoControls ? session.native.player.currentItem : nil
    }

    var body: some View {
        video()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .overlay {
                if showsVideoControls, let failure = session.playbackFailure {
                    VStack(spacing: 8) {
                        Text("Couldn’t play this media").font(.headline)
                        Text(failure).multilineTextAlignment(.center)
                        Button("Retry") { session.retryVideo() }
                    }
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding(18)
                } else if showsVideoControls && !ready {
                    ProgressView("Opening media…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if showsVideoControls && (ready || presentation.isActive) &&
                    (!presentation.isActive || presentation.showsControls) {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        controls
                    }
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
                    .accessibilityIdentifier("unified-video-controls")
                }
            }
            .onChange(of: showsOutput) { presentation.holdControls($0 || focusWithinPanel) }
            .onChange(of: focusWithinPanel) { presentation.holdControls($0 || showsOutput) }
            .onDisappear { presentation.holdControls(false) }
            .onChange(of: session.mediaID) { _ in seekPosition = nil }
            .task(id: nativeItem.map(ObjectIdentifier.init)) {
                audioGroup = nil
                subtitleGroup = nil
                nativeChapters = []
                guard let item = nativeItem else { return }
                let audio = try? await item.asset.loadMediaSelectionGroup(for: .audible)
                let subtitle = try? await item.asset.loadMediaSelectionGroup(for: .legible)
                let chapters = await PlaybackChapter.load(from: item.asset)
                guard !Task.isCancelled, nativeItem === item else { return }
                audioGroup = audio
                subtitleGroup = subtitle
                nativeChapters = chapters
                let preferences = session.videoTrackPreferences
                restoreTrack(preferences.audioLang, in: audio, item: item)
                if preferences.subOff, let subtitle, subtitle.allowsEmptySelection {
                    item.select(nil, in: subtitle)
                } else {
                    restoreTrack(preferences.subLang, in: subtitle, item: item)
                }
            }
    }

    private func restoreTrack(_ language: String, in group: AVMediaSelectionGroup?, item: AVPlayerItem) {
        guard !language.isEmpty, let group,
              let option = group.options.first(where: { languageCode($0) == language }) else { return }
        item.select(option, in: group)
    }

    private func languageCode(_ option: AVMediaSelectionOption) -> String {
        option.extendedLanguageTag ?? option.locale?.languageCode ?? ""
    }

    private var controls: some View {
        let duration = Double(session.durationMs ?? 0) / 1_000
        let actualPosition = Double(session.positionMs ?? 0) / 1_000
        let position = min(seekPosition ?? actualPosition, duration)
        let chapters = session.mkv?.chapters ?? nativeChapters
        let chapter = PlaybackChapter.current(in: chapters, at: actualPosition)
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button { shift(-10) } label: {
                    Label("Back 10 Seconds", systemImage: "gobackward.10").labelStyle(.iconOnly)
                }
                .disabled(duration <= 0)
                Button { session.togglePlayback() } label: {
                    Label(session.isPlaying ? "Pause" : "Play", systemImage: session.isPlaying ? "pause.fill" : "play.fill")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("video-play-pause")
                .focusable()
                .focused($focusWithinPanel)
                .disabled(!ready)
                Button { shift(10) } label: {
                    Label("Forward 10 Seconds", systemImage: "goforward.10").labelStyle(.iconOnly)
                }
                .disabled(duration <= 0)
                Spacer(minLength: 4)
                trackMenu(subtitle: false)
                trackMenu(subtitle: true)
                Button { showsOutput.toggle() } label: {
                    Label("Audio Output and Volume", systemImage: "speaker.wave.2").labelStyle(.iconOnly)
                }
                .help("Audio Output and Volume")
                .popover(isPresented: $showsOutput, arrowEdge: .top) { outputPopover }
                optionsMenu(chapters: chapters, position: actualPosition)
                VideoFullscreenButton(presentation: presentation)
            }
            HStack(spacing: 8) {
                Text(time(position)).monospacedDigit()
                Slider(value: Binding(get: { position }, set: { value in
                    if seekPosition == nil { seek(value) }
                    else { seekPosition = value }
                }), in: 0...max(1, duration), onEditingChanged: { editing in
                    if editing { seekPosition = position }
                    else if let seekPosition { seek(seekPosition); self.seekPosition = nil }
                })
                .accessibilityLabel("Playback position")
                .accessibilityIdentifier("video-seek")
                .disabled(duration <= 0)
                .overlay(alignment: .bottom) {
                    Canvas { context, size in
                        guard duration > 0 else { return }
                        for mark in chapters where mark.start > 0 && mark.start < duration {
                            let x = size.width * mark.start / duration
                            context.fill(Path(CGRect(x: x, y: 0, width: 2, height: 3)),
                                         with: .color(mark.id == chapter ? .accentColor : .secondary))
                        }
                    }
                    .frame(height: 3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                Text(time(duration)).monospacedDigit()
            }
            .font(.caption)
            if let notice = session.videoRendererNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("video-renderer-status")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.13))
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
    }

    private func seek(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int64.max) / 1_000 else { return }
        session.seek(to: UInt64(seconds * 1_000))
    }

    private func shift(_ seconds: Double) {
        let current = Double(session.positionMs ?? 0) / 1_000
        let duration = Double(session.durationMs ?? 0) / 1_000
        seek(min(duration, max(0, current + seconds)))
    }

    private func time(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3_600 ? .hourMinuteSecond : .minuteSecond))
    }

    @ViewBuilder
    private func trackMenu(subtitle: Bool) -> some View {
        let title: LocalizedStringKey = subtitle ? "Subtitles" : "Audio Tracks"
        Menu {
            if let mkv = session.mkv {
                let options = mkv.tracks.filter { $0.isSubtitle == subtitle }
                if subtitle {
                    checked("Off", selected: !options.contains(where: \.isSelected)) { mkv.selectSubtitle(0) }
                }
                if options.isEmpty { Text(subtitle ? "No embedded subtitles" : "No audio tracks available") }
                ForEach(options, id: \.trackID) { track in
                    let label = trackLabel(track, options: options)
                    checked(label, selected: track.isSelected) {
                        if subtitle { mkv.selectSubtitle(track.trackID) } else { mkv.selectAudio(track.trackID) }
                    }
                }
            } else if let item = nativeItem, let group = subtitle ? subtitleGroup : audioGroup {
                let selected = item.currentMediaSelection.selectedMediaOption(in: group)
                if subtitle && group.allowsEmptySelection {
                    checked("Off", selected: selected == nil) {
                        guard item === nativeItem else { return }
                        item.select(nil, in: group)
                        session.rememberVideoTrack(language: "", subtitle: true, off: true)
                    }
                }
                ForEach(Array(group.options.enumerated()), id: \.offset) { _, option in
                    checked(nativeLabel(option), selected: selected == option) {
                        guard item === nativeItem else { return }
                        item.select(option, in: group)
                        session.rememberVideoTrack(language: languageCode(option), subtitle: subtitle)
                    }
                }
            } else {
                Text(subtitle ? "No embedded subtitles" : "No alternate audio tracks")
            }

            if subtitle {
                Divider()
                Button("Add Subtitle File…", action: openSubtitle)
                    .disabled(!ready || session.mkv?.isAddingSubtitle == true)
            }
        } label: {
            Label(title, systemImage: subtitle ? "captions.bubble" : "waveform").labelStyle(.iconOnly)
        }
        .help(title)
        .menuIndicator(.hidden)
    }

    private func checked(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func nativeLabel(_ option: AVMediaSelectionOption) -> String {
        var labels = [option.displayName]
        if option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) { labels.append(String(localized: "Forced")) }
        if option.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility)
            || option.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility) {
            labels.append("SDH")
        }
        return labels.joined(separator: " · ")
    }

    private func trackLabel(_ track: CoyotlMediaTrack, options: [CoyotlMediaTrack]) -> String {
        func parts(_ track: CoyotlMediaTrack) -> [String] {
            var labels: [String] = []
            if !track.language.isEmpty, track.language != "und" {
                labels.append(Locale.current.localizedString(forLanguageCode: track.language) ?? track.language)
            }
            if !track.title.isEmpty, track.title.caseInsensitiveCompare(track.language) != .orderedSame,
               !labels.contains(track.title) {
                labels.append(track.title)
            }
            if labels.isEmpty { labels.append(String(localized: "Track \(track.trackID)")) }
            if !track.codec.isEmpty { labels.append(track.codec.uppercased()) }
            if track.channels > 0 { labels.append(String(localized: "\(track.channels) ch")) }
            if track.isExternal { labels.append(String(localized: "External")) }
            if track.isForced { labels.append(String(localized: "Forced")) }
            if track.isSubtitle && track.isHearingImpaired { labels.append("SDH") }
            return labels
        }
        var label = parts(track)
        if options.filter({ parts($0) == label }).count > 1 {
            label.append(String(localized: "Track \(track.trackID)"))
        }
        return label.joined(separator: " · ")
    }

    private func optionsMenu(chapters: [PlaybackChapter], position: Double) -> some View {
        Menu {
            Menu("Playback Speed") {
                ForEach(PlaybackSpeed.choices(current: session.playbackSpeed, in: session.playbackSpeedRange), id: \.self) { speed in
                    checked(PlaybackSpeed.title(speed), selected: speed == session.playbackSpeed) {
                        session.changePlaybackSpeed(speed)
                    }
                }
            }
            .disabled(!session.canChangePlaybackSpeed)
            if !chapters.isEmpty {
                ChapterControls(chapters: chapters, current: PlaybackChapter.current(in: chapters, at: position),
                                position: position) { chapter in
                    if let mkv = session.mkv { mkv.view?.jump(toChapter: chapter.id) }
                    else { seek(chapter.start) }
                }
            }
            if let nextEpisode { Button("Next Episode", action: nextEpisode) }
            Divider()
            Menu("Renderer…") {
                checked(String(localized: "Use Default · \(session.defaultVideoRenderer.title)"),
                        selected: session.videoOverride == .automatic) { session.selectVideoRenderer(.automatic) }
                    .disabled(!ready || session.videoRendererChanging)
                Divider()
                ForEach([VideoRenderer.avPlayer, .libmpv]) { renderer in
                    let active = renderer == session.videoRenderer
                    let reason = session.rendererUnavailable(renderer)
                    checked(active ? String(localized: "\(renderer.title) · Active") : renderer.title,
                            selected: session.videoOverride == renderer) {
                        session.selectVideoRenderer(renderer)
                    }
                    .disabled(!ready || reason != nil || session.videoRendererChanging)
                    if let reason { Text(reason).foregroundStyle(.secondary) }
                }
            }
        } label: {
            Label("Playback Options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .help("Playback Options")
        .menuIndicator(.hidden)
    }

    private var outputPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Audio Output").font(.headline)
            HStack {
                Button { session.toggleVideoMute() } label: {
                    Label(session.videoMuted ? "Unmute" : "Mute", systemImage: session.videoMuted ? "speaker.slash" : "speaker.wave.2")
                        .labelStyle(.iconOnly)
                }
                Slider(value: Binding(get: { session.videoVolume }, set: { session.setVideoVolume($0) }), in: 0...100) {
                    Text("App Volume")
                }
                .disabled(nativeItem != nil && session.native.player.isExternalPlaybackActive)
            }
            Divider()
            Picker("Local Output", selection: Binding(
                get: { session.videoOutputUID ?? "" },
                set: { session.selectVideoOutput($0.isEmpty ? nil : $0) }
            )) {
                Text("Follow System").tag("")
                ForEach(localOutputUIDs, id: \.self) { uid in
                    Text(session.musicOutputDevices[uid] ?? uid).tag(uid)
                }
            }
            if let notice = session.videoOutputNotice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            if nativeItem != nil {
                HStack {
                    Text("AirPlay").foregroundStyle(.secondary)
                    Spacer()
                    NativeAirPlayPicker(player: session.native.player).frame(width: 30, height: 24)
                }
            } else {
                Text("AirPlay for this renderer uses the macOS system output where available.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Open macOS Sound Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.sound") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .padding(13)
        .frame(width: 304, alignment: .leading)
    }

    private var localOutputUIDs: [String] {
        session.musicOutputDevices.keys.filter {
            session.musicOutputTransports[$0] != kAudioDeviceTransportTypeAirPlay
        }.sorted {
            let comparison = (session.musicOutputDevices[$0] ?? "").localizedStandardCompare(session.musicOutputDevices[$1] ?? "")
            return comparison == .orderedSame ? $0 < $1 : comparison == .orderedAscending
        }
    }
}

private struct NativeAudioPlayback: View {
    let player: AVPlayer
    let ready: Bool
    let speeds: [Double]
    @State private var chapters: [PlaybackChapter] = []

    var body: some View {
        let item = ready ? player.currentItem : nil
        VStack(spacing: 0) {
            NativePlayerView(player: player, speeds: speeds, showsNativeControls: true)
            if ready { auxiliaryControls }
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
            Spacer(minLength: 0)
            NativeAirPlayPicker(player: player)
                .frame(width: 30, height: 24)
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
    let showsNativeControls: Bool

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = showsNativeControls ? .floating : .none
        view.showsFullScreenToggleButton = false
        configureSpeeds(on: view)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
        let style: AVPlayerViewControlsStyle = showsNativeControls ? .floating : .none
        if view.controlsStyle != style { view.controlsStyle = style }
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
    private var controlsHeld = false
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
                if event.keyCode == 53, self.menuDepth == 0, !self.controlsHeld, self.window?.attachedSheet == nil {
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

    func holdControls(_ held: Bool) {
        guard controlsHeld != held else { return }
        controlsHeld = held
        activity()
    }

    private func activity() {
        guard isActive else { return }
        reveal()
        guard !entering, !exiting, menuDepth == 0, !controlsHeld else { return }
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
