import Foundation
import HuehuecoyotlPlayback
import SwiftUI

enum ReplayGainMode: String, CaseIterable {
    case off = "no"
    case track, album

    var title: LocalizedStringKey {
        switch self {
        case .off: "Off"
        case .track: "Track"
        case .album: "Album"
        }
    }
}

struct MusicAudioPreferences: Equatable {
    var bitPerfect = false
    var replayGain = ReplayGainMode.off
    // An empty UID follows the system output instead of pinning one device.
    var deviceUID = ""
}

@MainActor
final class CatalogMusicPlayback: ObservableObject {
    struct Status: Equatable {
        var position = 0.0
        var duration = 0.0
        var ready = false
        var paused = false
        var buffering = false
        var ended = false
        var failure: String?

        var isPlaying: Bool { ready && !paused && !buffering && !ended && failure == nil }
    }

    struct SignalPath: Equatable {
        let sourceRate: Int64
        let sourceChannels: Int64
        let outputRate: Int64
        let outputChannels: Int64
        let exclusive: Bool
        let formatMatches: Bool
        let usingDefaultFallback: Bool
        let unavailable: Bool
        let deviceUID: String?
        let deviceName: String?

        init(_ signal: CoyotlMusicSignal, deviceUID: String?, deviceName: String?) {
            sourceRate = signal.sourceRate
            sourceChannels = signal.sourceChannels
            outputRate = signal.outputRate
            outputChannels = signal.outputChannels
            exclusive = signal.exclusive
            formatMatches = signal.formatMatches
            usingDefaultFallback = signal.usingDefaultFallback
            unavailable = signal.unavailable
            self.deviceUID = deviceUID
            self.deviceName = deviceName
        }
    }

    private final class TicketLease {
        let ticket: MusicTicket
        let library: RustLibrary

        init(_ ticket: MusicTicket, library: RustLibrary) {
            self.ticket = ticket
            self.library = library
        }

        deinit {
            library.submit(.init(type: .releaseTicket, id: nil, ticket: ticket.ticket))
        }
    }

    private struct Entry {
        let id: Int64
        let source: MediaSource
        let lease: TicketLease

        var ticket: MusicTicket { lease.ticket }
    }

    @Published private(set) var status = Status()
    @Published private(set) var signalPath: SignalPath?
    @Published private(set) var audioPreferences: MusicAudioPreferences
    @Published private(set) var speed: Double
    @Published private(set) var volume: Double
    @Published private var current: Entry?
    private var following: Entry?
    private var completedCurrent = false
    private let output: CoyotlMusicOutput
    private let library: RustLibrary

    var source: MediaSource? { current?.source }
    var effectiveSpeed: Double { audioPreferences.bitPerfect ? PlaybackSpeed.normal : speed }
    var effectiveVolume: Double { audioPreferences.bitPerfect ? 100 : volume }
    var onAdvance: ((MusicTicket) -> Void)?
    var onEnd: (() -> Void)?

    init(track: MusicTicket, next: MusicTicket?, startAt: UInt64, library: RustLibrary,
         speed: Double, volume: Double, audioPreferences: MusicAudioPreferences, captureURL: URL?) {
        self.library = library
        self.speed = speed
        self.volume = volume
        self.audioPreferences = audioPreferences
        output = CoyotlMusicOutput(capture: captureURL)
        output.started = { [weak self] id in self?.started(id) }
        output.finished = { [weak self] id, completed, error in
            self?.finished(id, completed: completed, error: error)
        }
        output.status = { [weak self] position, duration, ready, paused, buffering in
            guard let self, !self.completedCurrent, self.status.failure == nil else { return }
            let updated = Status(position: position.isFinite ? max(0, position) : 0,
                                 duration: duration.isFinite ? max(0, duration) : 0,
                                 ready: ready, paused: paused, buffering: buffering)
            if updated != self.status {
                let pausing = updated.ready && updated.paused && !self.status.paused
                self.status = updated
                if pausing { self.checkpoint() }
            }
        }
        output.signalChanged = { [weak self] signal, uid, name in
            guard let self else { return }
            let path = signal.outputRate > 0 || signal.unavailable
                ? SignalPath(signal, deviceUID: uid, deviceName: name) : nil
            if self.signalPath != path { self.signalPath = path }
        }
        applyAudioPreferences()

        current = load(track, append: false, startAt: startAt)
        guard current != nil else {
            if let next { library.submit(.init(type: .releaseTicket, id: nil, ticket: next.ticket)) }
            status.failure = output.failure ?? String(localized: "The music track could not be opened.")
            return
        }
        if let next { following = load(next, append: true, startAt: 0) }
        output.setPlaybackPaused(false)
    }

    func updateAudioPreferences(_ preferences: MusicAudioPreferences) {
        if audioPreferences.bitPerfect != preferences.bitPerfect || audioPreferences.deviceUID != preferences.deviceUID {
            signalPath = nil
        }
        audioPreferences = preferences
        applyAudioPreferences()
    }

    private func applyAudioPreferences() {
        output.configure(bitPerfect: audioPreferences.bitPerfect, replayGain: audioPreferences.replayGain.rawValue,
                         rate: speed, volume: volume, deviceUID: audioPreferences.deviceUID)
    }

    func refreshAudioRoute() {
        output.refreshAudioRoute()
    }

    func replaceFollowing(_ track: MusicTicket?, for ticket: UInt64) {
        discardFollowing()
        guard current?.ticket.ticket == ticket, !completedCurrent, status.failure == nil else {
            if let track { library.submit(.init(type: .releaseTicket, id: nil, ticket: track.ticket)) }
            return
        }
        if let track { following = load(track, append: true, startAt: 0) }
    }

    // Queue edits invalidate the prepared successor before the Rust queue is changed.
    // If mpv has started it already, report the transition first so the edit follows it.
    func discardFollowing() {
        guard following != nil else { return }
        let retained = output.discardUpcoming()
        output.poll()
        if let following, following.id == retained {
            advance(to: following)
        } else {
            following = nil
            finishIfNoSuccessor()
        }
    }

    func togglePlayback() {
        guard !status.ended, signalPath?.unavailable != true else { return }
        output.setPlaybackPaused(!status.paused)
    }

    func seek(to position: Double) {
        output.seek(toSeconds: position)
    }

    func changeSpeed(_ speed: Double) {
        guard !audioPreferences.bitPerfect else { return }
        self.speed = speed
        output.setPlaybackRate(speed)
    }

    func changeVolume(_ volume: Double) {
        guard !audioPreferences.bitPerfect else { return }
        self.volume = min(max(volume, 0), 100)
        output.setVolumePercent(self.volume)
    }

    func checkpoint(whilePlaying: Bool = false) {
        guard let current, !completedCurrent, status.ready, !whilePlaying || status.isPlaying else { return }
        record(current, completed: false)
    }

    func close() {
        checkpoint()
        output.stop()
        current = nil
        following = nil
    }

    private func load(_ ticket: MusicTicket, append: Bool, startAt: UInt64) -> Entry? {
        let lease = TicketLease(ticket, library: library)
        let source = ticket.isNetwork
            ? MediaSource(catalogStream: ticket.url, title: ticket.entry.title)
            : MediaSource(fileURL: URL(fileURLWithPath: ticket.url), title: ticket.entry.title)
        guard let source else { return nil }
        let id = output.load(source.url, append: append, startAt: startAt)
        guard id >= 0 else { return nil }
        return Entry(id: id, source: source, lease: lease)
    }

    private func started(_ id: Int64) {
        if let following, following.id == id { advance(to: following) }
    }

    private func advance(to next: Entry) {
        if let current, !completedCurrent { record(current, completed: true) }
        current = next
        following = nil
        completedCurrent = false
        status = Status()
        signalPath = nil
        _ = output.discardUpcoming()
        onAdvance?(next.ticket)
    }

    private func finished(_ id: Int64, completed: Bool, error: String?) {
        guard let current, current.id == id, !completedCurrent else { return }
        if completed {
            record(current, completed: true)
            completedCurrent = true
            finishIfNoSuccessor()
        } else if let error {
            status.failure = error
            status.ready = false
            _ = output.discardUpcoming()
            following = nil
        }
    }

    private func finishIfNoSuccessor() {
        guard completedCurrent, following == nil, !status.ended else { return }
        status.ended = true
        onEnd?()
    }

    private func record(_ entry: Entry, completed: Bool) {
        let duration = status.duration > 0 ? status.duration * 1_000 : Double(entry.ticket.entry.durationMs)
        guard duration.isFinite, duration > 0, duration < Double(Int64.max), status.position.isFinite else { return }
        let position = completed ? duration : min(status.position * 1_000, duration)
        library.submit(.init(type: .musicProgress, id: nil, ticket: entry.ticket.ticket,
                             positionMs: UInt64(position), durationMs: UInt64(duration)))
    }
}

struct CatalogMusicControls: View {
    @ObservedObject var playback: CatalogMusicPlayback
    @ObservedObject var session: MacPlaybackSession
    let togglePlayback: () -> Void
    @State private var seeking = false
    @State private var seekPosition = 0.0

    var body: some View {
        let status = playback.status
        let duration = status.duration
        VStack(spacing: 16) {
            if !status.ended && (!status.ready || status.buffering) {
                ProgressView(status.buffering ? "Buffering…" : "Opening track…")
                    .controlSize(.small)
            }
            if duration > 0, duration.isFinite {
                let position = seeking ? min(seekPosition, duration) : min(status.position, duration)
                Slider(value: Binding(
                    get: { position },
                    set: { newValue in
                        seekPosition = newValue
                        if !seeking { playback.seek(to: newValue) }
                    }
                ), in: 0...duration, onEditingChanged: { editing in
                    if editing {
                        seekPosition = status.position
                    } else {
                        playback.seek(to: min(seekPosition, duration))
                    }
                    seeking = editing
                })
                .accessibilityLabel("Track Position")
                .disabled(status.ended)
                HStack {
                    MusicDuration(milliseconds: Int64(position * 1_000))
                    Spacer()
                    MusicDuration(milliseconds: Int64(duration * 1_000))
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                Button(action: togglePlayback) {
                    Label(status.isPlaying ? "Pause" : "Play", systemImage: status.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled((!status.ready && !status.ended) || playback.signalPath?.unavailable == true)
                PlaybackSpeedMenu(speed: playback.effectiveSpeed) { session.changePlaybackSpeed($0) }
                    .disabled(!session.canChangePlaybackSpeed || status.ended)
                Label("Volume", systemImage: "speaker.wave.2")
                    .labelStyle(.iconOnly)
                Slider(value: Binding(
                    get: { playback.effectiveVolume },
                    set: { playback.changeVolume($0) }
                ), in: 0...100)
                .frame(maxWidth: 140)
                .accessibilityLabel("Volume")
                .disabled(playback.audioPreferences.bitPerfect)
            }
            if let path = playback.signalPath, !status.ended {
                MusicSignalDetails(path: path, preferences: playback.audioPreferences)
            }
        }
        .frame(maxWidth: 520)
        .padding(24)
        .onChange(of: session.mediaID) { _ in seeking = false }
    }
}

struct MusicSignalDetails: View {
    let path: CatalogMusicPlayback.SignalPath
    let preferences: MusicAudioPreferences

    var body: some View {
        VStack(spacing: 4) {
            if let deviceName = path.deviceName {
                Text(deviceName)
            }
            if path.unavailable {
                Label("Audio Output Unavailable", systemImage: "speaker.slash")
            } else if path.exclusive && path.formatMatches {
                Label("Exclusive Output · Bit-perfect", systemImage: "checkmark.circle")
            } else if path.exclusive {
                Label("Exclusive Output · Converted", systemImage: "waveform")
            } else if path.usingDefaultFallback {
                Label("Shared Output · Using System Default", systemImage: "speaker.wave.2")
            } else if preferences.bitPerfect {
                Label("Shared Output · Exclusive Access Unavailable", systemImage: "speaker.wave.2")
            } else {
                Label("Shared Output", systemImage: "speaker.wave.2")
            }
            if path.sourceRate > 0, path.outputRate > 0 {
                Text("Source \(path.sourceRate) Hz, \(path.sourceChannels) ch · Output \(path.outputRate) Hz, \(path.outputChannels) ch")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
