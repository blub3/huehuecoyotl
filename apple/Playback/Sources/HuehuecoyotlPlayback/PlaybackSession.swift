import AVFoundation
import Combine
import Foundation
import OSLog

@MainActor
public final class PlaybackSession: ObservableObject {
    public enum State: Equatable, Sendable {
        case idle
        case loading(MediaSource)
        case ready(MediaSource)
        case failed(MediaSource, message: String)

        public var source: MediaSource? {
            switch self {
            case .idle: return nil
            case .loading(let source), .ready(let source), .failed(let source, _): return source
            }
        }
    }

    public let player = AVPlayer()
    @Published public private(set) var state: State = .idle

    private let logger = Logger(subsystem: "io.github.blub3.Huehuecoyotl", category: "Playback")
    private var statusObservation: AnyCancellable?
    private var failureObservation: AnyCancellable?
    private var fileAccess: SecurityScopedAccess?

    public init() {}

    public func open(_ source: MediaSource, startAt position: TimeInterval = 0, startsPaused: Bool = false) {
        removeCurrentItem()
        if source.url.isFileURL {
            fileAccess = SecurityScopedAccess(url: source.url)
        }

        let item = AVPlayerItem(url: source.url)
        state = .loading(source)
        player.replaceCurrentItem(with: item)

        statusObservation = item.publisher(for: \.status, options: [.initial, .new])
            .receive(on: DispatchQueue.main)
            .removeDuplicates()
            .sink { [weak self, weak item] status in
                guard let self, let item, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    guard case .loading = self.state else { return }
                    self.start(source, item: item, position: position, startsPaused: startsPaused)
                case .failed:
                    self.fail(source, error: item.error)
                default:
                    break
                }
            }

        failureObservation = NotificationCenter.default.publisher(
            for: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: item
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self, weak item] notification in
            guard let self, let item, self.player.currentItem === item else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self.fail(source, error: error ?? item.error)
        }

        if !startsPaused, !position.isFinite || position <= 0 {
            player.play()
        }
    }

    public func close() {
        removeCurrentItem()
        state = .idle
    }

    private func start(_ source: MediaSource, item: AVPlayerItem, position: TimeInterval, startsPaused: Bool) {
        let resume = position.isFinite && position > 0
        let duration = item.duration.seconds
        if resume, !duration.isFinite || position < duration {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 1_000),
                        toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] completed in
                Task { @MainActor in
                    guard let self, let item, self.player.currentItem === item else { return }
                    if completed {
                        self.ready(source, startPlayback: !startsPaused)
                    } else {
                        self.fail(source, message: String(localized: "Couldn’t seek to the saved position."))
                    }
                }
            }
        } else {
            ready(source, startPlayback: resume && !startsPaused)
        }
    }

    private func ready(_ source: MediaSource, startPlayback: Bool) {
        state = .ready(source)
        if startPlayback { player.play() }
        logger.info("Media is ready to play")
    }

    private func fail(_ source: MediaSource, error: Error?) {
        if let error = error as NSError? {
            logger.error("Playback failed (\(error.domain, privacy: .public), \(error.code, privacy: .public))")
        }
        fail(source, message: error?.localizedDescription ?? String(localized: "Playback failed."))
    }

    private func fail(_ source: MediaSource, message: String) {
        removeCurrentItem()
        state = .failed(source, message: message)
    }

    private func removeCurrentItem() {
        statusObservation = nil
        failureObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        fileAccess = nil
    }
}

private final class SecurityScopedAccess {
    private let url: URL

    init?(url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return nil }
        self.url = url
    }

    deinit {
        url.stopAccessingSecurityScopedResource()
    }
}
