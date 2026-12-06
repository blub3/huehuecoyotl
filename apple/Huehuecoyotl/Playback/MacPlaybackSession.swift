import Combine
import HuehuecoyotlPlayback

@MainActor
final class MacPlaybackSession: ObservableObject {
    let native = PlaybackSession()
    @Published private(set) var mkv: MKVPlayback?
    private var nativeChanges: AnyCancellable?

    var source: MediaSource? { mkv?.source ?? native.state.source }

    init() {
        nativeChanges = native.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func open(_ source: MediaSource) {
        stopMKV()
        if source.url.isFileURL, source.url.pathExtension.lowercased() == "mkv" {
            native.close()
            mkv = MKVPlayback(source: source)
        } else {
            native.open(source)
        }
    }

    func close() {
        stopMKV()
        native.close()
    }

    private func stopMKV() {
        mkv?.view?.stop()
        mkv = nil
    }
}
