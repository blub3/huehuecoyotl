import AVKit
import HuehuecoyotlPlayback
import SwiftUI

struct PlayerWindow: View {
    @ObservedObject var session: MacPlaybackSession
    let openFile: () -> Void
    let openURL: () -> Void

    var body: some View {
        Group {
            if let mkv = session.mkv {
                MKVPlayer(playback: mkv).id(mkv.id)
            } else {
                switch session.native.state {
                case .idle:
                    welcome
                case .loading, .ready:
                    NativePlayerView(player: session.native.player)
                        .overlay {
                            if case .loading = session.native.state {
                                ProgressView("Opening media…")
                                    .padding()
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                                    .allowsHitTesting(false)
                            }
                        }
                case .failed(let source, let message):
                    playbackError(title: source.title, message: message)
                }
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle(session.source?.title ?? "Huehuecoyotl")
        .toolbar {
            if session.source != nil {
                Button(action: openFile) {
                    Label("Open File…", systemImage: "folder")
                }
                Button(action: openURL) {
                    Label("Open URL…", systemImage: "link")
                }
                Button {
                    session.close()
                } label: {
                    Label("Close Media", systemImage: "eject")
                }
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 108, height: 108)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Huehuecoyotl")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Play a video, an audio file, or an HTTPS stream.")
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("Open File…", action: openFile)
                    .buttonStyle(.borderedProminent)
                Button("Open URL…", action: openURL)
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(32)
    }

    private func playbackError(title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Couldn’t play \(title)")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
        .frame(maxWidth: 420)
        .padding(28)
    }
}

private struct NativePlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
    }
}
