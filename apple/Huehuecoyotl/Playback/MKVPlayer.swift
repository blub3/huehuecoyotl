import HuehuecoyotlPlayback
import SwiftUI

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
    private let subtitles: [String]
    private let lifetime: AnyObject?
    let id = UUID()
    weak var view: CoyotlMKVView?
    @Published private(set) var status = Status()

    init(source: MediaSource, startAt: UInt64, subtitles: [String], lifetime: AnyObject?) {
        self.source = source
        self.startAt = startAt
        self.subtitles = subtitles
        self.lifetime = lifetime
    }

    func makeView() -> CoyotlMKVView {
        let view = CoyotlMKVView(url: source.url, startAtMilliseconds: startAt,
                                subtitles: subtitles, lifetime: lifetime) { [weak self] ready, paused, ended, position, duration, volume, error in
            guard let self else { return }
            let status = Status(ready: ready, paused: paused, ended: ended, position: position,
                                duration: duration, volume: volume, error: error)
            if self.status != status {
                self.status = status
            }
        }
        self.view = view
        return view
    }
}

struct MKVPlayer: View {
    @ObservedObject var playback: MKVPlayback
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
            controls
                .padding()
                .disabled(!playback.status.ready)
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
                Spacer()
                Button { playback.view?.cycleAudio() } label: {
                    Label("Next Audio Track", systemImage: "waveform").labelStyle(.iconOnly)
                }
                Button { playback.view?.cycleSubtitles() } label: {
                    Label("Next Subtitle Track", systemImage: "captions.bubble").labelStyle(.iconOnly)
                }
                Slider(value: Binding(
                    get: { min(100, status.volume) },
                    set: { playback.view?.changeVolume($0) }
                ), in: 0...100)
                .accessibilityLabel("Volume")
                .frame(width: 92)
                Button { playback.view?.window?.toggleFullScreen(nil) } label: {
                    Label("Toggle Full Screen", systemImage: "arrow.up.left.and.arrow.down.right").labelStyle(.iconOnly)
                }
            }
        }
        .buttonStyle(.borderless)
    }

    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "–:––" }
        return Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

private struct MKVVideo: NSViewRepresentable {
    let playback: MKVPlayback

    func makeNSView(context: Context) -> CoyotlMKVView {
        playback.makeView()
    }

    func updateNSView(_ view: CoyotlMKVView, context: Context) {}

    static func dismantleNSView(_ view: CoyotlMKVView, coordinator: ()) {
        view.stop()
    }
}
