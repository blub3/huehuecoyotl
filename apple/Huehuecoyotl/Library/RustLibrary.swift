import Foundation

struct LibrarySource: Decodable, Identifiable {
    let id: Int64
    let name: String
    let root: String
    let files: Int
    let scanning: Bool
    let online: Bool
}

struct LibraryItem: Decodable, Identifiable {
    let id: Int64
    let title: String
    let year: Int?
    let onDisk: Bool
    let watched: Bool
    let unwatched: Int
}

struct RecentVideo: Decodable, Identifiable {
    let id: Int64
    let title: String
    let path: String
    let positionMs: UInt64
    let durationMs: UInt64
}

struct LibraryEvent: Decodable {
    enum Kind: String, Decodable {
        case sources, page, playback, scan, changed, error
        case continueWatching = "continue_watching"
        case watchStateChanged = "watch_state_changed"
    }

    let type: Kind
    let requestId: UInt64?
    let sources: [LibrarySource]?
    let items: [LibraryItem]?
    let recent: [RecentVideo]?
    let total: Int?
    let offset: Int?
    let path: String?
    let ticket: UInt64?
    let resumeMs: UInt64?
    let sourceId: Int64?
    let running: Bool?
    let message: String?
}

struct LibraryRequest: Encodable {
    enum Kind: String, Encodable {
        case sources, browse, play, rescan, progress
        case addFolder = "add_folder"
        case removeFolder = "remove_folder"
        case openPath = "open_path"
        case continueWatching = "continue_watching"
        case setWatched = "set_watched"
        case releaseTicket = "release_ticket"
    }

    enum ProgressState: String, Encodable {
        case playing, paused, ended
    }

    let type: Kind
    let id: UInt64?
    var path: String?
    var sourceId: Int64?
    var itemId: Int64?
    var kind: String?
    var offset: Int?
    var watched: Bool?
    var ticket: UInt64?
    var positionMs: UInt64?
    var durationMs: UInt64?
    var state: ProgressState?
}

// All native handle access takes place on the serial queue. The receiver
// forwards owned event copies through a thread-safe AsyncStream continuation.
final class RustLibrary: @unchecked Sendable {
    let events: AsyncStream<Data>

    private let queue = DispatchQueue(label: "io.github.blub3.Huehuecoyotl.Library")
    private var core: OpaquePointer?

    init(directory: URL, language: String) {
        let (events, continuation) = AsyncStream<Data>.makeStream()
        self.events = events
        queue.async {
            let context = Unmanaged.passRetained(Receiver(continuation)).toOpaque()
            self.core = coyotl_apple_open(directory.path, language, context, { context, bytes, count in
                guard let context, let bytes else { return }
                let receiver = Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
                receiver.continuation.yield(Data(bytes: bytes, count: count))
            }, { context in
                guard let context else { return }
                let receiver = Unmanaged<Receiver>.fromOpaque(context).takeRetainedValue()
                receiver.continuation.finish()
            })
        }
    }

    func submit(_ request: LibraryRequest) {
        queue.async {
            guard let core = self.core else { return }
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            if let bytes = try? encoder.encode(request) {
                _ = coyotl_apple_request(core, String(decoding: bytes, as: UTF8.self))
            }
        }
    }

    func flush() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                if let core = self.core {
                    _ = coyotl_apple_flush(core)
                }
                continuation.resume()
            }
        }
    }

    deinit {
        // Enqueued operations retain self, so the handle can only be destroyed
        // after any outstanding call has returned.
        if let core {
            coyotl_apple_close(core)
        }
    }

    private final class Receiver {
        let continuation: AsyncStream<Data>.Continuation

        init(_ continuation: AsyncStream<Data>.Continuation) {
            self.continuation = continuation
        }
    }
}
