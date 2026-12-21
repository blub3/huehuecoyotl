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

struct MKVVideo: NSViewRepresentable {
    let playback: MKVPlayback

    func makeNSView(context: Context) -> CoyotlMKVView {
        playback.makeView()
    }

    var reservesSubtitleSpace = false

    func updateNSView(_ view: CoyotlMKVView, context: Context) {
        view.reservesSubtitleSpace = reservesSubtitleSpace
    }

    static func dismantleNSView(_ view: CoyotlMKVView, coordinator: ()) {
        view.stop()
    }
}
