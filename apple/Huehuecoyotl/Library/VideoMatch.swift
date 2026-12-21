import Foundation

enum VideoMatchKind: String, Codable, CaseIterable {
    case movie, show

    var title: String {
        switch self {
        case .movie: return String(localized: "Movie")
        case .show: return String(localized: "TV Show")
        }
    }

    var symbol: String { self == .movie ? "film" : "tv" }
}

struct VideoMatchCandidate: Decodable, Equatable {
    let id: String
    let kind: VideoMatchKind
    let title: String
    let year: Int?
    let overview: String
    let image: String
    let current: Bool

    var key: String { "\(kind.rawValue)-\(id)" }

    var posterURL: URL? {
        guard let url = URL(string: image), url.scheme == "https", url.host == "image.tmdb.org" else { return nil }
        return url
    }
}

struct VideoMatchSearch: Decodable {
    struct Current: Decodable {
        let title: String
        let year: Int?
        let state: String
        let locked: Bool
    }

    let current: Current
    let candidates: [VideoMatchCandidate]
}

struct VideoMatchPreview: Decodable, Equatable {
    enum Change: String, Decodable {
        case none, toShow, toMovie
    }

    struct File: Decodable, Equatable, Identifiable {
        let fileId: Int64
        let name: String
        let fixed: Bool
        let on: Bool
        let season: Int?
        let episode: Int?
        var id: Int64 { fileId }
    }

    let change: Change
    let merge: String?
    let missing: [String]?
    let files: [File]
}

struct LibraryMatchChoice: Encodable {
    struct File: Encodable {
        let fileId: Int64
        var season: Int?
        var episode: Int?
    }

    let id: String
    let kind: String
    var files: [File] = []
    var reviewRevision: Int64?
}

struct LibraryMatchOutcome: Decodable {
    enum Result: String, Decodable {
        case unchanged, newly, changed, review, notFound, locked
    }

    let newItemId: Int64
    let result: Result?
}

enum LibraryMatchReply: Decodable {
    case search(VideoMatchSearch)
    case preview(VideoMatchPreview)
    case musicSearch(MusicMatchSearch)
    case albumPreview(AlbumMatchPreview)
    case choose(LibraryMatchOutcome)
    case again(LibraryMatchOutcome)

    private enum Key: CodingKey { case action, data }
    private enum DataKey: CodingKey { case itemKind }
    private enum Action: String, Decodable { case search, preview, choose, again }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        let action = try values.decode(Action.self, forKey: .action)
        let data = try values.nestedContainer(keyedBy: DataKey.self, forKey: .data)
        let itemKind = try data.decodeIfPresent(String.self, forKey: .itemKind)
        let musicKind = itemKind.flatMap(MusicMatchKind.init(rawValue:))
        switch action {
        case .search:
            self = musicKind != nil ? .musicSearch(try values.decode(MusicMatchSearch.self, forKey: .data))
                                    : .search(try values.decode(VideoMatchSearch.self, forKey: .data))
        case .preview:
            self = musicKind == .album ? .albumPreview(try values.decode(AlbumMatchPreview.self, forKey: .data))
                                       : .preview(try values.decode(VideoMatchPreview.self, forKey: .data))
        case .choose: self = .choose(try values.decode(LibraryMatchOutcome.self, forKey: .data))
        case .again: self = .again(try values.decode(LibraryMatchOutcome.self, forKey: .data))
        }
    }
}

struct LibraryMatchPending {
    let id: UInt64
    let action: LibraryRequest.Kind
}

struct VideoMatchFlow {
    let item: LibraryItem
    var pending: LibraryMatchPending?
    var search: VideoMatchSearch?
    var candidate: VideoMatchCandidate?
    var preview: VideoMatchPreview?
    var completedID: Int64?
    var message: String?
    var error: String?

    var isUpdating: Bool {
        pending?.action == .matchChoose || pending?.action == .matchAgain
    }
}
