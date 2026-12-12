import Foundation

struct AudiobookChapter: Decodable, Identifiable {
    let title: String
    let startMs: UInt64
    let endMs: UInt64

    var id: UInt64 { startMs }
    var durationMs: Int64 { endMs >= startMs ? Int64(endMs - startMs) : 0 }
}

struct AudiobookPerson: Decodable, Identifiable {
    let id: Int64
    let name: String
}

struct AudiobookCandidate: Decodable, Identifiable {
    let id: String
    let title: String
    let authors: String
    let year: Int?
}

struct AudiobookCandidates: Decodable {
    let bookId: Int64
    let candidates: [AudiobookCandidate]
}

struct AudiobookDetail: Decodable {
    let id: Int64
    let title: String
    let authors: [AudiobookPerson]
    let narrators: [AudiobookPerson]
    let seriesId: Int64
    let series: String
    let seriesPosition: Double?
    let year: Int?
    let publisher: String
    let language: String
    let description: String
    let durationMs: Int64
    let positionMs: Int64
    let finished: Bool
    let drm: Bool
    let posterFull: String
    let chapters: [AudiobookChapter]
    let candidates: [AudiobookCandidate]
}

struct AudiobookGroup: Decodable {
    struct Book: Decodable, Identifiable {
        let id: Int64
        let title: String
        let poster: String
        let durationMs: Int64
        let finished: Bool
    }

    let id: Int64
    let title: String
    let books: [Book]
    let biography: String?
    let image: String?
}

struct AudiobookTicket: Decodable {
    struct Part: Decodable {
        let url: String
        let isNetwork: Bool
        let startMs: UInt64
        let durationMs: UInt64
    }

    let bookId: Int64
    let title: String
    let authors: String
    let poster: String
    let durationMs: UInt64
    let positionMs: UInt64
    let speed: Double?
    let chapters: [AudiobookChapter]
    let files: [Part]

    func part(at position: UInt64) -> Int? {
        files.lastIndex { $0.startMs <= position } ?? files.indices.first
    }
}

struct AudiobookPreferences: Equatable {
    static let speeds = [0.8, 1, 1.2, 1.5, 1.8, 2]
    static let backIntervals = [5, 10, 15, 30, 60]
    static let forwardIntervals = [10, 15, 30, 60, 120]

    private static let speedKey = "AudiobookDefaultSpeed"
    private static let backKey = "AudiobookSkipBack"
    private static let forwardKey = "AudiobookSkipForward"

    var defaultSpeed: Double
    var skipBack: Int
    var skipForward: Int

    init(defaults: UserDefaults) {
        let speed = defaults.double(forKey: Self.speedKey)
        let back = defaults.integer(forKey: Self.backKey)
        let forward = defaults.integer(forKey: Self.forwardKey)
        defaultSpeed = Self.speeds.contains(speed) ? speed : 1
        skipBack = Self.backIntervals.contains(back) ? back : 15
        skipForward = Self.forwardIntervals.contains(forward) ? forward : 30
    }

    func save(to defaults: UserDefaults) {
        defaults.set(defaultSpeed, forKey: Self.speedKey)
        defaults.set(skipBack, forKey: Self.backKey)
        defaults.set(skipForward, forKey: Self.forwardKey)
    }
}
