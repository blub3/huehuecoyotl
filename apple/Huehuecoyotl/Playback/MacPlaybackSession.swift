import AVFoundation
import Combine
import Foundation
import HuehuecoyotlPlayback

@MainActor
final class MacPlaybackSession: ObservableObject {
    let native = PlaybackSession()
    @Published private(set) var mkv: MKVPlayback?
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
    private var isCatalogMusic = false
    private(set) var mediaID = UUID()
    var onPlaybackEnded: ((UUID) -> Void)?
    private var didFinishPlayback = false

    struct Tracking {
        let ticket: UInt64
        let library: RustLibrary
        var music = false
    }

    private var preferredSpeed: Double {
        get { isCatalogMusic ? musicSpeed : videoSpeed }
        set {
            if isCatalogMusic {
                musicSpeed = newValue
            } else {
                videoSpeed = newValue
            }
        }
    }

    // Keep common local formats on AVFoundation. Use libmpv for the other scanner formats.
    private static let nativeAudioExtensions: Set<String> = [
        "aac", "aif", "aifc", "aiff", "caf", "flac", "m4a", "mp3", "wav"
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

    var source: MediaSource? { mkv?.source ?? native.state.source }

    var isPlaying: Bool {
        if let mkv { return mkv.status.ready && !mkv.status.paused && !mkv.status.ended }
        return native.player.timeControlStatus == .playing
    }

    var playbackFraction: Double {
        guard let progress = currentProgress(), progress.duration.isFinite, progress.duration > 0,
              progress.position.isFinite else { return 0 }
        return min(max(progress.position / progress.duration, 0), 1)
    }

    func togglePlayback() {
        if let mkv {
            mkv.view?.togglePlayback()
        } else if isPlaying {
            native.player.pause()
        } else {
            native.player.play()
        }
    }

    var playbackSpeed: Double { mkv?.speed ?? Double(native.player.defaultRate) }

    var playbackSpeedRange: ClosedRange<Double> {
        if let mkv, mkv.status.ready { return PlaybackSpeed.range }
        if case .ready = native.state, mkv == nil { return nativePlaybackSpeedRange }
        return PlaybackSpeed.normal...PlaybackSpeed.normal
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

    init() {
        nativeChanges = native.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        nativeReady = native.$state.sink { [weak self] state in
            guard let self, self.mkv == nil, case .ready = state else { return }
            self.changeNativePlaybackSpeed(self.preferredSpeed)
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

    func open(_ source: MediaSource, startAt: UInt64 = 0, tracking: Tracking? = nil,
              access: SecurityScopedGrant? = nil, tracks: PlaybackTracks = PlaybackTracks(),
              recordProgress: Bool = true) {
        close()
        self.tracking = recordProgress ? tracking : nil
        isCatalogMusic = tracking?.music == true
        self.access = access
        playbackTracks = tracks
        let ext = source.url.pathExtension.lowercased()
        let needsAudioDecoder = tracking?.music == true && !Self.nativeAudioExtensions.contains(ext)
        if source.url.scheme == "coyotl" || (source.url.isFileURL &&
            (ext == "mkv" || tracks.needsLibmpv || needsAudioDecoder)) {
            let lifetime = recordProgress ? nil : tracking.map(StreamLease.init)
            openWithLibmpv(source, startAt: startAt, lifetime: lifetime)
        } else {
            // AVKit guarantees 1× through 2×. Other rates depend on the ready item's capabilities.
            native.player.defaultRate = Float((1...2).contains(preferredSpeed) ? preferredSpeed : PlaybackSpeed.normal)
            native.open(source, startAt: Double(startAt) / 1_000)
        }
        if self.tracking != nil {
            let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.checkpoint(whilePlaying: true) }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func close() {
        if canChangePlaybackSpeed {
            preferredSpeed = playbackSpeed
        }
        checkpoint()
        releaseTicket()
        mkvChanges = nil
        mkv?.view?.stop()
        mkv = nil
        native.close()
        access = nil
        mediaID = UUID()
        didFinishPlayback = false
        isCatalogMusic = false
    }

    func changePlaybackSpeed(_ speed: Double) {
        guard canChangePlaybackSpeed, speed.isFinite else { return }
        let range = playbackSpeedRange
        let rate = min(max(speed, range.lowerBound), range.upperBound)
        if let mkv {
            objectWillChange.send()
            mkv.changeSpeed(rate)
            preferredSpeed = mkv.speed
        } else {
            changeNativePlaybackSpeed(rate)
            preferredSpeed = Double(native.player.defaultRate)
        }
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
                           startsPaused: native.player.timeControlStatus == .paused, initialSubtitle: url)
            native.close()
        }
    }

    private func openWithLibmpv(_ source: MediaSource, startAt: UInt64, lifetime: AnyObject? = nil,
                               startsPaused: Bool = false, initialSubtitle: URL? = nil) {
        let playback = MKVPlayback(source: source, startAt: startAt, options: playbackTracks,
                                   lifetime: lifetime, startsPaused: startsPaused,
                                   initialSubtitle: initialSubtitle, speed: preferredSpeed) { [weak self] preferences in
            guard let tracking = self?.tracking else { return }
            tracking.library.submit(.init(type: .setTrackPreferences, id: nil, ticket: tracking.ticket,
                                          trackPreferences: preferences))
        }
        mkv = playback
        var wasPaused = false
        var wasReady = false
        mkvChanges = playback.$status.sink { [weak self, weak playback] status in
            guard let self, self.mkv === playback else { return }
            if status.ready != wasReady {
                wasReady = status.ready
                self.objectWillChange.send()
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
        guard let tracking, progress.duration.isFinite, progress.duration > 0,
              progress.position.isFinite, progress.position >= 0 else { return }
        let duration = progress.duration * 1_000
        guard duration < Double(Int64.max) else { return }
        let position = min(progress.position * 1_000, duration)
        tracking.library.submit(LibraryRequest(
            type: tracking.music ? .musicProgress : .progress, id: nil,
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
