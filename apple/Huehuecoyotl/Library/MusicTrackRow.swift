import SwiftUI

struct MusicTrackRow<Actions: View>: View {
    enum Playback {
        case playing, paused

        init?(status: CatalogMusicPlayback.Status?) {
            guard let status, status.ready, !status.ended, status.failure == nil else { return nil }
            if status.paused { self = .paused }
            else if status.isPlaying { self = .playing }
            else { return nil }
        }

        var title: LocalizedStringKey { self == .playing ? "Playing" : "Paused" }
        var symbol: String { self == .playing ? "waveform" : "pause.fill" }
    }

    let identifier: String
    let title: String
    var subtitle = ""
    var number: Int? = nil
    var artwork: String? = nil
    let durationMs: Int64
    var format = ""
    var playback: Playback? = nil
    var highlighted = false
    let canPlay: Bool
    let play: () -> Void
    @ViewBuilder let actions: () -> Actions

    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Button(action: play) {
                HStack(spacing: 10) {
                    leading
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(title)
                                .fontWeight(playback != nil || highlighted ? .semibold : .regular)
                            if let playback {
                                Text(playback.title)
                                    .font(.caption.weight(.medium))
                            }
                        }
                        .foregroundStyle(playback == nil ? Color.primary : Color.accentColor)
                        if !subtitle.isEmpty {
                            Text(subtitle).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 3) {
                        MusicDuration(milliseconds: durationMs)
                        if !format.isEmpty {
                            Text(format).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
                .background {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(playback != nil ? Color.accentColor.opacity(0.14)
                              : hovering && canPlay ? Color.primary.opacity(0.07) : Color.clear)
                }
                .overlay {
                    if focused {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!canPlay)
            .focusable(canPlay)
            .focused($focused)
            .keyboardShortcut(focused && canPlay ? KeyboardShortcut(.return, modifiers: []) : nil)
            .onHover { hovering = $0 }
            .accessibilityHint("Play this track")
            .accessibilityIdentifier("music-track-play-\(identifier)")

            Menu(content: actions) {
                Label("More Actions for \(title)", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("music-track-actions-\(identifier)")
        }
        .contextMenu(menuItems: actions)
    }

    private var leading: some View {
        ZStack {
            if let artwork {
                LibraryArtwork(path: artwork, symbol: "music.note", width: 40, height: 40)
            }
            if let playback {
                cue(playback.symbol)
            } else if (hovering || focused) && canPlay {
                cue("play.fill")
            } else if let number {
                Text(number > 0 ? number.formatted() : "—").monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: artwork == nil ? 24 : 40)
    }

    private func cue(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(artwork == nil ? Color.accentColor : Color.white)
            .padding(artwork == nil ? 0 : 4)
            .background(artwork == nil ? Color.clear : Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
    }
}
