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

    struct Information {
        let artist: String
        let release: String
        let format: String
        var availability: LocalizedStringKey? = nil
        var showRelease: (() -> Void)? = nil
    }

    let identifier: String
    let title: String
    var subtitle = ""
    var number: Int? = nil
    var artwork: String? = nil
    let durationMs: Int64
    var format = ""
    var playback: Playback? = nil
    var information: Information? = nil
    var expandedTrack: Binding<String?>? = nil
    let canPlay: Bool
    let play: () -> Void
    @ViewBuilder let actions: () -> Actions

    @Environment(\.libraryScrollPosition) private var scrollPosition
    @State private var hovering = false
    @FocusState private var focused: Bool

    private var showsInformation: Bool { expandedTrack?.wrappedValue == identifier }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            controls
            if let information, showsInformation {
                informationPanel(information)
                    .onExitCommand { setInformation(nil) }
            }
        }
        .onAppear {
            if expandedTrack?.wrappedValue == nil, scrollPosition?.expandedMusicTrack == identifier {
                expandedTrack?.wrappedValue = identifier
            }
        }
    }

    private func setInformation(_ identifier: String?) {
        expandedTrack?.wrappedValue = identifier
        scrollPosition?.expandedMusicTrack = identifier
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button(action: play) {
                HStack(spacing: 10) {
                    leading
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(title)
                                .fontWeight(playback != nil ? .semibold : .regular)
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

            Menu(content: menuActions) {
                Label("More Actions for \(title)", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("music-track-actions-\(identifier)")
        }
        .contextMenu(menuItems: menuActions)
    }

    @ViewBuilder
    private func menuActions() -> some View {
        actions()
        if information != nil, expandedTrack != nil {
            Divider()
            Button {
                setInformation(showsInformation ? nil : identifier)
            } label: {
                if showsInformation { Text("Hide Track Information") }
                else { Text("Track Information…") }
            }
        }
    }

    private func informationPanel(_ information: Information) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Track Information").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { setInformation(nil) } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close Track Information")
            }
            Text(title).fontWeight(.semibold)
            HStack {
                if !information.artist.isEmpty { Text(information.artist) }
                MusicDuration(milliseconds: durationMs)
            }
            .foregroundStyle(.secondary)
            if let showRelease = information.showRelease {
                Button(information.release.isEmpty ? String(localized: "Show Release") : information.release,
                       action: showRelease)
                    .buttonStyle(.link)
            } else if !information.release.isEmpty {
                Text(information.release)
            }
            if !information.format.isEmpty { Text(information.format).foregroundStyle(.secondary) }
            if let availability = information.availability { Text(availability).foregroundStyle(.secondary) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("music-track-information-\(identifier)")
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
