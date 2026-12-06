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
    private var mkvChanges: AnyCancellable?
    private var timer: Timer?
    private var access: SecurityScopedGrant?
    private var tracking: Tracking?

    struct Tracking {
        let ticket: UInt64
        let library: RustLibrary
    }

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

    init() {
        nativeChanges = native.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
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
                self.save(Progress(position: progress.position, duration: progress.duration, paused: true, ended: true))
            }
    }

    func open(_ source: MediaSource, startAt: UInt64 = 0, tracking: Tracking? = nil,
              access: SecurityScopedGrant? = nil, subtitles: [String] = [], recordProgress: Bool = true) {
        close()
        self.tracking = recordProgress ? tracking : nil
        self.access = access
        if source.url.scheme == "coyotl" || (source.url.isFileURL && source.url.pathExtension.lowercased() == "mkv") {
            let lifetime = recordProgress ? nil : tracking.map(StreamLease.init)
            let playback = MKVPlayback(source: source, startAt: startAt, subtitles: subtitles, lifetime: lifetime)
            mkv = playback
            var wasPaused = false
            mkvChanges = playback.$status.sink { [weak self, weak playback] status in
                guard let self, self.mkv === playback, status.ready else { return }
                let paused = status.paused && !wasPaused
                wasPaused = status.paused
                guard paused || status.ended else { return }
                self.save(Progress(position: status.position, duration: status.duration,
                                   paused: status.paused, ended: status.ended))
            }
        } else {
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
        checkpoint()
        releaseTicket()
        mkvChanges = nil
        mkv?.view?.stop()
        mkv = nil
        native.close()
        access = nil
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

    private func checkpoint(whilePlaying: Bool = false) {
        guard let progress = currentProgress(), !whilePlaying || !progress.paused else { return }
        save(progress)
    }

    private func save(_ progress: Progress) {
        guard let tracking, progress.duration.isFinite, progress.duration > 0,
              progress.position.isFinite, progress.position >= 0 else { return }
        let duration = progress.duration * 1_000
        guard duration < Double(Int64.max) else { return }
        let position = min(progress.position * 1_000, duration)
        tracking.library.submit(LibraryRequest(
            type: .progress, id: nil, ticket: tracking.ticket, positionMs: UInt64(position),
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
