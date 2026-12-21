import AVFoundation
import Combine
import CoreAudio
import Foundation
import HuehuecoyotlPlayback

enum VideoRenderer: String, CaseIterable, Identifiable {
    case automatic, avPlayer, libmpv
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .avPlayer: String(localized: "AVPlayer")
        case .libmpv: String(localized: "libmpv")
        }
    }
}

@MainActor
final class MacPlaybackSession: ObservableObject {
    let native = PlaybackSession()
    @Published private(set) var mkv: MKVPlayback?
    @Published private(set) var music: CatalogMusicPlayback?
    @Published private(set) var musicOutputDevices: [String: String] = [:]
    @Published private(set) var defaultMusicOutputUID: String?
    @Published private(set) var musicOutputTransports: [String: UInt32] = [:]
    @Published var musicAudioPreferences: MusicAudioPreferences {
        didSet {
            guard oldValue != musicAudioPreferences else { return }
            musicDefaults.set(musicAudioPreferences.bitPerfect, forKey: "musicBitPerfect")
            musicDefaults.set(musicAudioPreferences.replayGain.rawValue, forKey: "musicReplayGain")
            musicDefaults.set(musicAudioPreferences.deviceUID, forKey: "musicOutputDeviceUID")
            music?.updateAudioPreferences(effectiveMusicAudioPreferences)
        }
    }
    @Published var defaultVideoRenderer: VideoRenderer {
        didSet { musicDefaults.set(defaultVideoRenderer.rawValue, forKey: "defaultVideoRenderer") }
    }
    @Published private(set) var videoOverride: VideoRenderer = .automatic
    @Published private(set) var videoRendererNotice: String?
    @Published private(set) var videoRendererChanging = false
    @Published private(set) var videoVolume: Double = 100
    @Published private(set) var videoMuted = false
    @Published private(set) var videoOutputUID: String?
    @Published private(set) var videoOutputNotice: String?
    private var videoSource: MediaSource?
    private var videoStart: (position: UInt64, paused: Bool) = (0, false)
    @Published private var avPlayerRejectedVideo = false
    var isOpeningVideo: Bool { videoSource != nil }
    private var videoRecovery: RendererRecovery?
    private var videoValidation: Task<Void, Never>?
    private var videoNativeAudio: (volume: Float, muted: Bool, output: String?)?
    private var currentStreamLease: StreamLease?
    private var mkvViewChanges: AnyCancellable?

    private struct RendererRecovery {
        let renderer: VideoRenderer
        let override: VideoRenderer
        let position: UInt64
        let paused: Bool
    }

    private let musicDefaults: UserDefaults
    private let musicDevices = CoyotlMusicDevices()
    private var musicChanges: AnyCancellable?
    private var musicVolume: Double
    private let musicCaptureURL: URL?
    private var nativeChanges: AnyCancellable?
    private var nativePause: AnyCancellable?
    private var nativeEnd: AnyCancellable?
    private var nativeReady: AnyCancellable?
    private var nativeRate: AnyCancellable?
    private var mkvChanges: AnyCancellable?
    private var timer: Timer?
    private var access: SecurityScopedGrant?
    private var tracking: Tracking?
    private var playbackTracks = PlaybackTracks()
    private var videoSpeed = PlaybackSpeed.normal
    private var musicSpeed = PlaybackSpeed.normal
    private var book: BookTracking?
    private var bookSpeed = PlaybackSpeed.normal

    struct BookTracking {
        let speed: Double
        let checkpoint: (UInt64, Bool) -> Void
        let speedChanged: (Double) -> Void
    }
    private(set) var mediaID = UUID()
    var onPlaybackEnded: ((UUID) -> Void)?
    private var didFinishPlayback = false

    struct Tracking {
        let ticket: UInt64
        let library: RustLibrary
    }

    private var preferredSpeed: Double {
        get { book != nil ? bookSpeed : (music != nil ? musicSpeed : videoSpeed) }
        set {
            if book != nil {
                bookSpeed = newValue
            } else if music != nil {
                musicSpeed = newValue
            } else {
                videoSpeed = newValue
            }
        }
    }

    // Keep common local formats on AVFoundation. Use libmpv for the other scanner formats.
    private static let nativeAudioExtensions: Set<String> = [
        "aac", "aif", "aifc", "aiff", "caf", "flac", "m4a", "m4b", "mp3", "wav"
    ]

    private final class StreamLease {
        let tracking: Tracking

        init(_ tracking: Tracking) {
            self.tracking = tracking
        }

        deinit {
            tracking.library.submit(LibraryRequest(type: .releaseTicket, id: nil, ticket: tracking.ticket))
        }
    }

    private struct Progress {
        let position: Double
        let duration: Double
        let paused: Bool
        let ended: Bool
    }

    var source: MediaSource? { music?.source ?? mkv?.source ?? native.state.source }

    var isPlaying: Bool {
        if let music { return music.status.isPlaying }
        if let mkv { return mkv.status.ready && !mkv.status.paused && !mkv.status.ended }
        if videoSource != nil || canAttachSubtitleToNativeVideo {
            // A buffering video still has a pending play request that Pause must cancel.
            return native.player.timeControlStatus != .paused
        }
        return native.player.timeControlStatus == .playing
    }

    var positionMs: UInt64? {
        guard let progress = currentProgress(), progress.position.isFinite,
              progress.position >= 0, progress.position < Double(Int64.max) / 1_000 else { return nil }
        return UInt64(progress.position * 1_000)
    }

    var durationMs: UInt64? {
        guard let progress = currentProgress(), progress.duration.isFinite,
              progress.duration > 0, progress.duration < Double(Int64.max) / 1_000 else { return nil }
        return UInt64(progress.duration * 1_000)
    }

    var playbackFailure: String? {
        if let failure = music?.status.failure { return failure }
        if let message = mkv?.status.error { return message }
        if case .failed(_, let message) = native.state { return message }
        return nil
    }

    func seek(to positionMs: UInt64) {
        let seconds = Double(positionMs) / 1_000
        if let music {
            music.seek(to: seconds)
        } else if let mkv {
            mkv.view?.seek(to: seconds)
        } else {
            native.player.seek(to: CMTime(seconds: seconds, preferredTimescale: 1_000),
                               toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    var playbackFraction: Double {
        guard let progress = currentProgress(), progress.duration.isFinite, progress.duration > 0,
              progress.position.isFinite else { return 0 }
        return min(max(progress.position / progress.duration, 0), 1)
    }

    func togglePlayback() {
        if let music {
            music.togglePlayback()
        } else if let mkv {
            mkv.view?.togglePlayback()
        } else if isPlaying {
            native.player.pause()
        } else {
            native.player.play()
        }
    }

    var playbackSpeed: Double { music?.effectiveSpeed ?? mkv?.speed ?? Double(native.player.defaultRate) }

    var playbackSpeedRange: ClosedRange<Double> {
        let range: ClosedRange<Double>
        if music?.audioPreferences.bitPerfect == true {
            return PlaybackSpeed.normal...PlaybackSpeed.normal
        } else if music?.status.ready == true || mkv?.status.ready == true {
            range = PlaybackSpeed.range
        } else if case .ready = native.state, mkv == nil {
            range = nativePlaybackSpeedRange
        } else {
            return PlaybackSpeed.normal...PlaybackSpeed.normal
        }
        if book != nil { return max(0.5, range.lowerBound)...min(3, range.upperBound) }
        return range
    }

    var canChangePlaybackSpeed: Bool {
        let range = playbackSpeedRange
        return range.lowerBound < range.upperBound
    }

    var canAttachSubtitleToNativeVideo: Bool {
        guard mkv == nil, case .ready = native.state,
              let size = native.player.currentItem?.presentationSize else { return false }
        return size.width > 0 && size.height > 0
    }

    init(musicCaptureURL: URL? = nil, initialMusicVolume: Double = 100, musicDefaults: UserDefaults = .standard) {
        self.musicCaptureURL = musicCaptureURL
        self.musicDefaults = musicDefaults
        defaultVideoRenderer = musicDefaults.string(forKey: "defaultVideoRenderer")
            .flatMap(VideoRenderer.init(rawValue:)) ?? .automatic
        musicAudioPreferences = MusicAudioPreferences(
            bitPerfect: musicDefaults.bool(forKey: "musicBitPerfect"),
            replayGain: musicDefaults.string(forKey: "musicReplayGain").flatMap(ReplayGainMode.init(rawValue:)) ?? .off,
            deviceUID: musicDefaults.string(forKey: "musicOutputDeviceUID") ?? ""
        )
        musicVolume = initialMusicVolume
        refreshMusicDevices()
        musicDevices.changed = { [weak self] in
            guard let self else { return }
            self.refreshMusicDevices()
            if let uid = self.videoOutputUID, self.musicOutputDevices[uid] == nil {
                self.selectVideoOutput(nil)
                self.videoOutputNotice = String(localized: "The selected device disconnected. Following the system output.")
            }
            if let music = self.music {
                let preferences = self.effectiveMusicAudioPreferences
                if music.audioPreferences != preferences {
                    music.updateAudioPreferences(preferences)
                } else {
                    music.refreshAudioRoute()
                }
            }
        }
        nativeChanges = native.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        nativeReady = native.$state.sink { [weak self] state in
            guard let self, self.mkv == nil else { return }
            switch state {
            case .ready:
                self.changeNativePlaybackSpeed(self.preferredSpeed)
                if self.videoSource != nil {
                    self.applyVideoAudio()
                    self.finishRendererChange()
                }
            case .failed:
                if self.videoSource != nil { self.recoverVideoRenderer() }
            default: break
            }
        }
        nativeRate = native.player.publisher(for: \.defaultRate, options: [.new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        nativePause = native.player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .removeDuplicates()
            .sink { [weak self] status in
                guard let self, self.mkv == nil, status == .paused else { return }
                self.checkpoint()
            }
        nativeEnd = NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, self.mkv == nil,
                      let item = notification.object as? AVPlayerItem, item === self.native.player.currentItem,
                      let progress = self.currentProgress() else { return }
                self.finishPlayback(Progress(position: progress.position, duration: progress.duration,
                                             paused: true, ended: true))
            }
    }

    func isWirelessMusicOutput(_ uid: String?) -> Bool {
        guard let uid, let transport = musicOutputTransports[uid] else { return false }
        return transport == kAudioDeviceTransportTypeAirPlay ||
               transport == kAudioDeviceTransportTypeBluetooth ||
               transport == kAudioDeviceTransportTypeBluetoothLE
    }

    var musicRouteSupportsBitPerfectRequest: Bool {
        let preferred = musicAudioPreferences.deviceUID
        let target = musicOutputDevices[preferred] != nil ? preferred : defaultMusicOutputUID
        return !isWirelessMusicOutput(target)
    }

    private var effectiveMusicAudioPreferences: MusicAudioPreferences {
        var preferences = musicAudioPreferences
        if !musicRouteSupportsBitPerfectRequest { preferences.bitPerfect = false }
        return preferences
    }

    private func refreshMusicDevices() {
        let devices = musicDevices.namesByUID
        let defaultUID = musicDevices.defaultOutputUID
        var transports = Dictionary(uniqueKeysWithValues: devices.keys.map { uid in
            (uid, musicDevices.transport(for: uid))
        })
        if let defaultUID, transports[defaultUID] == nil {
            transports[defaultUID] = musicDevices.transport(for: defaultUID)
        }
        if musicOutputDevices != devices { musicOutputDevices = devices }
        if defaultMusicOutputUID != defaultUID { defaultMusicOutputUID = defaultUID }
        if musicOutputTransports != transports { musicOutputTransports = transports }
    }

    func open(_ source: MediaSource, startAt: UInt64 = 0, tracking: Tracking? = nil,
              access: SecurityScopedGrant? = nil, tracks: PlaybackTracks = PlaybackTracks(),
              recordProgress: Bool = true, book: BookTracking? = nil, startsPaused: Bool = false) {
        close()
        self.tracking = recordProgress ? tracking : nil
        self.book = book
        bookSpeed = book?.speed ?? PlaybackSpeed.normal
        self.access = access
        playbackTracks = tracks
        let ext = source.url.pathExtension.lowercased()
        currentStreamLease = recordProgress ? nil : tracking.map(StreamLease.init)
        let needsAudioDecoder = book != nil && !Self.nativeAudioExtensions.contains(ext)
        let normalLibmpv = source.url.scheme == "coyotl" || (source.url.isFileURL &&
            (ext == "mkv" || tracks.needsLibmpv || needsAudioDecoder))
        let isVideo = book == nil && (source.url.scheme == "coyotl" ||
            ["mkv", "mp4", "m4v", "mov", "webm", "avi", "mpg", "mpeg", "ts"].contains(ext))
        if isVideo {
            videoSource = source
            videoNativeAudio = (native.player.volume, native.player.isMuted, native.player.audioOutputDeviceUniqueID)
            let automatic: VideoRenderer = normalLibmpv ? .libmpv : .avPlayer
            let chosen = resolvedRenderer(source: source)
            if chosen != defaultVideoRenderer, defaultVideoRenderer != .automatic {
                videoRendererNotice = String(localized: "Using \(chosen.title) for this video. Your default was kept.")
            }
            if chosen != automatic {
                videoRecovery = RendererRecovery(renderer: automatic, override: .automatic, position: startAt,
                                                 paused: startsPaused)
            }
            startVideoRenderer(chosen, source: source, at: startAt, paused: startsPaused)
        } else if normalLibmpv {
            openWithLibmpv(source, startAt: startAt, lifetime: currentStreamLease, startsPaused: startsPaused)
        } else {
            openWithAVPlayer(source, at: startAt, paused: startsPaused)
        }
        if self.tracking != nil || book != nil { startCheckpointTimer() }
    }

    var videoRenderer: VideoRenderer { mkv == nil ? .avPlayer : .libmpv }

    func rendererUnavailable(_ renderer: VideoRenderer) -> String? {
        guard let source = videoSource ?? source else { return String(localized: "No video is open.") }
        guard renderer == .avPlayer else { return nil }
        if avPlayerRejectedVideo { return String(localized: "AVPlayer couldn’t open this video.") }
        if source.url.scheme == "coyotl" {
            return String(localized: "This library stream requires libmpv.")
        }
        if ["mkv", "webm", "avi"].contains(source.url.pathExtension.lowercased()) {
            return String(localized: "AVPlayer does not support this container.")
        }
        if !playbackTracks.subtitles.isEmpty || mkv?.tracks.contains(where: \.isExternal) == true {
            return String(localized: "This video has external subtitles that need libmpv.")
        }
        return nil
    }

    private func resolvedRenderer(source: MediaSource, override: VideoRenderer = .automatic) -> VideoRenderer {
        let prefer = override == .automatic ? defaultVideoRenderer : override
        if rendererUnavailable(.avPlayer) != nil { return .libmpv }
        if prefer != .automatic { return prefer }
        return source.url.isFileURL && playbackTracks.needsLibmpv ? .libmpv : .avPlayer
    }

    func selectVideoRenderer(_ override: VideoRenderer) {
        guard book == nil, music == nil, !videoRendererChanging, let source,
              let position = positionMs, rendererUnavailable(override) == nil else { return }
        let target = resolvedRenderer(source: source, override: override)
        if target == videoRenderer {
            videoOverride = override
            videoRendererNotice = nil
            return
        }
        if videoSource == nil {
            videoSource = source
            videoNativeAudio = (native.player.volume, native.player.isMuted, native.player.audioOutputDeviceUniqueID)
        }
        let previous = RendererRecovery(renderer: videoRenderer, override: videoOverride, position: position,
                                        paused: currentProgress()?.paused ?? !isPlaying)
        videoRendererChanging = true
        videoRendererNotice = String(localized: "Checking renderer…")
        let identity = mediaID
        videoValidation = Task { [weak self] in
            if target == .avPlayer {
                let asset = AVURLAsset(url: source.url)
                let playable = (try? await asset.load(.isPlayable)) == true
                guard !Task.isCancelled, let self, self.mediaID == identity else { return }
                if !playable {
                    self.avPlayerRejectedVideo = true
                    self.videoRendererChanging = false
                    self.videoRendererNotice = String(localized: "AVPlayer couldn’t open this format. Playback stayed on the current renderer.")
                    return
                }
            }
            guard !Task.isCancelled, let self, self.mediaID == identity else { return }
            let paused = self.currentProgress()?.paused ?? previous.paused
            let position = self.positionMs ?? previous.position
            self.videoRecovery = RendererRecovery(renderer: previous.renderer, override: previous.override,
                                                   position: position, paused: paused)
            self.videoOverride = override
            self.videoSpeed = self.playbackSpeed
            self.videoRendererNotice = String(localized: "Switching renderer…")
            self.startVideoRenderer(target, source: source, at: position, paused: paused)
        }
    }

    private func openWithAVPlayer(_ source: MediaSource, at position: UInt64, paused: Bool) {
        native.player.defaultRate = Float((1...2).contains(preferredSpeed) ? preferredSpeed : PlaybackSpeed.normal)
        native.open(source, startAt: Double(position) / 1_000, startsPaused: paused)
    }

    private func startVideoRenderer(_ renderer: VideoRenderer, source: MediaSource, at position: UInt64, paused: Bool) {
        videoStart = (position, paused)
        mkvChanges = nil
        mkvViewChanges = nil
        mkv?.view?.stop()
        mkv = nil
        native.close()
        if renderer == .libmpv {
            openWithLibmpv(source, startAt: position, lifetime: currentStreamLease, startsPaused: paused)
        } else {
            applyVideoAudio()
            native.player.audioOutputDeviceUniqueID = videoOutputUID
            openWithAVPlayer(source, at: position, paused: paused)
        }
    }

    private func finishRendererChange() {
        videoRecovery = nil
        if videoRendererChanging {
            videoRendererChanging = false
            videoRendererNotice = String(localized: "Using \(videoRenderer.title).")
        }
    }

    private func recoverVideoRenderer() {
        guard let recovery = videoRecovery, let source = videoSource else { return }
        videoRecovery = nil
        if videoRenderer == .avPlayer { avPlayerRejectedVideo = true }
        videoRendererChanging = false
        videoOverride = recovery.override
        videoRendererNotice = String(localized: "The requested renderer couldn’t play this video. Returned to \(recovery.renderer.title).")
        let identity = mediaID
        Task { @MainActor [weak self] in
            guard let self, self.mediaID == identity, self.videoSource == source, self.videoRecovery == nil else { return }
            self.startVideoRenderer(recovery.renderer, source: source, at: recovery.position, paused: recovery.paused)
        }
    }

    func retryVideo() {
        guard let source = videoSource else { return }
        let start = videoStart
        startVideoRenderer(videoRenderer, source: source, at: start.position, paused: start.paused)
    }

    var videoTrackPreferences: TrackPreferences { playbackTracks.preferences }

    func rememberVideoTrack(language: String, subtitle: Bool, off: Bool = false) {
        if subtitle {
            playbackTracks.preferences.subLang = language
            playbackTracks.preferences.subOff = off
            playbackTracks.subtitleLanguages = language.isEmpty ? [] : [language]
        } else {
            playbackTracks.preferences.audioLang = language
            playbackTracks.audioLanguages = language.isEmpty ? [] : [language]
        }
        publishVideoTrackPreferences(playbackTracks.preferences)
    }

    private func publishVideoTrackPreferences(_ preferences: TrackPreferences) {
        guard let tracking else { return }
        tracking.library.submit(.init(type: .setTrackPreferences, id: nil, ticket: tracking.ticket,
                                      trackPreferences: preferences))
    }

    func setVideoVolume(_ value: Double) {
        videoVolume = min(max(value, 0), 100)
        applyVideoAudio()
    }

    func toggleVideoMute() {
        videoMuted.toggle()
        applyVideoAudio()
    }

    func selectVideoOutput(_ uid: String?) {
        guard uid == nil || uid.flatMap({ musicOutputDevices[$0] }) != nil else { return }
        if let mkv {
            guard mkv.view?.selectAudioDevice(uid ?? "") == true else {
                videoOutputNotice = String(localized: "Couldn’t select that output.")
                return
            }
        } else {
            native.player.audioOutputDeviceUniqueID = uid
        }
        videoOutputUID = uid
        videoOutputNotice = uid == nil ? nil : String(localized: "Output requested. Connection is managed by the renderer.")
    }

    private func applyVideoAudio() {
        if let mkv {
            mkv.view?.changeVolume(videoVolume)
            mkv.view?.setPlaybackMuted(videoMuted)
        } else {
            native.player.volume = Float(videoVolume / 100)
            native.player.isMuted = videoMuted
        }
    }

    func openMusic(track: MusicTicket, next: MusicTicket?, startAt: UInt64, library: RustLibrary,
                   onAdvance: @escaping (UUID, MusicTicket) -> Void) {
        close()
        let playback = CatalogMusicPlayback(track: track, next: next, startAt: startAt, library: library,
                                            speed: musicSpeed, volume: musicVolume,
                                            audioPreferences: effectiveMusicAudioPreferences, captureURL: musicCaptureURL)
        music = playback
        musicChanges = playback.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        playback.onAdvance = { [weak self] track in
            guard let self else { return }
            self.mediaID = UUID()
            onAdvance(self.mediaID, track)
        }
        playback.onEnd = { [weak self] in
            guard let self else { return }
            self.onPlaybackEnded?(self.mediaID)
        }
        startCheckpointTimer()
    }

    private func startCheckpointTimer() {
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkpoint(whilePlaying: true) }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func close() {
        videoValidation?.cancel()
        videoValidation = nil
        videoRecovery = nil
        videoRendererChanging = false
        videoRendererNotice = nil
        videoOverride = .automatic
        videoSource = nil
        avPlayerRejectedVideo = false
        if canChangePlaybackSpeed {
            preferredSpeed = playbackSpeed
        }
        if let music {
            musicVolume = music.volume
            music.close()
        } else {
            checkpoint()
        }
        musicChanges = nil
        music = nil
        releaseTicket()
        book = nil
        mkvChanges = nil
        mkvViewChanges = nil
        mkv?.view?.stop()
        mkv = nil
        native.close()
        if let audio = videoNativeAudio {
            native.player.volume = audio.volume
            native.player.isMuted = audio.muted
            native.player.audioOutputDeviceUniqueID = audio.output
        }
        videoNativeAudio = nil
        videoOutputUID = nil
        videoOutputNotice = nil
        currentStreamLease = nil
        access = nil
        mediaID = UUID()
        didFinishPlayback = false
    }

    func changePlaybackSpeed(_ speed: Double, rememberBookSpeed: Bool = true) {
        guard canChangePlaybackSpeed, speed.isFinite else { return }
        let range = playbackSpeedRange
        let requested = book == nil ? speed : (speed * 10).rounded() / 10
        let rate = min(max(requested, range.lowerBound), range.upperBound)
        if let music {
            music.changeSpeed(rate)
            preferredSpeed = music.speed
        } else if let mkv {
            objectWillChange.send()
            mkv.changeSpeed(rate)
            preferredSpeed = mkv.speed
        } else {
            changeNativePlaybackSpeed(rate)
            preferredSpeed = Double(native.player.defaultRate)
        }
        if rememberBookSpeed { book?.speedChanged(preferredSpeed) }
    }

    private var nativePlaybackSpeedRange: ClosedRange<Double> {
        guard let item = native.player.currentItem, item.status == .readyToPlay else {
            return PlaybackSpeed.normal...PlaybackSpeed.normal
        }
        let minimum = item.canPlaySlowForward ? PlaybackSpeed.range.lowerBound : PlaybackSpeed.normal
        let maximum = item.canPlayFastForward ? PlaybackSpeed.range.upperBound : 2
        return minimum...maximum
    }

    private func changeNativePlaybackSpeed(_ speed: Double) {
        let range = nativePlaybackSpeedRange
        let rate = Float(min(max(speed, range.lowerBound), range.upperBound))
        let player = native.player
        guard player.defaultRate != rate else { return }
        let playing = player.timeControlStatus != .paused
        player.defaultRate = rate
        if playing { player.rate = rate }
    }

    func addSubtitle(_ url: URL) {
        if let mkv {
            mkv.addSubtitle(url)
        } else if canAttachSubtitleToNativeVideo, let source = native.state.source {
            preferredSpeed = playbackSpeed
            let seconds = native.player.currentTime().seconds
            let duration = native.player.currentItem?.duration.seconds ?? 0
            let canResume = seconds.isFinite && seconds > 0 && seconds < Double(Int64.max) / 1_000 &&
                (!duration.isFinite || seconds < duration)
            openWithLibmpv(source, startAt: canResume ? UInt64(seconds * 1_000) : 0,
                           lifetime: currentStreamLease, startsPaused: native.player.timeControlStatus == .paused, initialSubtitle: url)
            native.close()
        }
    }

    private func openWithLibmpv(_ source: MediaSource, startAt: UInt64, lifetime: AnyObject? = nil,
                               startsPaused: Bool = false, initialSubtitle: URL? = nil) {
        let playback = MKVPlayback(source: source, startAt: startAt, options: playbackTracks,
                                   lifetime: lifetime, startsPaused: startsPaused,
                                   initialSubtitle: initialSubtitle, speed: preferredSpeed) { [weak self] preferences in
            guard let self else { return }
            self.playbackTracks.preferences = preferences
            if !preferences.audioLang.isEmpty { self.playbackTracks.audioLanguages = [preferences.audioLang] }
            if !preferences.subLang.isEmpty { self.playbackTracks.subtitleLanguages = [preferences.subLang] }
            self.publishVideoTrackPreferences(preferences)
        }
        mkv = playback
        mkvViewChanges = playback.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        var wasPaused = false
        var wasReady = false
        mkvChanges = playback.$status.sink { [weak self, weak playback] status in
            guard let self, self.mkv === playback else { return }
            if status.error != nil, self.videoRecovery != nil {
                self.recoverVideoRenderer()
                return
            }
            if status.ready != wasReady {
                wasReady = status.ready
                self.objectWillChange.send()
                if status.ready, self.videoSource != nil {
                    self.applyVideoAudio()
                    if let uid = self.videoOutputUID { self.selectVideoOutput(uid) }
                    self.finishRendererChange()
                }
            }
            guard status.ready else { return }
            let paused = status.paused && !wasPaused
            wasPaused = status.paused
            let progress = Progress(position: status.position, duration: status.duration,
                                    paused: status.paused, ended: status.ended)
            if status.ended {
                self.finishPlayback(progress)
            } else if paused {
                self.save(progress)
            }
        }
    }

    private func currentProgress() -> Progress? {
        if let status = music?.status {
            guard status.ready else { return nil }
            return Progress(position: status.position, duration: status.duration,
                            paused: !status.isPlaying, ended: status.ended)
        }
        if let status = mkv?.status {
            guard status.ready else { return nil }
            return Progress(position: status.position, duration: status.duration,
                            paused: status.paused, ended: status.ended)
        }
        guard case .ready = native.state, let item = native.player.currentItem else { return nil }
        return Progress(position: native.player.currentTime().seconds, duration: item.duration.seconds,
                        paused: native.player.timeControlStatus != .playing, ended: false)
    }

    func checkpoint(whilePlaying: Bool = false) {
        if let music {
            music.checkpoint(whilePlaying: whilePlaying)
            return
        }
        guard let progress = currentProgress(), !whilePlaying || !progress.paused else { return }
        save(progress)
    }

    private func finishPlayback(_ progress: Progress) {
        guard !didFinishPlayback else { return }
        didFinishPlayback = true
        save(progress)
        onPlaybackEnded?(mediaID)
    }

    private func save(_ progress: Progress) {
        guard progress.duration.isFinite, progress.duration > 0,
              progress.position.isFinite, progress.position >= 0 else { return }
        let duration = progress.duration * 1_000
        guard duration < Double(Int64.max) else { return }
        let position = min(progress.position * 1_000, duration)
        if let book {
            book.checkpoint(UInt64(position), progress.ended)
            return
        }
        guard let tracking else { return }
        tracking.library.submit(LibraryRequest(
            type: .progress, id: nil,
            ticket: tracking.ticket, positionMs: UInt64(position),
            durationMs: UInt64(duration),
            state: progress.ended ? .ended : (progress.paused ? .paused : .playing)
        ))
        if progress.ended {
            releaseTicket()
        }
    }

    private func releaseTicket() {
        if let tracking {
            tracking.library.submit(LibraryRequest(type: .releaseTicket, id: nil, ticket: tracking.ticket))
        }
        tracking = nil
        timer?.invalidate()
        timer = nil
    }
}
