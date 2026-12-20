import HuehuecoyotlPlayback
import SwiftUI

struct PlaybackTracks {
    var subtitles: [PlaybackSubtitle] = []
    var audioLanguages: [String] = []
    var subtitleLanguages: [String] = []
    var preferences = TrackPreferences()

    var needsLibmpv: Bool {
        !subtitles.isEmpty || !audioLanguages.isEmpty || !subtitleLanguages.isEmpty || preferences.subOff
    }
}

@MainActor
final class MKVPlayback: ObservableObject {
    struct Status: Equatable {
        var ready = false
        var paused = false
        var ended = false
        var position = 0.0
        var duration = 0.0
        var volume = 100.0
        var error: String?
    }

    let source: MediaSource
    let startAt: UInt64
    private let options: PlaybackTracks
    private let lifetime: AnyObject?
    private let startsPaused: Bool
    private let savePreferences: (TrackPreferences) -> Void
    private var preferences: TrackPreferences
    private var initialSubtitle: URL?
    let id = UUID()
    weak var view: CoyotlMKVView?
    @Published private(set) var status = Status()
    @Published private(set) var speed: Double
    @Published private(set) var tracks: [CoyotlMediaTrack] = []
    @Published private(set) var chapters: [PlaybackChapter] = []
    @Published private(set) var currentChapter: Int?
    @Published private(set) var isAddingSubtitle = false
    @Published private(set) var subtitleError: String?

    init(source: MediaSource, startAt: UInt64, options: PlaybackTracks, lifetime: AnyObject?,
         startsPaused: Bool, initialSubtitle: URL?, speed: Double,
         savePreferences: @escaping (TrackPreferences) -> Void) {
        self.source = source
        self.startAt = startAt
        self.options = options
        self.lifetime = lifetime
        self.startsPaused = startsPaused
        self.initialSubtitle = initialSubtitle
        self.speed = speed
        self.savePreferences = savePreferences
        preferences = options.preferences
    }

    func makeView() -> CoyotlMKVView {
        let subtitles = options.subtitles.map {
            CoyotlSubtitleFile(path: $0.path, language: $0.language, forced: $0.forced)
        }
        let view = CoyotlMKVView(url: source.url, startAtMilliseconds: startAt,
                                subtitles: subtitles, lifetime: lifetime) { [weak self] ready, paused, ended, position, duration, volume, error in
            guard let self else { return }
            let status = Status(ready: ready, paused: paused, ended: ended, position: position,
                                duration: duration, volume: volume, error: error)
            if self.status != status {
                self.status = status
            }
            if ready, let url = initialSubtitle {
                initialSubtitle = nil
                addSubtitle(url)
            }
        }
        view.audioLanguages = options.audioLanguages
        view.subtitleLanguages = options.subtitleLanguages
        view.subtitlesOff = preferences.subOff
        view.startsPaused = startsPaused
        view.initialSpeed = speed
        view.tracksChanged = { [weak self] tracks in self?.tracks = tracks }
        view.chaptersChanged = { [weak self] entries in
            let chapters = entries.map { PlaybackChapter(id: $0.index, title: $0.title, start: $0.start) }
            if let self, self.chapters != chapters {
                self.chapters = chapters
            }
        }
        view.chapterChanged = { [weak self] index in self?.currentChapter = index >= 0 ? index : nil }
        self.view = view
        return view
    }

    func changeSpeed(_ speed: Double) {
        guard speed != self.speed, view?.changeSpeed(speed) == true else { return }
        self.speed = speed
    }

    func selectAudio(_ id: Int64) {
        guard let view, let track = tracks.first(where: { !$0.isSubtitle && $0.trackID == id }) else { return }
        view.selectAudioTrack(id)
        preferences.audioLang = track.language
        savePreferences(preferences)
    }

    func selectSubtitle(_ id: Int64) {
        guard let view else { return }
        let track = tracks.first { $0.isSubtitle && $0.trackID == id }
        guard id == 0 || track != nil else { return }
        view.selectSubtitleTrack(id)
        preferences.subLang = track?.language ?? ""
        preferences.subOff = id == 0
        savePreferences(preferences)
    }

    func addSubtitle(_ url: URL) {
        guard let view, !isAddingSubtitle else { return }
        isAddingSubtitle = true
        view.addSubtitleFile(url) { [weak self] error in
            guard let self else { return }
            isAddingSubtitle = false
            if let error {
                subtitleError = error
                return
            }
            preferences.subLang = tracks.first(where: { $0.isSubtitle && $0.isSelected })?.language ?? ""
            preferences.subOff = false
            savePreferences(preferences)
        }
    }

    func dismissSubtitleError() {
        subtitleError = nil
    }
}

struct MKVPlayer: View {
    @ObservedObject var playback: MKVPlayback
    let openSubtitle: () -> Void
    let changeSpeed: (Double) -> Void
    @ObservedObject var presentation: VideoFullscreenPresentation
    @State private var seeking = false
    @State private var seekPosition = 0.0

    var body: some View {
        VStack(spacing: 0) {
            MKVVideo(playback: playback)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if let error = playback.status.error {
                        VStack(spacing: 8) {
                            Text("Couldn’t play this media")
                                .font(.headline)
                            Text(error)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                        }
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    } else if !playback.status.ready {
                        ProgressView("Opening media…")
                            .padding()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .allowsHitTesting(false)
                    }
                }
            if !presentation.isActive {
                controls.padding().disabled(!playback.status.ready)
            }
        }
        .overlay(alignment: .bottom) {
            if presentation.isActive, presentation.showsControls {
                controls
                    .padding(12)
                    .frame(maxWidth: 820)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(14)
            }
        }
        .background(Color.black)
        .alert("Couldn’t load subtitles", isPresented: Binding(
            get: { playback.subtitleError != nil },
            set: { if !$0 { playback.dismissSubtitleError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(playback.subtitleError ?? "")
        }
    }

    private var controls: some View {
        let status = playback.status
        return VStack(spacing: 8) {
            HStack {
                Text(time(seeking ? seekPosition : status.position))
                    .monospacedDigit()
                Slider(value: Binding(
                    get: { seeking ? seekPosition : min(status.position, status.duration) },
                    set: { value in
                        seekPosition = value
                        if !seeking { playback.view?.seek(to: value) }
                    }
                ), in: 0...max(1, status.duration), onEditingChanged: { editing in
                    if editing {
                        seekPosition = status.position
                    } else {
                        playback.view?.seek(to: seekPosition)
                    }
                    seeking = editing
                })
                .accessibilityLabel("Playback position")
                .disabled(status.duration <= 0)
                .overlay(alignment: .bottom) {
                    if status.duration > 0, !playback.chapters.isEmpty {
                        chapterMarks(duration: status.duration)
                    }
                }
                Text(time(status.duration))
                    .monospacedDigit()
            }
            HStack {
                Button { playback.view?.skip(by: -10) } label: {
                    Label("Back 10 Seconds", systemImage: "gobackward.10").labelStyle(.iconOnly)
                }
                Button { playback.view?.togglePlayback() } label: {
                    Label(status.paused ? "Play" : "Pause", systemImage: status.paused ? "play.fill" : "pause.fill")
                        .labelStyle(.iconOnly)
                }
                Button { playback.view?.skip(by: 10) } label: {
                    Label("Forward 10 Seconds", systemImage: "goforward.10").labelStyle(.iconOnly)
                }
                if !playback.chapters.isEmpty {
                    ChapterControls(chapters: playback.chapters, current: playback.currentChapter,
                                    position: status.position) { chapter in
                        playback.view?.jump(toChapter: chapter.id)
                    }
                }
                Spacer()
                audioMenu
                subtitleMenu
                PlaybackSpeedMenu(speed: playback.speed, select: changeSpeed)
                Slider(value: Binding(
                    get: { min(100, status.volume) },
                    set: { playback.view?.changeVolume($0) }
                ), in: 0...100)
                .accessibilityLabel("Volume")
                .frame(width: 92)
                VideoFullscreenButton(presentation: presentation)
            }
        }
        .buttonStyle(.borderless)
    }

    private func chapterMarks(duration: Double) -> some View {
        Canvas { context, size in
            for chapter in playback.chapters where chapter.start > 0 && chapter.start < duration {
                let x = size.width * (chapter.start / duration)
                let tick = Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height))
                context.fill(tick, with: .color(chapter.id == playback.currentChapter ? .accentColor : .secondary))
            }
        }
        .frame(height: 4)
        .padding(.horizontal, 7)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var audioMenu: some View {
        let tracks = playback.tracks.filter { !$0.isSubtitle }
        return Menu {
            Picker("Audio Track", selection: Binding(
                get: { tracks.first(where: \.isSelected)?.trackID ?? 0 },
                set: { playback.selectAudio($0) }
            )) {
                ForEach(tracks, id: \.trackID) { track in
                    Text(label(for: track, among: tracks)).tag(track.trackID)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Audio Tracks", systemImage: "waveform").labelStyle(.iconOnly)
        }
        .help("Audio Tracks")
        .menuIndicator(.hidden)
        .disabled(tracks.isEmpty)
    }

    private var subtitleMenu: some View {
        let tracks = playback.tracks.filter(\.isSubtitle)
        return Menu {
            Picker("Subtitle Track", selection: Binding(
                get: { tracks.first(where: \.isSelected)?.trackID ?? 0 },
                set: { playback.selectSubtitle($0) }
            )) {
                Text("Off").tag(Int64(0))
                ForEach(tracks, id: \.trackID) { track in
                    Text(label(for: track, among: tracks)).tag(track.trackID)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Add Subtitle File…", action: openSubtitle)
                .disabled(playback.isAddingSubtitle)
        } label: {
            Label("Subtitles", systemImage: "captions.bubble").labelStyle(.iconOnly)
        }
        .help("Subtitles")
        .menuIndicator(.hidden)
    }

    private func label(for track: CoyotlMediaTrack, among tracks: [CoyotlMediaTrack]) -> String {
        let label = trackLabel(track)
        if tracks.filter({ trackLabel($0) == label }).count > 1 {
            return String(localized: "\(label) · Track \(track.trackID)")
        }
        return label
    }

    private func trackLabel(_ track: CoyotlMediaTrack) -> String {
        var parts: [String] = []
        if !track.language.isEmpty, track.language != "und" {
            parts.append(Locale.current.localizedString(forLanguageCode: track.language) ?? track.language)
        }
        if !track.title.isEmpty, track.title.caseInsensitiveCompare(track.language) != .orderedSame,
           !parts.contains(track.title) {
            parts.append(track.title)
        }
        if parts.isEmpty { parts.append(String(localized: "Track \(track.trackID)")) }
        if !track.codec.isEmpty { parts.append(track.codec.uppercased()) }
        if track.channels > 0 { parts.append(String(localized: "\(track.channels) ch")) }
        if track.isExternal { parts.append(String(localized: "External")) }
        if track.isForced { parts.append(String(localized: "Forced")) }
        return parts.joined(separator: " · ")
    }

    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "–:––" }
        return Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

struct MKVVideo: NSViewRepresentable {
    let playback: MKVPlayback

    func makeNSView(context: Context) -> CoyotlMKVView {
        playback.makeView()
    }

    func updateNSView(_ view: CoyotlMKVView, context: Context) {}

    static func dismantleNSView(_ view: CoyotlMKVView, coordinator: ()) {
        view.stop()
    }
}
