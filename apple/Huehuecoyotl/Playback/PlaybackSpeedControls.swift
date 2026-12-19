import SwiftUI

enum PlaybackSpeed {
    static let normal = 1.0
    static let step = 0.25
    static let range = 0.25...4.0
    private static let presets = [0.5, 0.75, normal, 1.25, 1.5, 2.0]

    static func choices(current: Double, in range: ClosedRange<Double>) -> [Double] {
        let rates = presets.contains(current) ? presets : (presets + [current]).sorted()
        return rates.filter(range.contains)
    }

    static func multiplier(_ speed: Double) -> String {
        "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    static func title(_ speed: Double) -> String {
        speed == normal ? String(localized: "Normal (1×)") : multiplier(speed)
    }
}

struct PlaybackSpeedMenu: View {
    let speed: Double
    let select: (Double) -> Void

    var body: some View {
        Menu {
            Picker("Playback Speed", selection: Binding(get: { speed }, set: select)) {
                ForEach(PlaybackSpeed.choices(current: speed, in: PlaybackSpeed.range), id: \.self) { rate in
                    Text(PlaybackSpeed.title(rate)).tag(rate)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(PlaybackSpeed.multiplier(speed)).monospacedDigit()
        }
        .accessibilityLabel("Playback Speed")
        .accessibilityValue(PlaybackSpeed.multiplier(speed))
        .help("Playback Speed")
    }
}

struct PlaybackSpeedCommands: Commands {
    let session: MacPlaybackSession

    var body: some Commands {
        CommandMenu("Playback") {
            PlaybackSpeedCommandItems(session: session)
            LibraryPlaybackMenuItems()
        }
    }
}

private struct PlaybackSpeedCommandItems: View {
    @ObservedObject var session: MacPlaybackSession

    var body: some View {
        let speed = session.playbackSpeed
        let range = session.playbackSpeedRange
        Button("Slower") { session.changePlaybackSpeed(session.playbackSpeed - PlaybackSpeed.step) }
            .keyboardShortcut("[")
            .disabled(!session.canChangePlaybackSpeed || speed <= range.lowerBound)
        Button("Faster") { session.changePlaybackSpeed(session.playbackSpeed + PlaybackSpeed.step) }
            .keyboardShortcut("]")
            .disabled(!session.canChangePlaybackSpeed || speed >= range.upperBound)
        Button("Normal Speed") { session.changePlaybackSpeed(PlaybackSpeed.normal) }
            .disabled(!session.canChangePlaybackSpeed || speed == PlaybackSpeed.normal)
    }
}
