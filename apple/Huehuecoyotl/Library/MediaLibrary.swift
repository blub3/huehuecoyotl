import Foundation
import HuehuecoyotlPlayback
import SwiftUI
import UniformTypeIdentifiers

enum CatalogSort: String, CaseIterable, Encodable {
    case title, added, year, artist, album, duration, quality, plays
}

enum CatalogFilter: String, CaseIterable, Encodable {
    case all, unwatched, saved, unread, finished
    case inProgress = "in_progress"
}

enum MusicFilter: String {
    case credited, hires, lossless, unplayed
}

/// One ordered prefix of a catalog query, shared by grids and season episode lists.
struct LibraryBatch<Item: Identifiable> {
    struct Contents {
        var items: [Item] = []
        var total = 0
        var nextOffset = 0
        var revision = 0

        mutating func append(_ batch: [Item], total: Int) {
            var ids = Set(items.map(\.id))
            items.append(contentsOf: batch.filter { ids.insert($0.id).inserted })
            self.total = total
            nextOffset = batch.isEmpty ? total : nextOffset + batch.count
        }
    }

    private struct Refresh {
        let target: Int
        var contents = Contents()
    }

    private(set) var contents = Contents()
    private(set) var requestID: UInt64?
    private(set) var error: String?
    private var refresh: Refresh?
    private var needsRefresh = false

    var canAppend: Bool { contents.nextOffset == 0 || contents.nextOffset < contents.total }
    var isLoading: Bool { requestID != nil }
    var shouldPrefetch: Bool { contents.nextOffset > 0 && canAppend && !isLoading && error == nil }

    mutating func restore(_ saved: Contents, revision: Int) {
        self = Self()
        contents = saved
        if saved.revision != revision { invalidate() }
    }

    mutating func invalidate() {
        if isLoading {
            needsRefresh = true
        } else {
            refresh = Refresh(target: max(1, contents.nextOffset))
        }
    }

    mutating func start(id: UInt64, retry: Bool = false) -> Int? {
        guard !isLoading, error == nil || retry, refresh != nil || canAppend else { return nil }
        error = nil
        requestID = id
        return refresh?.contents.nextOffset ?? contents.nextOffset
    }

    /// Returns true when the replacement prefix needs another request before it can be shown.
    mutating func receive(_ items: [Item], total: Int, id: UInt64, revision: Int) -> Bool {
        guard requestID == id else { return false }
        requestID = nil
        if needsRefresh {
            needsRefresh = false
            invalidate()
            return true
        }
        if var replacement = refresh {
            replacement.contents.append(items, total: total)
            if replacement.contents.nextOffset < min(replacement.target, total) {
                refresh = replacement
                return true
            }
            contents = replacement.contents
            refresh = nil
        } else {
            contents.append(items, total: total)
        }
        contents.revision = revision
        return false
    }

    mutating func fail(id: UInt64, message: String) {
        guard requestID == id else { return }
        requestID = nil
        if needsRefresh {
            needsRefresh = false
            invalidate()
        }
        error = message
    }
}

struct CatalogOptions: Equatable {
    var text = ""
    var sort = CatalogSort.title
    var filter = CatalogFilter.all
    var musicFilters: Set<MusicFilter> = []

    var terms: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var queryFilter: String {
        let flags = (filter == .all ? [] : [filter.rawValue]) + musicFilters.map(\.rawValue)
        return flags.sorted().joined(separator: "\n")
    }
}

@MainActor
final class MediaLibrary: ObservableObject {
    enum Collection: String {
        case movie, show, episode, album, artist, track, playlist, audiobook, author, narrator
        case bookSeries = "book_series"

        static let musicSections: [Self] = [.album, .artist, .track, .playlist]
        static let audiobookSections: [Self] = [.audiobook, .author, .bookSeries, .narrator]
        var isMusic: Bool { Self.musicSections.contains(self) }
        var isAudiobook: Bool { Self.audiobookSections.contains(self) }

        var statusFilters: [CatalogFilter] {
            switch self {
            case .audiobook: return [.all, .unread, .inProgress, .finished]
            case .movie, .show: return [.all, .unwatched, .saved]
            default: return []
            }
        }

        var sorts: [CatalogSort] {
            switch self {
            case .movie, .show, .album, .audiobook: return [.title, .added, .year]
            case .artist, .author, .narrator, .bookSeries, .playlist, .episode: return [.title]
            case .track: return [.title, .artist, .album, .duration, .quality, .plays]
            }
        }

        var filters: [MusicFilter] {
            switch self {
            case .artist: return [.credited, .hires]
            case .track: return [.hires, .lossless, .unplayed]
            default: return []
            }
        }

        var title: LocalizedStringResource {
            switch self {
            case .movie: return "Movies"
            case .show: return "Shows"
            case .episode: return "Episodes"
            case .album: return "Albums"
            case .artist: return "Artists"
            case .track: return "Tracks"
            case .playlist: return "Playlists"
            case .audiobook: return "Books"
            case .author: return "Authors"
            case .bookSeries: return "Series"
            case .narrator: return "Narrators"
            }
        }

        static let globalSearchSections: [Self] = [.artist, .album, .track, .movie, .show, .episode,
                                                   .playlist, .audiobook, .bookSeries]

        var searchGroupTitle: LocalizedStringResource {
            switch self {
            case .track: "Songs"
            case .show: "TV Shows"
            case .audiobook: "Audiobooks"
            default: title
            }
        }

        var searchPrompt: LocalizedStringKey {
            switch self {
            case .movie: return "Search movies"
            case .show: return "Search shows"
            case .episode: return "Search episodes"
            case .album: return "Search albums"
            case .artist: return "Search artists"
            case .track: return "Search tracks"
            case .playlist: return "Search playlists"
            case .audiobook: return "Search audiobooks"
            case .author: return "Search authors"
            case .bookSeries: return "Search series"
            case .narrator: return "Search narrators"
            }
        }
    }

    enum DetailKind: Equatable {
        case video, album, artist, book, bookGroup, bookSeries

        var request: LibraryRequest.Kind {
            switch self {
            case .video: return .detail
            case .album: return .albumDetail
            case .artist: return .artistDetail
            case .book, .bookGroup, .bookSeries: return .bookDetail
            }
        }
    }

    @Published private(set) var sources: [LibrarySource] = []
    @Published private(set) var savedShares: [SavedNetworkShare] = []
    @Published private(set) var sourceOverviewLoaded = false
    @Published private(set) var sourceOverviewError: String?
    @Published private(set) var shareActionError: String?
    @Published private(set) var downloads: [LibraryDownload] = []
    @Published private(set) var exports: [LibraryDownload] = []
    @Published private(set) var exportConflicts: [String] = []
    @Published private var pendingExport: ExportRequest?
    @Published private(set) var offlineStorage: OfflineStorage?
    @Published private(set) var offlineStorageError: String?
    @Published private var storageChange: StorageChange?
    @Published private(set) var offlineGroupStates: [Int64: OfflineGroupState] = [:]
    @Published private(set) var isLoadingDownloads = false
    @Published private var offlineActions: [UInt64: Int64] = [:]
    @Published private(set) var catalogPages = LibraryBatch<LibraryItem>()
    var items: [LibraryItem] { catalogPages.contents.items }
    @Published private(set) var recent: [RecentVideo] = []
    @Published private(set) var homeItems: [Collection: [LibraryItem]] = [:]
    @Published private(set) var homeListening: LibraryItem?
    @Published private(set) var detail: VideoDetail?
    @Published private(set) var inspectedEpisode: VideoDetail?
    @Published private(set) var inspectedEpisodeError: String?
    @Published private(set) var album: MusicAlbum?
    @Published private(set) var isSwitchingAlbumFormat = false
    @Published private(set) var artist: MusicArtist?
    @Published private(set) var musicPlaylists: MusicPlaylists?
    @Published private(set) var musicPlaylist: MusicPlaylist?
    @Published private(set) var playlistKey: String?
    @Published private(set) var playlistAddition: PlaylistAddition?
    @Published private(set) var playlistError: String?
    @Published private(set) var playlistNotice: String?
    @Published private var playlistMutation: PlaylistMutation?
    @Published private var playlistSaveRequest: UInt64?
    private var playlistListRequest: UInt64?
    var isLoadingPlaylistSearch: Bool { playlistListRequest != nil }
    private var playlistDetailRequest: UInt64?
    private var playlistRefresh: Task<Void, Never>?

    struct PlaylistAddition: Identifiable {
        let id = UUID()
        let itemID: Int64
        let versionID: Int64?
    }

    private struct PlaylistMutation {
        enum Action {
            case create, add, update, delete(String)
        }

        let id: UInt64
        let action: Action
    }

    var isChangingPlaylist: Bool { playlistMutation != nil }
    var isSavingPlaylist: Bool { playlistSaveRequest != nil }

    @Published private(set) var musicQueue: MusicQueue?
    @Published private(set) var audioMetadataOnline: Bool?
    @Published private(set) var audioMetadataRequest: UInt64?
    @Published private(set) var artistMetadataKeys: ArtistMetadataKeys?
    @Published private(set) var changingArtistMetadataProvider: ArtistMetadataProvider?
    @Published private(set) var artistMetadataMessage: String?
    @Published private(set) var artistMetadataMessageProvider: ArtistMetadataProvider?
    private var artistMetadataRequest: UInt64?
    @Published private(set) var musicMatchingStatus: MusicMatchingStatus?
    @Published private(set) var isChangingMusicRematch = false
    @Published private var musicMatchingReadError: String?
    @Published private var musicRematchError: String?
    private var musicMatchingRequest: UInt64?
    @Published private(set) var musicReviewAlbums: [MusicReviewAlbum]?
    @Published private(set) var musicReviewError: String?
    private var musicReviewRequest: UInt64?
    private var isReviewingMusicMatches = false
    private var needsMusicReviewRefresh = false

    var musicMatchingError: String? { musicRematchError ?? musicMatchingReadError }
    var canStartMusicRematch: Bool {
        audioMetadataOnline == true && audioMetadataRequest == nil &&
            musicMatchingStatus?.canStart == true && !isChangingMusicRematch
    }
    @Published private(set) var book: AudiobookDetail?
    @Published private(set) var bookGroup: AudiobookGroup?
    @Published private(set) var bookMatchResults: [AudiobookCandidate]?
    @Published private(set) var bookMatchError: String?
    @Published private(set) var bookMatchRequest: UInt64?
    @Published private(set) var bookMatchCompleted = false
    @Published var audiobookPreferences: AudiobookPreferences {
        didSet { audiobookPreferences.save(to: defaults) }
    }
    @Published private(set) var bookSleep: BookSleep?
    @Published private var bookPlayback: BookPlayback?
    @Published private var bookPlayRequest: UInt64?
    private var bookSleepTimer: Timer?

    enum BookSleep: Equatable {
        case time(Date)
        case chapter(UInt64)
    }

    private struct BookPlayback {
        let ticket: AudiobookTicket
        var part: Int
        var offset: UInt64
        var speed: Double
        var finished = false
    }

    var nowPlayingBook: AudiobookTicket? { bookPlayback?.ticket }
    var bookEnded: Bool { bookPlayback?.finished == true }
    @Published private(set) var detailError: String?
    @Published private(set) var episodePages = LibraryBatch<LibraryItem>()
    var episodes: [LibraryItem] { episodePages.contents.items }
    var isLoadingEpisodes: Bool { episodePages.isLoading }
    var episodeError: String? { episodePages.error }
    @Published private(set) var hasMetadataKey: Bool?
    @Published private(set) var metadataNeedsKeychainAccess = false
    @Published private(set) var metadataKeyFromEnvironment = false
    @Published private(set) var isSavingMetadataKey = false
    @Published private(set) var metadataMessage: String?
    @Published private(set) var matching: VideoMatchFlow?
    @Published private(set) var musicMatching: MusicMatchFlow?
    @Published private(set) var artistNameEdit: ArtistNameEdit?
    @Published private(set) var artistMerge: ArtistMergeFlow?
    @Published private(set) var artistMergeNotice: ArtistMergeReceipt?
    @Published private(set) var isUndoingArtistMerge = false
    @Published private(set) var musicTagEditor: MusicTagEditor?
    @Published private(set) var networkFolder: NetworkFolder?
    @Published private(set) var networkTitle: String?
    @Published private(set) var networkError: String?
    @Published private(set) var networkNotice: String?
    @Published private(set) var isBrowsingNetwork = false
    @Published private(set) var isSavingNetworkFolder = false
    @Published private(set) var smbShares: [String]?
    @Published private(set) var smbLookupError: String?
    @Published private(set) var isListingSMBShares = false
    var isLoadingPage: Bool { catalogPages.isLoading || browseDebounce != nil }
    @Published private(set) var collection: Collection = .movie
    @Published private var collectionOptions: [Collection: CatalogOptions] = [:]
    @Published private(set) var searchText = ""
    @Published private(set) var searchResults: [Collection: [LibraryItem]] = [:]
    @Published private(set) var isSearching = false
    @Published private(set) var isChangingSource = false
    @Published private(set) var scanStatus: [Int64: ScanStatus] = [:]
    @Published private(set) var playbackQueue: [PlaybackQueueEntry] {
        didSet { defaults.set(try? JSONEncoder().encode(playbackQueue), forKey: Self.queueKey) }
    }
    @Published private(set) var followingEpisode: PlaybackQueueEntry?
    @Published private(set) var playerPresentation = UUID()
    @Published var autoplayNextEpisode: Bool {
        didSet {
            defaults.set(autoplayNextEpisode, forKey: Self.autoplayKey)
            if !autoplayNextEpisode { autoplayAfterLookup = nil }
        }
    }
    @Published var errorMessage: String?

    struct ScanStatus {
        let running: Bool
        let message: String
    }

    struct OfflineStorage: Equatable {
        let path: String
        let usedBytes: UInt64
        let isDefault: Bool
    }

    private struct StorageChange {
        let id: UInt64
        var proposedPath: String?
        var previousBookmark: Data?
        var previousGrant: SecurityScopedGrant?
    }

    private struct ExportRequest {
        var id: UInt64
        let itemID: Int64
        let fileID: Int64?
        let destination: URL
        let grant: SecurityScopedGrant

        var folder: URL { fileID == nil ? destination : destination.deletingLastPathComponent() }
    }

    private struct SourceChange {
        let requestID: UInt64
        let root: String?
        let previousBookmark: Data?
        let adding: Bool
    }

    private struct PlaybackRequest {
        let id: UInt64
        let source: MediaSource?
        let access: SecurityScopedGrant?
        let startOver: Bool
        var fromNetworkBrowser = false
        var queueEntryID: UUID?
        var presentsPlayer = true
    }

    private struct MusicPlayback {
        let mediaID: UUID
        let ticket: MusicTicket
        let playlistKey: String?
        var ended = false
    }

    private struct MusicRequest {
        let id: UInt64
        let opensPlayer: Bool
        let presentsPlayer: Bool
        let automatic: Bool
        let playlistKey: String?
        var cancelled = false
    }

    private enum NetworkTarget {
        case temporary(NetworkSpec, password: String)
        case saved(Int64)
        case share(Int64)
    }

    private var bridge: RustLibrary?
    @Published private(set) var artistArtwork: [Int64: ArtistArtworkCollection] = [:]
    @Published private(set) var artistArtworkRevision: UInt64 = 0
    private var artworkRequests: [UInt64: CheckedContinuation<ArtistArtworkReply, Error>] = [:]
    private var artworkChanges: [Int64: UInt64] = [:]
    private var eventsTask: Task<Void, Never>?
    private var nextRequestID: UInt64 = 1
    private var sourceRequest: UInt64?
    private var downloadsRequest: UInt64?
    private var lastDownloadsResponse: UInt64 = 0
    private var needsDownloadsRefresh = false
    private var offlineGroupRequests: [Int64: UInt64] = [:]
    private var pendingOfflineGroupRefresh: Set<Int64> = []
    private var lastSourceResponse: UInt64 = 0
    private var shareOverviewRequest: UInt64?
    private var lastShareResponse: UInt64 = 0
    private var shareChangeRequest: UInt64?
    private var browseDebounce: Task<Void, Never>?
    private var searchDebounce: Task<Void, Never>?
    private var searchRequests: [UInt64: Collection] = [:]
    private var searchKind: Collection?
    private var homeRequests: [UInt64: Collection] = [:]
    private var homeListeningRequest: UInt64?
    private var needsSearchRefresh = false
    @Published private var playbackRequest: PlaybackRequest?
    @Published private var musicRequest: MusicRequest?
    @Published private var musicPlayback: MusicPlayback?
    @Published private(set) var listeningVisuals: MusicPresentation?
    @Published private(set) var listeningAlbum: MusicAlbum?
    @Published private(set) var listeningLyrics: [ListeningLyric]?
    @Published private(set) var listeningBackCover: Data?
    @Published private(set) var listeningFavorites: Set<Int64> = []
    private var listeningRequests: [ListeningRequest: UInt64] = [:]
    private var loadedListeningExtras: Set<ListeningRequest> = []
    private var needsListeningVisualRefresh = false

    private enum ListeningRequest {
        case visuals, album, lyrics, backCover
    }
    private var waitingForMusicSuccessor: UInt64?
    private var followingEpisodeRequest: UInt64?
    private var autoplayAfterLookup: UUID?
    private var recentRequest: UInt64?
    private var detailID: Int64?
    private var detailKind: DetailKind = .video
    private var detailRequest: UInt64?
    private var navigationDetailRequest: (id: UInt64, reply: (VideoDetail?) -> Void)?
    private var albumVersionID: Int64?
    private var needsDetailRefresh = false
    private var seasonID: Int64?
    var selectedSeasonID: Int64? { seasonID }
    private var inspectedEpisodeID: Int64?
    private var inspectedEpisodeRequest: UInt64?
    private var needsInspectedEpisodeRefresh = false
    private var metadataRequest: UInt64?
    private var sourceChange: SourceChange?
    private var networkTarget: NetworkTarget?
    private var networkRequest: UInt64?
    private var networkSaveRequest: UInt64?
    private var smbLookupRequest: UInt64?
    private var catalogRevision = 0
    private let episodePageSize = 40
    var options: CatalogOptions { collectionOptions[collection] ?? CatalogOptions() }

    var isPreparingPlayback: Bool {
        playbackRequest != nil || bookPlayRequest != nil || (musicRequest?.opensPlayer == true && musicRequest?.cancelled == false)
    }
    var isChangingMusicQueue: Bool { musicRequest != nil }
    var isPreparingMusicPlayback: Bool { isPreparingPlayback || isChangingMusicQueue }
    var nowPlayingMusic: MusicTicket.Metadata? { musicPlayback?.ticket.entry }
    var nowPlayingMusicTicket: UInt64? { musicPlayback?.ticket.ticket }
    var nowPlayingMusicFileID: Int64? { musicPlayback?.ticket.fileId }

    func currentEntry(in playlist: MusicPlaylist) -> Int? {
        guard let playing = musicPlayback, !playing.ended else { return nil }
        let matches = playlist.entries.filter {
            $0.itemId == playing.ticket.entry.id && ($0.fileId == nil || $0.fileId == playing.ticket.fileId)
        }
        if matches.count == 1 { return matches.first?.position }

        guard playing.playlistKey == playlist.card.key, let queue = musicQueue,
              !queue.shuffle, queue.count == playlist.card.count,
              matches.contains(where: { $0.position == queue.position }),
              queue.entries.contains(where: { $0.index == queue.position }),
              queue.entries.allSatisfy({ entry in
                  playlist.entries.indices.contains(entry.index) &&
                      playlist.entries[entry.index].position == entry.index &&
                      playlist.entries[entry.index].itemId == entry.trackId &&
                      (playlist.entries[entry.index].fileId ?? 0) == entry.fileId
              }) else { return nil }
        return queue.position
    }

    var canPlayNextMusic: Bool {
        !isPreparingMusicPlayback && musicPlayback != nil && musicQueue?.canStepForward == true
    }
    var canResumeMusicQueue: Bool {
        !isChangingMusicQueue && (musicQueue?.count ?? 0) > 0 && (musicPlayback == nil || musicPlayback?.ended == true)
    }
    var canPlayNext: Bool { !isPreparingPlayback && (!playbackQueue.isEmpty || followingEpisode != nil) }

    private static let queueKey = "VideoPlaybackQueue"
    private static let autoplayKey = "AutoplayNextEpisode"
    private let defaults: UserDefaults
    private let dataDirectory: URL?
    private let bookmarkKey = "MediaLibraryBookmarks"
    private let fileBookmarkKey = "PlaybackFileBookmarks"
    private let storageBookmarkKey = "OfflineStorageBookmarks"
    private var bookmarks: [String: Data] = [:]
    private var grants: [String: SecurityScopedGrant] = [:]
    private var storageBookmarks: [String: Data] = [:]
    private var storageGrants: [String: SecurityScopedGrant] = [:]
    private var exportGrants: [String: SecurityScopedGrant] = [:]
    private var defaultStoragePath = ""

    var isChangingOfflineStorage: Bool { storageChange != nil }
    var isPreparingExport: Bool { pendingExport != nil }
    var canClearOfflineStorage: Bool {
        !downloads.isEmpty && !isChangingOfflineStorage && offlineActions.isEmpty
    }
    var offlineStorageNeedsAccess: Bool {
        guard let offlineStorage, !offlineStorage.isDefault else { return false }
        return storageGrants[offlineStorage.path] == nil ||
            !FileManager.default.isWritableFile(atPath: offlineStorage.path)
    }

    init(defaults: UserDefaults = .standard, dataDirectory: URL? = nil) {
        self.defaults = defaults
        self.dataDirectory = dataDirectory
        audiobookPreferences = AudiobookPreferences(defaults: defaults)
        listeningFavorites = Set(defaults.array(forKey: "ListeningRoomFavorites") as? [Int64] ?? [])
        let queue = defaults.data(forKey: Self.queueKey)
        playbackQueue = queue.flatMap { try? JSONDecoder().decode([PlaybackQueueEntry].self, from: $0) } ?? []
        autoplayNextEpisode = defaults.object(forKey: Self.autoplayKey) == nil || defaults.bool(forKey: Self.autoplayKey)
    }

    deinit {
        for request in artworkRequests.values { request.resume(throwing: CancellationError()) }
        eventsTask?.cancel()
        browseDebounce?.cancel()
        searchDebounce?.cancel()
        playlistRefresh?.cancel()
        bookSleepTimer?.invalidate()
    }

    var hasExistingCatalog: Bool {
        let support = dataDirectory ?? (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        ))?.appendingPathComponent("Huehuecoyotl", isDirectory: true)
        guard let support else { return false }
        return FileManager.default.fileExists(atPath: support.appendingPathComponent("library.db").path)
    }

    func start(session: MacPlaybackSession) {
        guard bridge == nil else { return }
        restoreBookmarks()
        restoreStorageBookmarks()
        let support: URL
        do {
            support = try dataDirectory ?? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            ).appendingPathComponent("Huehuecoyotl", isDirectory: true)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        defaultStoragePath = support.appendingPathComponent("Saved", isDirectory: true).path
        let bridge = RustLibrary(directory: support, language: Locale.preferredLanguages.first ?? "en")
        self.bridge = bridge
        let metadataID = nextID()
        audioMetadataRequest = metadataID
        bridge.submit(.init(type: .prepareAudioMetadata, id: metadataID))
        session.onPlaybackEnded = { [weak self, weak session] mediaID in
            guard let self, let session else { return }
            self.advanceAfterPlayback(mediaID: mediaID, session: session)
        }
        refreshSources()
        refreshDownloads()
        loadCatalogPage()
        if !searchText.isEmpty { refreshSearch() }
        refreshRecent()
        refreshHome()
        bridge.submit(LibraryRequest(type: .keyStatus, id: nextID()))
#if !COYOTL_MAC_APP_STORE
        refreshArtistMetadataKeys()
#endif
        bridge.submit(LibraryRequest(type: .musicQueueState, id: nextID()))

        eventsTask = Task { [weak self, weak session] in
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            for await bytes in bridge.events {
                guard let self, let session else { break }
                do {
                    receive(try decoder.decode(LibraryEvent.self, from: bytes), session: session)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            self?.bridge = nil
            if let self, let id = self.catalogPages.requestID {
                self.catalogPages.fail(id: id, message: String(localized: "The library closed."))
            }
            if let self, let id = self.episodePages.requestID {
                self.episodePages.fail(id: id, message: String(localized: "The library closed."))
            }
            self?.musicTagEditor?.fail(id: nil, message: String(localized: "The music library closed."))
        }
    }

    func flush() async {
        await musicTagEditor?.waitForWrite()
        await bridge?.flush()
    }

    func editMusicTags(_ itemID: Int64) {
        guard bridge != nil, musicTagEditor == nil else { return }
        let editor = MusicTagEditor { [weak self] request in
            guard let self, let bridge = self.bridge else { return nil }
            let id = self.nextID()
            bridge.submit(.init(type: .musicTags, id: id, tagRequest: request))
            return id
        }
        musicTagEditor = editor
        editor.open(itemID)
    }

    func closeMusicTagEditor() {
        guard musicTagEditor?.isWriting != true else { return }
        musicTagEditor = nil
    }

    func refreshHome() {
        guard let bridge else { return }
        homeRequests.removeAll()
        for collection in [Collection.movie, .show, .album, .audiobook] {
            let id = nextID()
            homeRequests[id] = collection
            bridge.submit(.init(type: .browse, id: id, kind: collection.rawValue, offset: 0, sort: .added))
        }
        let listening = nextID()
        homeListeningRequest = listening
        bridge.submit(.init(type: .browse, id: listening, kind: Collection.audiobook.rawValue,
                            offset: 0, sort: .added, filter: CatalogFilter.inProgress.rawValue))
    }

    func offlineDownload(for itemID: Int64, fileID: Int64? = nil) -> LibraryDownload? {
        downloads.last { $0.itemId == itemID && (fileID == nil || $0.fileId == fileID) }
    }

    func isChangingOfflineCopy(for itemID: Int64) -> Bool {
        isChangingOfflineStorage || offlineActions.values.contains(itemID)
    }

    func saveOffline(itemID: Int64, fileID: Int64? = nil) {
        guard let bridge, !isChangingOfflineCopy(for: itemID) else { return }
        guard !offlineStorageNeedsAccess else {
            errorMessage = String(localized: "Choose the offline storage folder again in Settings to restore access.")
            return
        }
        let id = nextID()
        offlineActions[id] = itemID
        bridge.submit(.init(type: .saveOffline, id: id, itemId: itemID, fileId: fileID))
    }

    func pauseDownload(_ download: LibraryDownload) {
        guard !isChangingOfflineStorage else { return }
        bridge?.submit(.init(type: .pauseDownload, id: nil, downloadId: download.id))
    }

    func resumeDownload(_ download: LibraryDownload) {
        guard !isChangingOfflineStorage else { return }
        bridge?.submit(.init(type: .resumeDownload, id: nil, downloadId: download.id))
    }

    func deleteDownload(_ download: LibraryDownload) {
        guard let bridge, !isChangingOfflineCopy(for: download.itemId) else { return }
        let id = nextID()
        offlineActions[id] = download.itemId
        bridge.submit(.init(type: .deleteDownload, id: id, downloadId: download.id))
    }

    func pauseOfflineGroup(_ itemID: Int64) {
        guard !isChangingOfflineStorage else { return }
        bridge?.submit(.init(type: .pauseOfflineGroup, id: nil, itemId: itemID))
    }

    func resumeOfflineGroup(_ itemID: Int64) {
        guard !isChangingOfflineStorage else { return }
        bridge?.submit(.init(type: .resumeOfflineGroup, id: nil, itemId: itemID))
    }

    func deleteOfflineGroup(_ itemID: Int64) {
        guard let bridge, !isChangingOfflineCopy(for: itemID) else { return }
        let id = nextID()
        offlineActions[id] = itemID
        bridge.submit(.init(type: .deleteOfflineGroup, id: id, itemId: itemID))
    }

    func playDownload(_ download: LibraryDownload, session: MacPlaybackSession) {
        guard download.kind == .saved, download.state == .done else { return }
        if download.itemKind == LibraryItem.Kind.audiobook.rawValue {
            playBook(download.itemId, session: session)
            return
        }
        play(itemID: download.itemId, access: nil, session: session, startOver: false, fileID: download.fileId)
    }

    func exportFile(_ file: ExportFile, itemID: Int64, name: String, to folder: URL) {
        guard bridge != nil, pendingExport == nil else { return }
        var filename = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filename.isEmpty, filename != ".", filename != "..",
              !filename.contains("/"), !filename.contains("\\"),
              !filename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            errorMessage = String(localized: "Enter a valid filename.")
            return
        }
        let ext = URL(fileURLWithPath: file.name).pathExtension
        if !ext.isEmpty, !filename.lowercased().hasSuffix("." + ext.lowercased()) {
            filename += "." + ext
        }
        prepareExport(itemID: itemID, fileID: file.id, folder: folder, filename: filename)
    }

    func exportGroup(itemID: Int64, to folder: URL) {
        prepareExport(itemID: itemID, fileID: nil, folder: folder, filename: nil)
    }

    private func prepareExport(itemID: Int64, fileID: Int64?, folder: URL, filename: String?) {
        guard bridge != nil, pendingExport == nil else { return }
        do {
            let grant = try SecurityScopedGrant(url: folder, requiresScope: false)
            let directory = folder.standardizedFileURL.resolvingSymlinksInPath()
            let destination = filename.map { directory.appendingPathComponent($0) } ?? directory
            submitExport(ExportRequest(id: nextID(), itemID: itemID, fileID: fileID,
                                       destination: destination, grant: grant), replacing: [])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func confirmExportReplacement() {
        guard var request = pendingExport, !exportConflicts.isEmpty else { return }
        request.id = nextID()
        let replacements = exportConflicts
        exportConflicts = []
        submitExport(request, replacing: replacements)
    }

    func cancelExportReplacement() {
        exportConflicts = []
        pendingExport = nil
    }

    private func submitExport(_ request: ExportRequest, replacing: [String]) {
        pendingExport = request
        bridge?.submit(.init(type: .exportItem, id: request.id, path: request.destination.path,
                             itemId: request.itemID, fileId: request.fileID, replacing: replacing))
    }

    func setOfflineStorageFolder(_ folder: URL?) {
        guard let bridge, !isChangingOfflineStorage else { return }
        offlineStorageError = nil
        var change = StorageChange(id: nextID())
        if let folder {
            do {
                let grant = try SecurityScopedGrant(url: folder, requiresScope: false)
                let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey])
                let path = folder.standardizedFileURL.resolvingSymlinksInPath().path
                guard values.isDirectory == true, values.volumeIsLocal == true, path != "/" else {
                    offlineStorageError = String(localized: "Choose a folder on this Mac or an attached drive.")
                    return
                }
                let probe = folder.appendingPathComponent(".huehuecoyotl-\(UUID().uuidString)")
                try Data().write(to: probe, options: .withoutOverwriting)
                try FileManager.default.removeItem(at: probe)
                let bookmark = try grant.bookmark(readOnly: false)
                change.proposedPath = path
                change.previousBookmark = storageBookmarks[path]
                change.previousGrant = storageGrants[path]
                storageBookmarks[path] = bookmark
                storageGrants[path] = grant
                defaults.set(storageBookmarks, forKey: storageBookmarkKey)
            } catch {
                offlineStorageError = error.localizedDescription
                return
            }
        }
        storageChange = change
        bridge.submit(.init(type: .setOfflineStorage, id: change.id, path: change.proposedPath ?? ""))
    }

    func clearOfflineStorage() {
        guard let bridge, canClearOfflineStorage else { return }
        offlineStorageError = nil
        let inaccessible = storageBookmarks.keys.contains { folder in
            downloads.contains { Self.isInside($0.path, folder: folder) } &&
                (storageGrants[folder] == nil || !FileManager.default.isWritableFile(atPath: folder))
        }
        guard !inaccessible else {
            offlineStorageError = String(localized: "Reconnect or select the original offline storage folders before removing their copies.")
            return
        }
        let id = nextID()
        storageChange = StorageChange(id: id)
        bridge.submit(.init(type: .clearOfflineStorage, id: id))
    }

    private func receiveDownloads(_ event: LibraryEvent, id: UInt64) {
        guard id >= lastDownloadsResponse, let path = event.storageDir, let used = event.usedBytes else { return }
        lastDownloadsResponse = id
        let entries = event.downloads ?? []
        let savedEntries = entries.filter { $0.kind == .saved }
        if collection == .playlist || playlistAddition != nil {
            let previous = Set(downloads.filter { $0.state == .done && $0.itemKind == "track" }.map(\.id))
            let current = Set(savedEntries.filter { $0.state == .done && $0.itemKind == "track" }.map(\.id))
            if previous != current { schedulePlaylistRefresh() }
        }
        downloads = savedEntries
        exports = entries.filter { $0.kind == .export }
        let folders = Set(exports.map { URL(fileURLWithPath: $0.path).deletingLastPathComponent().path })
        exportGrants = exportGrants.filter { folders.contains($0.key) }
        offlineStorage = OfflineStorage(path: path, usedBytes: used, isDefault: path == defaultStoragePath)
        guard storageChange == nil, offlineActions.isEmpty else { return }
        let unused = storageBookmarks.keys.filter { folder in
            folder != path && !downloads.contains { Self.isInside($0.path, folder: folder) }
        }
        guard !unused.isEmpty else { return }
        for folder in unused {
            storageBookmarks.removeValue(forKey: folder)
            storageGrants.removeValue(forKey: folder)
        }
        defaults.set(storageBookmarks, forKey: storageBookmarkKey)
    }

    private static func isInside(_ path: String, folder: String) -> Bool {
        path == folder || path.hasPrefix(folder + "/")
    }

    private func finishStorageChange(_ change: StorageChange, error: String? = nil) {
        if error != nil, let path = change.proposedPath {
            storageBookmarks[path] = change.previousBookmark
            storageGrants[path] = change.previousGrant
            defaults.set(storageBookmarks, forKey: storageBookmarkKey)
        }
        offlineStorageError = error
        storageChange = nil
        refreshOfflineGroups()
    }

    private func refreshDownloads() {
        guard let bridge else { return }
        guard downloadsRequest == nil else {
            needsDownloadsRefresh = true
            return
        }
        let id = nextID()
        downloadsRequest = id
        isLoadingDownloads = true
        needsDownloadsRefresh = false
        bridge.submit(.init(type: .downloads, id: id))
    }

    private func refreshOfflineGroups() {
        let showID = detail?.item.kind == .show ? detail?.item.id : nil
        let active = Set([showID, seasonID, book?.id].compactMap { $0 })
        offlineGroupRequests = offlineGroupRequests.filter { active.contains($0.key) }
        pendingOfflineGroupRefresh.formIntersection(active)
        for id in Set(offlineGroupStates.keys).subtracting(active) {
            offlineGroupStates.removeValue(forKey: id)
        }
        for id in active { requestOfflineGroup(id) }
    }

    private func requestOfflineGroup(_ itemID: Int64) {
        guard let bridge else { return }
        guard offlineGroupRequests[itemID] == nil else {
            pendingOfflineGroupRefresh.insert(itemID)
            return
        }
        let id = nextID()
        offlineGroupRequests[itemID] = id
        bridge.submit(.init(type: .offlineGroupState, id: id, itemId: itemID))
    }

    func select(_ collection: Collection) {
        guard collection != self.collection else { return }
        self.collection = collection
        clearPage()
        if collection == .playlist {
            refreshMusicPlaylists()
            refreshMusicPlaylist()
        } else {
            loadCatalogPage()
        }
    }

    func setOptions(_ updated: CatalogOptions) {
        let previous = options
        guard updated != previous else { return }
        collectionOptions[collection] = updated
        guard updated.terms != previous.terms || updated.sort != previous.sort ||
              updated.queryFilter != previous.queryFilter else { return }
        clearPage()
        if !updated.terms.isEmpty, updated.sort == previous.sort, updated.queryFilter == previous.queryFilter {
            browseDebounce = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard !Task.isCancelled else { return }
                self?.loadCatalogPage()
            }
        } else {
            loadCatalogPage()
        }
    }

    private func clearPage() {
        browseDebounce?.cancel()
        browseDebounce = nil
        catalogPages = LibraryBatch()
    }

    func restoreCatalog(_ saved: LibraryBatch<LibraryItem>.Contents) {
        guard collection != .playlist, saved.nextOffset > 0 else { return }
        clearPage()
        catalogPages.restore(saved, revision: catalogRevision)
        if saved.revision != catalogRevision { loadCatalogPage() }
    }

    func loadCatalogPage(retry: Bool = false) {
        browseDebounce?.cancel()
        browseDebounce = nil
        guard collection != .playlist, let bridge else { return }
        let id = nextID()
        guard let offset = catalogPages.start(id: id, retry: retry) else { return }
        bridge.submit(LibraryRequest(type: .browse, id: id, kind: collection.rawValue, offset: offset,
                                     sort: options.sort, filter: options.queryFilter, text: options.terms))
    }

    func search(_ text: String, kind: Collection? = nil) {
        let previous = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        searchText = text
        let terms = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard terms != previous || searchKind != kind else { return }
        searchKind = kind
        searchDebounce?.cancel()
        searchDebounce = nil
        searchRequests.removeAll()
        searchResults = [:]
        needsSearchRefresh = false
        isSearching = !terms.isEmpty
        guard isSearching else { return }
        searchDebounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            self?.refreshSearch()
        }
    }

    private func refreshSearch() {
        searchDebounce?.cancel()
        searchDebounce = nil
        needsSearchRefresh = false
        let terms = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bridge, !terms.isEmpty else {
            isSearching = false
            return
        }
        isSearching = true
        searchRequests.removeAll()
        let sections = searchKind.map { [$0] } ?? Collection.globalSearchSections
        if sections.contains(.playlist) && musicPlaylists == nil { refreshMusicPlaylists() }
        for collection in sections where collection != .playlist {
            let id = nextID()
            searchRequests[id] = collection
            bridge.submit(.init(type: .search, id: id, kind: collection.rawValue, text: terms))
        }
        finishSearchRequest()
    }

    private func finishSearchRequest() {
        guard searchRequests.isEmpty else { return }
        if needsSearchRefresh {
            refreshSearch()
        } else {
            isSearching = false
        }
    }

    /// Look up a parent without replacing the visible detail or its playback state.
    func resolveNavigationDetail(_ itemID: Int64, reply: @escaping (VideoDetail?) -> Void) {
        guard let bridge else { reply(nil); return }
        let id = nextID()
        navigationDetailRequest = (id, reply)
        bridge.submit(.init(type: .detail, id: id, itemId: itemID))
    }

    func showDetails(_ itemID: Int64?, kind: DetailKind = .video) {
        guard detailID != itemID || detailKind != kind else { return }
        detailID = itemID
        detailKind = kind
        detailRequest = nil
        needsDetailRefresh = false
        detail = nil
        album = nil
        albumVersionID = nil
        isSwitchingAlbumFormat = false
        artist = nil
        book = nil
        bookGroup = nil
        detailError = nil
        inspectEpisode(nil)
        selectSeason(nil)
        refreshOfflineGroups()
        refreshDetail()
    }

    func selectAlbumFormat(_ id: Int64) {
        guard detailKind == .album, let album, detailID == album.id,
              album.versions.contains(where: { $0.id == id }),
              id != (albumVersionID ?? album.versionId) else { return }
        albumVersionID = id
        isSwitchingAlbumFormat = true
        detailRequest = nil
        refreshDetail()
    }

    func selectSeason(_ id: Int64?, restoring saved: LibraryBatch<LibraryItem>.Contents? = nil) {
        guard seasonID != id else { return }
        if let id, detail?.seasons.contains(where: { $0.id == id }) != true { return }
        seasonID = id
        inspectEpisode(nil)
        episodePages = LibraryBatch()
        refreshOfflineGroups()
        if let saved, saved.nextOffset > 0 {
            episodePages.restore(saved, revision: catalogRevision)
            if saved.revision == catalogRevision { return }
        }
        loadEpisodePage()
    }

    func loadEpisodePage(retry: Bool = false) {
        guard let bridge, let seasonID else { return }
        let id = nextID()
        guard let offset = episodePages.start(id: id, retry: retry) else { return }
        bridge.submit(LibraryRequest(type: .episodes, id: id, seasonId: seasonID,
                                     offset: offset, limit: episodePageSize))
    }

    func inspectEpisode(_ itemID: Int64?) {
        if let itemID, detail?.item.kind != .show || !episodes.contains(where: { $0.id == itemID }) {
            return
        }
        guard inspectedEpisodeID != itemID else { return }
        inspectedEpisodeID = itemID
        inspectedEpisodeRequest = nil
        inspectedEpisode = nil
        inspectedEpisodeError = nil
        needsInspectedEpisodeRefresh = false
        refreshInspectedEpisode()
    }

    func stopInspectingEpisode(_ itemID: Int64?) {
        if inspectedEpisodeID == itemID { inspectEpisode(nil) }
    }

    private func refreshInspectedEpisode() {
        guard let bridge, let itemID = inspectedEpisodeID else { return }
        guard inspectedEpisodeRequest == nil else {
            needsInspectedEpisodeRefresh = true
            return
        }
        let id = nextID()
        inspectedEpisodeRequest = id
        needsInspectedEpisodeRefresh = false
        bridge.submit(LibraryRequest(type: .detail, id: id, itemId: itemID))
    }

    func updateMetadataKey(_ key: String?) {
        requestMetadataKey(key == nil ? .clearTmdbKey : .setTmdbKey, key: key)
    }

    func authorizeMetadataKey() {
        requestMetadataKey(.authorizeTmdbKey)
    }

    private func requestMetadataKey(_ type: LibraryRequest.Kind, key: String? = nil) {
        guard let bridge, !isSavingMetadataKey else { return }
        let id = nextID()
        metadataRequest = id
        isSavingMetadataKey = true
        metadataMessage = nil
        bridge.submit(LibraryRequest(type: type, id: id, key: key))
    }

    func beginMatching(_ item: LibraryItem) {
        guard musicMatching == nil, item.kind == .movie || item.kind == .show else { return }
        matching = VideoMatchFlow(item: item)
    }

    func closeMatching() {
        guard matching?.isUpdating != true else { return }
        matching = nil
    }

    func searchMatches(text: String, year: Int?, kind: VideoMatchKind) {
        guard let itemID = matching?.item.id, matching?.isUpdating == false else { return }
        matching?.candidate = nil
        matching?.preview = nil
        matching?.search = nil
        matching?.message = nil
        submitMatch(LibraryRequest(type: .matchSearch, id: nextID(), itemId: itemID,
                                   kind: kind.rawValue, text: text, year: year))
    }

    func previewMatch(_ candidate: VideoMatchCandidate) {
        guard let itemID = matching?.item.id, matching?.pending == nil, !candidate.current else { return }
        matching?.candidate = candidate
        matching?.preview = nil
        submitMatch(LibraryRequest(type: .matchPreview, id: nextID(), itemId: itemID,
                                   choice: LibraryMatchChoice(id: candidate.id, kind: candidate.kind.rawValue)))
    }

    func leaveMatchPreview() {
        guard matching?.isUpdating == false else { return }
        matching?.pending = nil
        matching?.candidate = nil
        matching?.preview = nil
        matching?.error = nil
    }

    func chooseMatch(files: [LibraryMatchChoice.File]) {
        guard let flow = matching, flow.pending == nil, flow.preview != nil,
              let candidate = flow.candidate else { return }
        submitMatch(LibraryRequest(type: .matchChoose, id: nextID(), itemId: flow.item.id,
                                   choice: LibraryMatchChoice(id: candidate.id, kind: candidate.kind.rawValue, files: files)))
    }

    func matchAutomaticallyAgain() {
        guard let itemID = matching?.item.id, matching?.pending == nil else { return }
        matching?.message = nil
        submitMatch(LibraryRequest(type: .matchAgain, id: nextID(), itemId: itemID))
    }

    func beginMusicMatching(itemID: Int64, kind: MusicMatchKind, title: String, artist: String = "",
                            mode: MusicMatchFlow.Mode = .manual) {
        guard bridge != nil, itemID > 0, musicMatching == nil, matching == nil else { return }
        musicMatching = MusicMatchFlow(itemID: itemID, kind: kind, title: title, artist: artist, mode: mode)
    }

    func beginMusicReviewMatching(_ album: MusicReviewAlbum) {
        guard isReviewingMusicMatches, audioMetadataOnline == true, musicMatching == nil, matching == nil,
              let current = musicReviewAlbums?.first(where: { $0.id == album.id && $0.revision == album.revision })
        else { return }
        musicMatching = MusicMatchFlow(itemID: current.id, kind: .album, title: current.search.current.title,
                                      artist: current.artist, mode: .manual, reviewRevision: current.revision,
                                      search: current.search)
    }

    func closeMusicMatching() {
        guard musicMatching?.isUpdating != true else { return }
        musicMatching = nil
    }

    func searchMusicMatches(title: String, artist: String) {
        guard let flow = musicMatching, flow.mode == .manual, flow.pending == nil,
              audioMetadataOnline == true else { return }
        musicMatching?.search = nil
        musicMatching?.candidate = nil
        musicMatching?.preview = nil
        submitMusicMatch(.init(type: .matchSearch, id: nextID(), itemId: flow.itemID,
                              artist: flow.kind == .artist ? nil : artist, text: title))
    }

    func rematchMusic(replaceManualMatch: Bool = false) {
        guard let flow = musicMatching, flow.mode == .automatic, flow.pending == nil,
              audioMetadataOnline == true else { return }
        let expectedResult: LibraryMatchOutcome.Result? = replaceManualMatch ? .locked : nil
        guard flow.rematchResult == expectedResult else { return }
        submitMusicMatch(.init(type: .matchAgain, id: nextID(), itemId: flow.itemID, unlock: replaceManualMatch))
    }

    func openMusicMatchSearch() {
        guard let flow = musicMatching, flow.mode == .automatic, flow.pending == nil,
              flow.rematchResult == .review || flow.rematchResult == .notFound else { return }
        musicMatching?.mode = .manual
        searchMusicMatches(title: flow.title, artist: flow.artist)
    }

    func previewMusicMatch(_ candidate: MusicMatchCandidate) {
        guard let flow = musicMatching, flow.pending == nil,
              audioMetadataOnline == true else { return }
        musicMatching?.candidate = candidate
        musicMatching?.preview = nil
        musicMatching?.error = nil
        if flow.kind == .album {
            submitMusicMatch(.init(type: .matchPreview, id: nextID(), itemId: flow.itemID,
                                  choice: LibraryMatchChoice(id: candidate.id, kind: flow.kind.entity)))
        }
    }

    func leaveMusicMatchPreview() {
        guard musicMatching?.isUpdating == false else { return }
        musicMatching?.pending = nil
        musicMatching?.candidate = nil
        musicMatching?.preview = nil
        musicMatching?.error = nil
    }

    func chooseMusicMatch() {
        guard let flow = musicMatching, let candidate = flow.candidate, flow.canChoose,
              audioMetadataOnline == true else { return }
        submitMusicMatch(.init(type: .matchChoose, id: nextID(), itemId: flow.itemID,
                              choice: LibraryMatchChoice(id: candidate.id, kind: flow.kind.entity,
                                                         reviewRevision: flow.reviewRevision)))
    }

    func editArtistName(_ artist: MusicArtist) {
        guard bridge != nil, artistNameEdit == nil else { return }
        artistNameEdit = ArtistNameEdit(id: artist.id, names: artist.names)
    }

    func closeArtistNameEditor() {
        guard artistNameEdit?.pending == nil else { return }
        artistNameEdit = nil
    }

    func saveArtistName(_ choice: ArtistNameChoice, customName: String) {
        guard let bridge, let edit = artistNameEdit, edit.pending == nil,
              choice != .musicBrainz || edit.names.hasMusicBrainzName else { return }
        let name = choice == .custom ? customName.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard choice != .custom || !name.isEmpty else {
            artistNameEdit?.error = String(localized: "Enter a custom artist name.")
            return
        }
        let id = nextID()
        artistNameEdit?.pending = id
        artistNameEdit?.error = nil
        bridge.submit(.init(type: .setArtistName, id: id, itemId: edit.id, name: name, nameChoice: choice))
    }

    private var artistMergeUndoRequest: UInt64?
    private var artistMergeExpiry: Task<Void, Never>?

    func beginArtistMerge(itemID: Int64, name: String) {
        guard bridge != nil, artistMerge == nil, !isUndoingArtistMerge else { return }
        artistMerge = ArtistMergeFlow(artistID: itemID, name: name)
    }

    func closeArtistMerge() {
        guard artistMerge?.isMerging != true else { return }
        artistMerge = nil
    }

    func searchArtistMergeCandidates(_ query: String) {
        guard let flow = artistMerge, flow.other == nil else { return }
        submitArtistMerge(.init(type: .artistMergeCandidates, id: nextID(), itemId: flow.artistID,
                                text: query.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func previewArtistMerge(with candidate: ArtistMergeCandidate) {
        guard let flow = artistMerge, flow.pending == nil, flow.other == nil else { return }
        artistMerge?.other = candidate
        submitArtistMerge(.init(type: .artistMergePreview, id: nextID(), keep: flow.artistID, drop: candidate.id))
    }

    func leaveArtistMergePreview() {
        guard artistMerge?.isMerging == false else { return }
        artistMerge?.pending = nil
        artistMerge?.other = nil
        artistMerge?.preview = nil
        artistMerge?.keepID = nil
        artistMerge?.error = nil
    }

    func chooseArtistToKeep(_ id: Int64) {
        guard let flow = artistMerge, !flow.isMerging, let preview = flow.preview,
              id == preview.keep.id || id == preview.drop.id else { return }
        artistMerge?.keepID = id
    }

    func confirmArtistMerge() {
        guard let flow = artistMerge, flow.pending == nil, let preview = flow.preview,
              let keep = flow.keepID, preview.refusal == nil else { return }
        let drop = keep == preview.keep.id ? preview.drop.id : preview.keep.id
        artistMerge?.isMerging = true
        submitArtistMerge(.init(type: .artistMerge, id: nextID(), keep: keep, drop: drop))
    }

    func undoArtistMerge() {
        guard let bridge, artistMergeNotice != nil, artistMerge == nil, !isUndoingArtistMerge else { return }
        let id = nextID()
        isUndoingArtistMerge = true
        artistMergeUndoRequest = id
        bridge.submit(.init(type: .artistMergeUndo, id: id))
    }

    private func submitArtistMerge(_ request: LibraryRequest) {
        guard let bridge else { return }
        artistMerge?.pending = request.id
        artistMerge?.error = nil
        bridge.submit(request)
    }

    private func receiveArtistMerge(_ event: LibraryEvent) {
        guard let id = event.requestId, let reply = event.mergeReply else { return }
        if id == artistMergeUndoRequest, case .undone = reply {
            artistMergeUndoRequest = nil
            isUndoingArtistMerge = false
            artistMergeExpiry?.cancel()
            artistMergeNotice = nil
            refreshItems()
            schedulePlaylistRefresh()
            return
        }
        guard var flow = artistMerge, flow.pending == id else { return }
        flow.pending = nil
        switch reply {
        case .candidates(let results):
            flow.candidates = results
        case .preview(let preview):
            flow.preview = preview
            let useOther = preview.drop.matched != preview.keep.matched
                ? preview.drop.matched : preview.drop.albums > preview.keep.albums
            flow.keepID = useOther ? preview.drop.id : preview.keep.id
        case .merged(let receipt):
            artistMerge = nil
            artistMergeNotice = receipt
            artistMergeExpiry?.cancel()
            artistMergeExpiry = Task { [weak self] in
                try? await Task.sleep(nanoseconds: receipt.undoMs * 1_000_000)
                guard !Task.isCancelled else { return }
                self?.artistMergeNotice = nil
            }
            refreshItems()
            schedulePlaylistRefresh()
            return
        case .undone:
            return
        }
        artistMerge = flow
    }

    func addFolder(_ url: URL, content: LibrarySource.Content = .video, replacingRoot: String? = nil) {
        guard let bridge, !isChangingSource else { return }
        shareActionError = nil
        let root = url.standardizedFileURL.path
        guard root != "/", !root.contains("\\") else {
            shareActionError = String(localized: "Choose a media folder with a supported path.")
            return
        }
        guard replacingRoot == nil || replacingRoot == root else {
            shareActionError = String(localized: "Select the original folder to restore access.")
            return
        }
        if let source = sources.first(where: { $0.isLocal && $0.root == root }), source.content != content {
            shareActionError = String(localized: "This folder is already in the library with a different media type.")
            return
        }
        do {
            let grant = try SecurityScopedGrant(url: url)
            let bookmark = try grant.bookmark()
            let id = nextID()
            sourceChange = SourceChange(requestID: id, root: root, previousBookmark: bookmarks[root], adding: true)
            isChangingSource = true
            bookmarks[root] = bookmark
            grants[root] = grant
            saveBookmarks()
            bridge.submit(LibraryRequest(type: .addFolder, id: id, path: root, content: content))
        } catch {
            shareActionError = error.localizedDescription
        }
    }

    func hasAccess(to source: LibrarySource) -> Bool {
        !source.isLocal || grants[source.root] != nil
    }

    func rescan(_ source: LibrarySource) {
        guard hasAccess(to: source) else { return }
        scanStatus[source.id] = ScanStatus(running: true, message: "")
        bridge?.submit(LibraryRequest(type: .rescan, id: nil, sourceId: source.id))
    }

    func remove(_ source: LibrarySource) {
        guard let bridge, !isChangingSource else { return }
        shareActionError = nil
        let id = nextID()
        sourceChange = SourceChange(requestID: id, root: source.isLocal ? source.root : nil,
                                    previousBookmark: nil, adding: false)
        isChangingSource = true
        bridge.submit(LibraryRequest(type: .removeFolder, id: id, sourceId: source.id))
    }

    var canSaveNetworkFolder: Bool {
        guard let folder = networkFolder else { return false }
        switch networkTarget {
        case .temporary: return true
        case .share(let id):
            return savedShares.first(where: { $0.id == id })?.folders.contains {
                $0.root.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ==
                folder.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            } == false
        default: return false
        }
    }

    var isBrowsingSavedSource: Bool {
        switch networkTarget {
        case .saved, .share: true
        default: false
        }
    }

    var isBrowsingScanFolders: Bool {
        if case .share = networkTarget { return true }
        return false
    }

    func removeShare(_ share: SavedNetworkShare) {
        changeShare(.shareRemove, share: share)
    }

    func updateSharePassword(_ share: SavedNetworkShare, password: String) {
        changeShare(.shareUpdatePassword, share: share, password: password)
    }

    func authorizeShare(_ share: SavedNetworkShare) {
        changeShare(.shareAuthorize, share: share)
    }

    private func changeShare(_ type: LibraryRequest.Kind, share: SavedNetworkShare, password: String? = nil) {
        guard let bridge, !isChangingSource, !isSavingNetworkFolder else { return }
        let id = nextID()
        shareActionError = nil
        shareChangeRequest = id
        isChangingSource = true
        bridge.submit(.init(type: type, id: id, shareId: share.id, password: password))
    }

    func listSMBShares(_ spec: NetworkSpec, password: String) {
        guard let bridge else { return }
        clearSMBLookup()
        let id = nextID()
        smbLookupRequest = id
        isListingSMBShares = true
        bridge.submit(LibraryRequest(type: .listSmbShares, id: id, spec: spec, password: password))
    }

    func clearSMBLookup() {
        smbLookupRequest = nil
        smbShares = nil
        smbLookupError = nil
        isListingSMBShares = false
    }

    func connectNetwork(_ spec: NetworkSpec, password: String) {
        disconnectNetwork()
        networkTarget = .temporary(spec, password: password)
        networkTitle = spec.host
        browseNetwork(path: "/")
    }

    func connectNetwork(_ source: LibrarySource) {
        disconnectNetwork()
        networkTarget = .saved(source.id)
        networkTitle = source.name
        browseNetwork(path: "")
    }

    func connectNetwork(_ share: SavedNetworkShare) {
        disconnectNetwork()
        networkTarget = .share(share.id)
        networkTitle = share.name
        browseNetwork(path: "/")
    }

    func disconnectNetwork() {
        bridge?.submit(LibraryRequest(type: .disconnectNetwork, id: networkRequest))
        clearSMBLookup()
        if playbackRequest?.fromNetworkBrowser == true {
            playbackRequest = nil
        }
        networkRequest = nil
        networkTarget = nil
        networkTitle = nil
        networkFolder = nil
        networkError = nil
        networkNotice = nil
        isBrowsingNetwork = false
    }

    func browseNetwork(path: String) {
        guard let bridge, let request = networkCommand(.browseNetwork, path: path) else { return }
        networkRequest = request.id
        networkError = nil
        networkNotice = nil
        isBrowsingNetwork = true
        bridge.submit(request)
    }

    func retrySavedNetworkFolder() {
        guard isBrowsingSavedSource else { return }
        browseNetwork(path: "")
    }

    func playNetwork(_ entry: NetworkEntry, session: MacPlaybackSession) {
        guard let bridge, let request = networkCommand(.openNetwork, path: entry.path),
              let id = request.id else { return }
        cancelPendingPlayback()
        session.checkpoint()
        networkError = nil
        playbackRequest = PlaybackRequest(id: id, source: nil, access: nil, startOver: false,
                                          fromNetworkBrowser: true)
        bridge.submit(request)
    }

    func saveNetworkFolder(content: LibrarySource.Content = .video) {
        guard let bridge, canSaveNetworkFolder, let folder = networkFolder,
              !isSavingNetworkFolder, !isChangingSource else { return }
        let id = nextID()
        let name = folder.path.split(separator: "/").last.map(String.init) ?? ""
        let selection = NewShareFolder(path: folder.path, content: content, name: name)
        let request: LibraryRequest
        switch networkTarget {
        case .temporary(let spec, let password):
            request = .init(type: .shareCreate, id: id, shareFolder: selection, spec: spec, password: password)
        case .share(let shareID):
            request = .init(type: .shareAddFolder, id: id, shareId: shareID, shareFolder: selection)
        default: return
        }
        networkSaveRequest = id
        networkError = nil
        networkNotice = nil
        isSavingNetworkFolder = true
        bridge.submit(request)
    }

    private func networkCommand(_ type: LibraryRequest.Kind, path: String) -> LibraryRequest? {
        guard let networkTarget else { return nil }
        let id = nextID()
        switch networkTarget {
        case .temporary(let spec, let password):
            return LibraryRequest(type: type, id: id, path: path, spec: spec, password: password)
        case .saved(let sourceID):
            return LibraryRequest(type: type, id: id, path: path, sourceId: sourceID)
        case .share(let shareID):
            guard type == .browseNetwork else { return nil }
            return LibraryRequest(type: .shareBrowse, id: id, path: path, shareId: shareID)
        }
    }

    func play(itemID: Int64, session: MacPlaybackSession, startOver: Bool = false, fileID: Int64? = nil) {
        play(itemID: itemID, access: nil, session: session, startOver: startOver, fileID: fileID)
    }

    func playMusic(itemID: Int64, startingAt trackID: Int64? = nil, versionID: Int64? = nil,
                   fileID: Int64? = nil, session: MacPlaybackSession, presentsPlayer: Bool = true) {
        guard let bridge, let id = beginMusicRequest(session: session, opensPlayer: true, presentsPlayer: presentsPlayer)
        else { return }
        bridge.submit(.init(type: .playMusic, id: id, itemId: itemID,
                            startTrackId: trackID, versionId: versionID, fileId: fileID))
    }

    func playTracks(startingAt trackID: Int64? = nil, session: MacPlaybackSession, presentsPlayer: Bool = true) {
        guard collection == .track, !items.isEmpty, let bridge,
              let id = beginMusicRequest(session: session, opensPlayer: true, presentsPlayer: presentsPlayer) else { return }
        bridge.submit(.init(type: .playTracks, id: id, startTrackId: trackID, sort: options.sort,
                            filter: options.queryFilter, text: options.terms))
    }

    func enqueueMusic(itemID: Int64, next: Bool, versionID: Int64? = nil, session: MacPlaybackSession) {
        guard let bridge, let musicQueue,
              let id = beginMusicRequest(session: session, opensPlayer: musicQueue.count == 0) else { return }
        bridge.submit(.init(type: .insertMusic, id: id, itemId: itemID, versionId: versionID, next: next))
    }

    private func containsMusicEntry(_ entry: MusicQueueEntry) -> Bool {
        musicQueue?.entries.contains {
            $0.index == entry.index && $0.trackId == entry.trackId && $0.fileId == entry.fileId
        } == true
    }

    func moveMusic(_ entry: MusicQueueEntry, to position: Int, session: MacPlaybackSession) {
        guard let bridge, let musicQueue, (0..<musicQueue.count).contains(position), entry.index != position,
              containsMusicEntry(entry), let id = beginMusicRequest(session: session) else { return }
        bridge.submit(.init(type: .moveMusic, id: id, from: entry.index, to: position))
    }

    func removeMusic(_ entry: MusicQueueEntry, session: MacPlaybackSession) {
        guard let bridge, let musicQueue, containsMusicEntry(entry) else { return }
        let removesPlaying = entry.index == musicQueue.position && musicPlayback != nil
        guard let id = beginMusicRequest(session: session, opensPlayer: removesPlaying && musicQueue.count > 1)
        else { return }
        if removesPlaying && musicQueue.count == 1 { closeMusic(session: session) }
        bridge.submit(.init(type: .removeMusic, id: id, position: entry.index))
    }

    func jumpToMusic(_ entry: MusicQueueEntry, session: MacPlaybackSession) {
        guard let bridge, containsMusicEntry(entry),
              let id = beginMusicRequest(session: session, opensPlayer: true, playlistKey: musicPlayback?.playlistKey) else { return }
        bridge.submit(.init(type: .jumpMusic, id: id, position: entry.index))
    }

    func clearMusicQueue(session: MacPlaybackSession) {
        guard let bridge, let musicQueue, musicQueue.count > 0,
              let id = beginMusicRequest(session: session) else { return }
        closeMusic(session: session)
        bridge.submit(.init(type: .clearMusic, id: id))
    }

    func setMusicQueueMode(shuffle: Bool? = nil, repeatMode: MusicRepeatMode? = nil, session: MacPlaybackSession) {
        guard let bridge, let musicQueue else { return }
        let shuffle = shuffle ?? musicQueue.shuffle
        let repeatMode = repeatMode ?? musicQueue.repeatMode
        guard shuffle != musicQueue.shuffle || repeatMode != musicQueue.repeatMode,
              let id = beginMusicRequest(session: session) else { return }
        bridge.submit(.init(type: .musicQueueMode, id: id, shuffle: shuffle, repeatMode: repeatMode))
    }

    func resumeMusicQueue(session: MacPlaybackSession) {
        guard let bridge, canResumeMusicQueue else { return }
        let afterEnd = musicPlayback?.ended == true
        guard let id = beginMusicRequest(session: session, opensPlayer: true,
                                         playlistKey: musicPlayback?.playlistKey) else { return }
        bridge.submit(.init(type: .resumeMusic, id: id, afterEnd: afterEnd))
    }

    private func beginMusicRequest(session: MacPlaybackSession, opensPlayer: Bool = false,
                                   presentsPlayer: Bool = false, automatic: Bool = false,
                                   playlistKey: String? = nil) -> UInt64? {
        guard bridge != nil, musicRequest == nil else { return nil }
        if opensPlayer && !automatic {
            cancelPendingPlayback()
            closeMusic(session: session)
        }
        let id = nextID()
        musicRequest = MusicRequest(id: id, opensPlayer: opensPlayer, presentsPlayer: presentsPlayer,
                                    automatic: automatic, playlistKey: playlistKey)
        if !opensPlayer, let music = session.music {
            waitingForMusicSuccessor = id
            music.discardFollowing()
        }
        return id
    }

    func playNextMusic(session: MacPlaybackSession) {
        guard canPlayNextMusic, musicPlayback?.mediaID == session.mediaID, let bridge,
              let id = beginMusicRequest(session: session, opensPlayer: true, playlistKey: musicPlayback?.playlistKey) else { return }
        bridge.submit(.init(type: .stepMusic, id: id))
    }

    func playPreviousMusic(session: MacPlaybackSession) {
        guard let bridge, let musicQueue, let music = session.music,
              musicPlayback?.mediaID == session.mediaID, !isChangingMusicQueue else { return }
        if music.status.position >= 3, !music.status.ended {
            music.seek(to: 0)
        } else if musicQueue.position > 0,
                  let id = beginMusicRequest(session: session, opensPlayer: true, playlistKey: musicPlayback?.playlistKey) {
            bridge.submit(.init(type: .stepMusic, id: id, previous: true))
        }
    }

    func toggleListeningFavorite(_ track: Int64) {
        if listeningFavorites.remove(track) == nil { listeningFavorites.insert(track) }
        defaults.set(listeningFavorites.sorted(), forKey: "ListeningRoomFavorites")
    }

    func loadListeningRoom() { requestListening(.visuals) }
    func loadListeningLyrics() { requestListening(.lyrics) }
    func loadListeningReverse() {
        requestListening(.album)
        requestListening(.backCover)
    }

    private func requestListening(_ kind: ListeningRequest, refresh: Bool = false) {
        guard let bridge, let ticket = musicPlayback?.ticket,
              listeningRequests[kind] == nil, refresh || !loadedListeningExtras.contains(kind) else { return }
        let id = nextID()
        let request: LibraryRequest
        switch kind {
        case .visuals:
            request = .init(type: .trackVisuals, id: id, itemId: ticket.entry.id, fileId: ticket.fileId ?? 0)
        case .album:
            guard ticket.entry.albumId > 0 else { return }
            request = .init(type: .albumDetail, id: id, itemId: ticket.entry.albumId)
        case .lyrics, .backCover:
            guard let file = ticket.fileId else { return }
            request = .init(type: .musicPlaybackSidecar, id: id, itemId: ticket.entry.id,
                            cover: kind == .backCover, fileId: file)
        }
        listeningRequests[kind] = id
        bridge.submit(request)
    }

    private func resetListeningRoom(keepAlbum: Bool = false) {
        listeningRequests.removeAll()
        loadedListeningExtras.removeAll()
        needsListeningVisualRefresh = false
        listeningVisuals = nil
        listeningLyrics = nil
        listeningBackCover = nil
        if keepAlbum, listeningAlbum != nil {
            loadedListeningExtras.insert(.album)
        } else {
            listeningAlbum = nil
        }
    }

    private func advanceMusicIfReady(session: MacPlaybackSession) {
        guard let bridge, let musicPlayback, musicPlayback.ended, musicPlayback.mediaID == session.mediaID,
              musicQueue?.hasFollowing == true, playbackRequest == nil,
              let id = beginMusicRequest(session: session, opensPlayer: true, automatic: true,
                                         playlistKey: musicPlayback.playlistKey) else { return }
        bridge.submit(.init(type: .finishMusic, id: id, ticket: musicPlayback.ticket.ticket))
    }

    func play(_ item: RecentVideo, session: MacPlaybackSession, startOver: Bool = false) {
        let access = fileBookmark(for: item.path).flatMap { try? SecurityScopedGrant.resolve($0).grant }
        play(itemID: item.id, access: access, session: session, startOver: startOver)
    }

    func enqueue(_ entry: PlaybackQueueEntry, next: Bool) {
        playbackQueue.insert(entry, at: next ? 0 : playbackQueue.endIndex)
    }

    func moveInQueue(from offsets: IndexSet, to destination: Int) {
        playbackQueue.move(fromOffsets: offsets, toOffset: destination)
    }

    func moveInQueue(_ entry: PlaybackQueueEntry, by step: Int) {
        guard let current = playbackQueue.firstIndex(where: { $0.id == entry.id }),
              playbackQueue.indices.contains(current + step) else { return }
        playbackQueue.swapAt(current, current + step)
    }

    func removeFromQueue(_ entry: PlaybackQueueEntry) {
        if playbackRequest?.queueEntryID == entry.id { cancelPendingPlayback() }
        playbackQueue.removeAll { $0.id == entry.id }
    }

    func clearPlaybackQueue() {
        if playbackRequest?.queueEntryID != nil { cancelPendingPlayback() }
        playbackQueue.removeAll()
    }

    func playQueued(_ entry: PlaybackQueueEntry, session: MacPlaybackSession) {
        guard !isPreparingPlayback, playbackQueue.contains(where: { $0.id == entry.id }) else { return }
        playQueueEntry(entry, session: session, queued: true, presentsPlayer: true)
    }

    func playNext(session: MacPlaybackSession) {
        guard !isPreparingPlayback else { return }
        if let entry = playbackQueue.first {
            playQueueEntry(entry, session: session, queued: true, presentsPlayer: true)
        } else if let episode = followingEpisode {
            playQueueEntry(episode, session: session, queued: false, presentsPlayer: true)
        }
    }

    func playFollowingEpisode(session: MacPlaybackSession) {
        guard !isPreparingPlayback, let followingEpisode else { return }
        playQueueEntry(followingEpisode, session: session, queued: false, presentsPlayer: true)
    }

    private func playQueueEntry(_ entry: PlaybackQueueEntry, session: MacPlaybackSession,
                                queued: Bool, presentsPlayer: Bool) {
        let access = entry.filePath.flatMap { fileBookmark(for: $0) }
            .flatMap { try? SecurityScopedGrant.resolve($0).grant }
        play(itemID: entry.itemID, access: access, session: session, startOver: false,
             fileID: entry.fileID, queueEntryID: queued ? entry.id : nil, presentsPlayer: presentsPlayer)
    }

    private func advanceAfterPlayback(mediaID: UUID, session: MacPlaybackSession) {
        guard session.mediaID == mediaID else { return }
        if let current = bookPlayback, !current.finished {
            let nextIndex = current.part + 1
            if current.ticket.files.indices.contains(nextIndex) {
                let position = current.ticket.files[nextIndex].startMs
                let sleepsHere = bookSleep == .chapter(position)
                if sleepsHere { setBookSleep(nil, session: session) }
                openBookPart(current.ticket, index: nextIndex, position: position, speed: current.speed,
                             startsPaused: sleepsHere, session: session)
            } else {
                bookPlayback?.finished = true
                setBookSleep(nil, session: session)
            }
            return
        }
        if musicPlayback?.mediaID == mediaID {
            musicPlayback?.ended = true
            advanceMusicIfReady(session: session)
            return
        }
        guard !isPreparingPlayback else { return }
        if let entry = playbackQueue.first {
            playQueueEntry(entry, session: session, queued: true, presentsPlayer: false)
        } else if autoplayNextEpisode {
            if let episode = followingEpisode {
                playQueueEntry(episode, session: session, queued: false, presentsPlayer: false)
            } else if followingEpisodeRequest != nil {
                autoplayAfterLookup = mediaID
            }
        }
    }

    private func play(itemID: Int64, access: SecurityScopedGrant?, session: MacPlaybackSession, startOver: Bool,
                      fileID: Int64? = nil, queueEntryID: UUID? = nil, presentsPlayer: Bool = true) {
        guard let bridge else { return }
        cancelPendingPlayback()
        session.checkpoint()
        let id = nextID()
        playbackRequest = PlaybackRequest(id: id, source: nil, access: access, startOver: startOver,
                                          queueEntryID: queueEntryID, presentsPlayer: presentsPlayer)
        bridge.submit(LibraryRequest(type: .play, id: id, itemId: itemID, fileId: fileID))
    }

    func open(_ source: MediaSource, session: MacPlaybackSession) {
        cancelPendingPlayback()
        let ext = source.url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        guard source.url.isFileURL, ext == "mkv" || type?.conforms(to: .movie) == true else {
            leaveMusicPlayback()
            session.open(source)
            didOpenPlayback()
            return
        }
        start(session: session)
        guard let bridge else {
            leaveMusicPlayback()
            session.open(source)
            didOpenPlayback()
            return
        }
        session.checkpoint()
        let access = try? SecurityScopedGrant(url: source.url, requiresScope: false)
        rememberFile(access)
        let id = nextID()
        playbackRequest = PlaybackRequest(id: id, source: source, access: access, startOver: false)
        bridge.submit(LibraryRequest(type: .openPath, id: id, path: source.url.path))
    }

    func setWatched(_ watched: Bool, itemID: Int64) {
        bridge?.submit(LibraryRequest(type: .setWatched, id: nil, itemId: itemID, watched: watched))
    }

    private func cancelPendingPlayback() {
        playbackRequest = nil
        bookPlayRequest = nil
        musicRequest?.cancelled = true
        autoplayAfterLookup = nil
    }

    func stopPlayback(session: MacPlaybackSession) {
        cancelPendingPlayback()
        leaveMusicPlayback()
        followingEpisodeRequest = nil
        followingEpisode = nil
        session.close()
        clearBookPlayback()
    }

    private func leaveMusicPlayback() {
        musicPlayback = nil
        resetListeningRoom()
        waitingForMusicSuccessor = nil
    }

    private func closeMusic(session: MacPlaybackSession) {
        guard musicPlayback != nil else { return }
        leaveMusicPlayback()
        session.close()
    }

    private func openMusic(_ track: MusicTicket, next: MusicTicket?, startAt: UInt64,
                           playlistKey: String?, session: MacPlaybackSession) {
        guard let bridge else {
            release(track.ticket)
            if let next { release(next.ticket) }
            return
        }
        waitingForMusicSuccessor = nil
        session.openMusic(track: track, next: next, startAt: startAt, library: bridge) { [weak self] mediaID, track in
            guard let self, self.musicPlayback != nil else { return }
            self.resetListeningRoom(keepAlbum: self.nowPlayingMusic?.albumId == track.entry.albumId)
            self.musicPlayback = MusicPlayback(mediaID: mediaID, ticket: track, playlistKey: playlistKey)
            bridge.submit(.init(type: .advanceMusic, id: nil, ticket: track.ticket))
        }
        musicPlayback = MusicPlayback(mediaID: session.mediaID, ticket: track, playlistKey: playlistKey)
        if let failure = session.playbackFailure { errorMessage = failure }
    }

    private func receiveMusic(_ tickets: MusicTickets, session: MacPlaybackSession) {
        switch tickets.action {
        case .play:
            guard let request = musicRequest, request.id == tickets.requestId else {
                if let current = tickets.current { release(current.ticket) }
                if let next = tickets.next { release(next.ticket) }
                return
            }
            musicRequest = nil
            guard let track = tickets.current, !request.cancelled else {
                if let current = tickets.current { release(current.ticket) }
                if let next = tickets.next { release(next.ticket) }
                return
            }
            openMusic(track, next: tickets.next, startAt: tickets.startMs ?? 0,
                      playlistKey: request.playlistKey, session: session)
            didOpenPlayback(presentsPlayer: request.presentsPlayer)
        case .next:
            if let waitingForMusicSuccessor, waitingForMusicSuccessor != tickets.requestId {
                if let next = tickets.next { release(next.ticket) }
                return
            }
            waitingForMusicSuccessor = nil
            guard let ticket = tickets.currentTicket, let music = session.music,
                  let musicPlayback, musicPlayback.ticket.ticket == ticket,
                  musicPlayback.mediaID == session.mediaID, !musicPlayback.ended else {
                if let next = tickets.next { release(next.ticket) }
                return
            }
            music.replaceFollowing(tickets.next, for: ticket)
        case .stop:
            guard let request = musicRequest, request.id == tickets.requestId else { return }
            musicRequest = nil
            closeMusic(session: session)
        }
    }

    private func didOpenPlayback(itemID: Int64? = nil, request: PlaybackRequest? = nil, presentsPlayer: Bool = true) {
        clearBookPlayback()
        followingEpisodeRequest = nil
        followingEpisode = nil
        autoplayAfterLookup = nil
        if let entryID = request?.queueEntryID {
            playbackQueue.removeAll { $0.id == entryID }
        }
        if presentsPlayer && request?.presentsPlayer != false {
            playerPresentation = UUID()
        }
        if let itemID, let bridge {
            let id = nextID()
            followingEpisodeRequest = id
            bridge.submit(.init(type: .followingEpisode, id: id, itemId: itemID))
        }
    }

    private func receive(_ event: LibraryEvent, session: MacPlaybackSession) {
        switch event.type {
        case .sources:
            guard let id = event.requestId, let newSources = event.sources else { return }
            if id >= lastSourceResponse {
                sources = newSources
                lastSourceResponse = id
                let sourceIDs = Set(newSources.map(\.id))
                scanStatus = scanStatus.filter { sourceIDs.contains($0.key) }
                if id == sourceRequest, sourceChange == nil {
                    pruneBookmarks(for: newSources)
                }
            }
            if let change = sourceChange, change.requestID == id {
                finishSourceChange(change, succeeded: true)
            }
        case .shareOverview:
            guard let id = event.requestId, let overview = event.shareOverview else { return }
            if id >= lastShareResponse {
                lastShareResponse = id
                savedShares = overview.shares
                sourceOverviewLoaded = true
                sourceOverviewError = nil
            }
            if networkSaveRequest == id {
                networkSaveRequest = nil
                isSavingNetworkFolder = false
                networkNotice = String(localized: "Folder added to the scan list.")
                refreshSources()
            }
            if shareChangeRequest == id {
                shareChangeRequest = nil
                isChangingSource = false
                refreshSources()
            }
        case .page:
            if let id = event.requestId, let collection = homeRequests.removeValue(forKey: id) {
                homeItems[collection] = event.items.map { Array($0.prefix(2)) }
                return
            }
            if let id = event.requestId, id == homeListeningRequest {
                homeListeningRequest = nil
                homeListening = event.items?.first
                return
            }
            if let id = event.requestId, id == followingEpisodeRequest {
                followingEpisodeRequest = nil
                followingEpisode = event.items?.first.map { PlaybackQueueEntry($0) }
                if let mediaID = autoplayAfterLookup {
                    autoplayAfterLookup = nil
                    advanceAfterPlayback(mediaID: mediaID, session: session)
                }
                return
            }
            if let id = event.requestId, let collection = searchRequests.removeValue(forKey: id) {
                searchResults[collection] = event.items ?? []
                finishSearchRequest()
                return
            }
            guard let id = event.requestId, id == catalogPages.requestID,
                  let items = event.items, let total = event.total else { return }
            if catalogPages.receive(items, total: total, id: id, revision: catalogRevision) {
                loadCatalogPage()
            }
        case .detail:
            guard let id = event.requestId else { return }
            if let lookup = navigationDetailRequest, lookup.id == id {
                navigationDetailRequest = nil
                lookup.reply(event.detail)
                return
            }
            guard let detail = event.detail else { return }
            if id == inspectedEpisodeRequest {
                inspectedEpisodeRequest = nil
                inspectedEpisode = detail
                inspectedEpisodeError = nil
                if needsInspectedEpisodeRefresh { refreshInspectedEpisode() }
                return
            }
            guard id == detailRequest else { return }
            detailRequest = nil
            self.detail = detail
            refreshOfflineGroups()
            if needsDetailRefresh { refreshDetail() }
        case .albumDetail:
            if let id = event.requestId, id == listeningRequests[.album] {
                listeningRequests[.album] = nil
                loadedListeningExtras.insert(.album)
                listeningAlbum = event.album
                return
            }
            guard event.requestId == detailRequest, let album = event.album else { return }
            detailRequest = nil
            self.album = album
            if albumVersionID != nil { albumVersionID = album.versionId > 0 ? album.versionId : nil }
            isSwitchingAlbumFormat = false
            if needsDetailRefresh { refreshDetail() }
        case .artistArtwork:
            guard let id = event.requestId, let continuation = artworkRequests.removeValue(forKey: id) else { return }
            if let artwork = event.artwork {
                continuation.resume(returning: artwork)
            } else {
                continuation.resume(throwing: ArtistArtworkError.unavailable)
            }
        case .artistDetail:
            guard let id = event.requestId, let artist = event.artist else { return }
            if artistNameEdit?.pending == id {
                artistNameEdit = nil
                if detailKind == .artist && detailID == artist.id {
                    detailRequest = nil
                    self.artist = artist
                }
                refreshItems()
                schedulePlaylistRefresh()
                return
            }
            guard id == detailRequest else { return }
            detailRequest = nil
            self.artist = artist
            if needsDetailRefresh { refreshDetail() }
        case .artistMerge:
            receiveArtistMerge(event)
        case .audioMetadata:
            guard event.requestId == audioMetadataRequest else { return }
            audioMetadataRequest = nil
            audioMetadataOnline = event.online
        case .musicKeys:
            guard let keys = event.musicKeys, event.requestId == 0 || event.requestId == artistMetadataRequest else { return }
            artistMetadataKeys = keys
            if event.requestId == artistMetadataRequest {
                finishArtistMetadataRequest(message: keys.message.isEmpty ? nil : keys.message)
            }
        case .musicMatchingStatus:
            guard let id = event.requestId, id == musicMatchingRequest, let status = event.musicMatching else { return }
            musicMatchingRequest = nil
            isChangingMusicRematch = false
            musicMatchingReadError = nil
            if status != musicMatchingStatus { musicMatchingStatus = status }
        case .musicReview:
            guard let id = event.requestId, id == musicReviewRequest else { return }
            musicReviewRequest = nil
            if isReviewingMusicMatches {
                musicReviewAlbums = event.reviewAlbums
                musicReviewError = nil
                if needsMusicReviewRefresh { refreshMusicReview() }
            }
        case .bookDetail:
            guard let book = event.book else { return }
            if event.requestId == bookMatchRequest {
                bookMatchRequest = nil
                bookMatchCompleted = true
            } else if event.requestId == detailRequest {
                detailRequest = nil
            } else {
                return
            }
            guard detailID == book.id else { return }
            self.book = book
            refreshOfflineGroups()
            if needsDetailRefresh { refreshDetail() }
        case .bookGroup:
            guard event.requestId == detailRequest, let group = event.bookGroup else { return }
            detailRequest = nil
            bookGroup = group
            if needsDetailRefresh { refreshDetail() }
        case .bookTicket:
            guard event.requestId == bookPlayRequest, let ticket = event.bookTicket else { return }
            bookPlayRequest = nil
            guard let index = ticket.part(at: ticket.positionMs) else {
                errorMessage = String(localized: "The audiobook has no playable files.")
                return
            }
            clearBookPlayback()
            leaveMusicPlayback()
            followingEpisodeRequest = nil
            followingEpisode = nil
            openBookPart(ticket, index: index, position: ticket.positionMs,
                         speed: ticket.speed ?? audiobookPreferences.defaultSpeed, session: session)
            playerPresentation = UUID()
        case .continueSeries:
            guard event.requestId == bookPlayRequest else { return }
            bookPlayRequest = nil
            if let itemID = event.itemId, itemID > 0 {
                playBook(itemID, session: session)
            } else {
                errorMessage = String(localized: "Every book in this series is finished.")
            }
        case .bookCandidates:
            guard event.requestId == bookMatchRequest else { return }
            bookMatchRequest = nil
            bookMatchResults = event.bookCandidates?.candidates ?? []
        case .playlistList:
            guard let id = event.requestId, let list = event.playlists else { return }
            if let mutation = playlistMutation, mutation.id == id, case .delete(let key) = mutation.action {
                playlistMutation = nil
                playlistListRequest = nil
                if playlistKey == key { showMusicPlaylist(nil) }
            } else {
                guard playlistListRequest == id else { return }
                playlistListRequest = nil
            }
            musicPlaylists = list
        case .playlistDetail:
            guard let id = event.requestId, let playlist = event.playlist else { return }
            if let mutation = playlistMutation, mutation.id == id {
                playlistMutation = nil
                switch mutation.action {
                case .create:
                    if collection == .playlist { playlistKey = playlist.card.key }
                case .add:
                    playlistAddition = nil
                case .update, .delete:
                    break
                }
                refreshMusicPlaylists()
            } else {
                guard playlistDetailRequest == id else { return }
                playlistDetailRequest = nil
            }
            if playlistKey == playlist.card.key { musicPlaylist = playlist }
        case .playlistSaved:
            guard playlistSaveRequest == event.requestId else { return }
            playlistSaveRequest = nil
            if let started = event.started, started > 0 {
                playlistNotice = String(localized: "Saving \(started) tracks. See Downloads for progress.")
            } else {
                playlistNotice = String(localized: "These tracks are already saved or on this Mac.")
            }
        case .musicQueue:
            guard let queue = event.musicQueue else { return }
            musicQueue = queue
            if let request = musicRequest, request.id == event.requestId, !queue.replacesPlayback {
                musicRequest = nil
                if !request.automatic { advanceMusicIfReady(session: session) }
            }
        case .musicTags:
            if let id = event.requestId, let reply = event.tagReply {
                musicTagEditor?.receive(reply, id: id)
            }
        case .musicTickets:
            if let tickets = event.musicTickets { receiveMusic(tickets, session: session) }
        case .episodes:
            guard let id = event.requestId, id == episodePages.requestID,
                  let items = event.items, let total = event.total else { return }
            if episodePages.receive(items, total: total, id: id, revision: catalogRevision) {
                loadEpisodePage()
            }
        case .keyStatus:
            hasMetadataKey = event.hasKey
            metadataKeyFromEnvironment = event.fromEnv ?? false
            metadataNeedsKeychainAccess = event.keyState == "unavailable"
            if event.requestId == metadataRequest {
                metadataRequest = nil
                isSavingMetadataKey = false
                metadataMessage = event.message?.isEmpty == false ? event.message : nil
            }
        case .matching:
            receiveMatch(event)
        case .networkFolder:
            guard let id = event.requestId, id == networkRequest, let path = event.path,
                  let entries = event.entries else { return }
            networkRequest = nil
            isBrowsingNetwork = false
            networkFolder = NetworkFolder(path: path, parent: event.parent ?? "", entries: entries)
        case .shareFolders:
            guard let id = event.requestId, id == networkRequest, let page = event.shareFolders else { return }
            networkRequest = nil
            isBrowsingNetwork = false
            networkFolder = NetworkFolder(path: page.path, parent: page.parent, entries: page.folders.map {
                NetworkEntry(name: $0.name, path: $0.path, isDir: true, isVideo: false, size: 0,
                             guess: $0.guess, alreadyScanned: !$0.inLibrary.isEmpty)
            })
        case .networkShares:
            guard let id = event.requestId, id == smbLookupRequest else { return }
            smbLookupRequest = nil
            isListingSMBShares = false
            smbShares = event.shares ?? []
        case .playback:
            guard let ticket = event.ticket else { return }
            guard let request = playbackRequest, request.id == event.requestId else {
                release(ticket)
                return
            }
            playbackRequest = nil
            let tracks = PlaybackTracks(subtitles: event.subtitles ?? [], audioLanguages: event.audioLanguages ?? [],
                                        subtitleLanguages: event.subtitleLanguages ?? [],
                                        preferences: event.trackPreferences ?? TrackPreferences())
            if let stream = event.streamUrl, let bridge,
               let source = MediaSource(catalogStream: stream, title: event.title ?? "") {
                leaveMusicPlayback()
                session.open(source, startAt: request.startOver ? 0 : (event.resumeMs ?? 0),
                             tracking: .init(ticket: ticket, library: bridge), tracks: tracks,
                             recordProgress: event.tracked == true)
                didOpenPlayback(itemID: event.itemId, request: request)
                return
            }
            guard let path = event.path, let bridge else {
                release(ticket)
                errorMessage = String(localized: "The library did not return a playable file.")
                return
            }
            let url = URL(fileURLWithPath: path)
            let selectedURL = request.access?.url ?? request.source?.url
            let originalURL = selectedURL?.standardizedFileURL == url.standardizedFileURL ? selectedURL : nil
            guard let source = MediaSource(fileURL: originalURL ?? url) else {
                release(ticket)
                return
            }
            leaveMusicPlayback()
            session.open(source, startAt: request.startOver ? 0 : (event.resumeMs ?? 0),
                         tracking: .init(ticket: ticket, library: bridge), access: request.access, tracks: tracks)
            didOpenPlayback(itemID: event.itemId, request: request)
        case .continueWatching:
            guard let id = event.requestId, id == recentRequest, let items = event.recent else { return }
            recent = items
        case .scan:
            guard let id = event.sourceId, let running = event.running else { return }
            scanStatus[id] = ScanStatus(running: running, message: event.message ?? "")
            refreshSources()
            if !running {
                refreshPage()
                refreshOfflineGroups()
                schedulePlaylistRefresh()
            }
        case .changed:
#if COYOTL_MAC_APP_STORE
            artistArtworkRevision &+= 1
#endif
            refreshSources()
            refreshItems()
            refreshOfflineGroups()
            schedulePlaylistRefresh()
            refreshMusicReview()
        case .watchStateChanged:
            refreshItems()
            schedulePlaylistRefresh()
            if let item = event.itemId, let track = nowPlayingMusic,
               item == track.id || item == track.artistId || item == track.albumId {
                if listeningRequests[.visuals] != nil { needsListeningVisualRefresh = true }
                else if loadedListeningExtras.contains(.visuals) { requestListening(.visuals, refresh: true) }
            }
        case .musicPresentation:
            guard let id = event.requestId, let kind = listeningRequests.first(where: { $0.value == id })?.key else { return }
            listeningRequests[kind] = nil
            loadedListeningExtras.insert(kind)
            switch kind {
            case .visuals:
                listeningVisuals = event.presentation
                if needsListeningVisualRefresh {
                    needsListeningVisualRefresh = false
                    requestListening(.visuals, refresh: true)
                }
            case .lyrics:
                listeningLyrics = ListeningLyric.parse(event.presentation?.lyrics ?? "")
            case .backCover:
                listeningBackCover = event.presentation?.bytes.map { Data($0) }
            case .album:
                break
            }
        case .downloads:
            guard let id = event.requestId else { return }
            if downloadsRequest == id {
                downloadsRequest = nil
                isLoadingDownloads = false
                receiveDownloads(event, id: id)
                if needsDownloadsRefresh { refreshDownloads() }
            } else if let change = storageChange, change.id == id {
                finishStorageChange(change)
                receiveDownloads(event, id: id)
                refreshDownloads()
            } else if let request = pendingExport, request.id == id {
                exportGrants[request.folder.path] = request.grant
                pendingExport = nil
                receiveDownloads(event, id: id)
                refreshDownloads()
            } else if offlineActions.removeValue(forKey: id) != nil {
                refreshDownloads()
                refreshOfflineGroups()
            }
        case .downloadsChanged:
            refreshDownloads()
            refreshOfflineGroups()
        case .exportConflict:
            guard pendingExport?.id == event.requestId, let paths = event.paths, !paths.isEmpty else { return }
            exportConflicts = paths
        case .offlineGroupState:
            guard let itemID = event.itemId, let id = event.requestId,
                  offlineGroupRequests[itemID] == id, let state = event.offlineGroupState else { return }
            offlineGroupRequests[itemID] = nil
            if offlineGroupStates[itemID] != state { offlineGroupStates[itemID] = state }
            if pendingOfflineGroupRefresh.remove(itemID) != nil { requestOfflineGroup(itemID) }
        case .error:
            guard let id = event.requestId else { return }
            if let artwork = artworkRequests.removeValue(forKey: id) {
                artwork.resume(throwing: ArtistArtworkError.message(event.message ?? String(localized: "Artwork is unavailable.")))
                return
            }
            if let kind = listeningRequests.first(where: { $0.value == id })?.key {
                listeningRequests[kind] = nil
                loadedListeningExtras.insert(kind)
                if kind == .lyrics { listeningLyrics = [] }
                return
            }
            if id == musicReviewRequest {
                musicReviewRequest = nil
                if isReviewingMusicMatches {
                    musicReviewError = event.message ?? String(localized: "Couldn’t load the MusicBrainz review list.")
                    if needsMusicReviewRefresh { refreshMusicReview() }
                }
                return
            }
            if id == musicMatchingRequest {
                musicMatchingRequest = nil
                let message = event.message ?? String(localized: "Couldn’t update MusicBrainz matching.")
                if isChangingMusicRematch { musicRematchError = message }
                else { musicMatchingReadError = message }
                isChangingMusicRematch = false
                return
            }
            if musicTagEditor?.fail(id: id, message: event.message) == true { return }
            if artistNameEdit?.pending == id {
                artistNameEdit?.pending = nil
                artistNameEdit?.error = event.message
                return
            }
            if artistMerge?.pending == id {
                artistMerge?.pending = nil
                artistMerge?.isMerging = false
                artistMerge?.error = event.message
                return
            }
            if artistMergeUndoRequest == id {
                artistMergeUndoRequest = nil
                isUndoingArtistMerge = false
                errorMessage = event.message
                return
            }
            if musicMatching?.pending?.id == id {
                musicMatching?.pending = nil
                musicMatching?.error = event.message
                return
            }
            if receivePlaylistError(id, message: event.message) { return }
            if let change = sourceChange, change.requestID == id {
                finishSourceChange(change, succeeded: false)
                shareActionError = event.message
                return
            } else if shareChangeRequest == id {
                shareChangeRequest = nil
                isChangingSource = false
                shareActionError = event.message
                refreshSources()
                return
            } else if shareOverviewRequest == id {
                sourceOverviewLoaded = true
                sourceOverviewError = event.message
                return
            } else if networkRequest == id {
                networkRequest = nil
                isBrowsingNetwork = false
                networkError = event.message
                return
            } else if networkSaveRequest == id {
                networkSaveRequest = nil
                isSavingNetworkFolder = false
                networkError = event.message
                return
            } else if smbLookupRequest == id {
                smbLookupRequest = nil
                isListingSMBShares = false
                smbLookupError = event.message
                return
            } else if matching?.pending?.id == id {
                matching?.pending = nil
                matching?.error = event.message
                return
            } else if artistMetadataRequest == id {
                finishArtistMetadataRequest(message: event.message ?? String(localized: "Couldn’t load artist metadata settings."))
                return
            } else if audioMetadataRequest == id {
                audioMetadataRequest = nil
            } else if bookMatchRequest == id {
                bookMatchRequest = nil
                bookMatchError = event.message
                return
            } else if bookPlayRequest == id {
                bookPlayRequest = nil
            } else if let lookup = navigationDetailRequest, lookup.id == id {
                navigationDetailRequest = nil
                lookup.reply(nil)
                return
            } else if inspectedEpisodeRequest == id {
                inspectedEpisodeRequest = nil
                if inspectedEpisode == nil {
                    inspectedEpisodeError = String(localized: "Couldn’t load the episode’s media information.")
                }
                if needsInspectedEpisodeRefresh { refreshInspectedEpisode() }
                return
            } else if detailRequest == id {
                detailRequest = nil
                detailError = event.message
                if isSwitchingAlbumFormat {
                    albumVersionID = album?.versionId
                    isSwitchingAlbumFormat = false
                }
                return
            } else if episodePages.requestID == id {
                episodePages.fail(id: id, message: event.message ?? String(localized: "Couldn’t load episodes."))
                return
            } else if metadataRequest == id {
                metadataRequest = nil
                isSavingMetadataKey = false
                metadataMessage = event.message
                return
            } else if let change = storageChange, change.id == id {
                finishStorageChange(change, error: event.message ?? String(localized: "Couldn’t update offline storage."))
                refreshDownloads()
                return
            } else if pendingExport?.id == id {
                pendingExport = nil
                refreshDownloads()
            } else if let request = musicRequest, request.id == id {
                musicRequest = nil
                if waitingForMusicSuccessor == id { waitingForMusicSuccessor = nil }
                if request.cancelled { return }
                if !request.automatic { advanceMusicIfReady(session: session) }
            } else if waitingForMusicSuccessor == id {
                waitingForMusicSuccessor = nil
                advanceMusicIfReady(session: session)
            } else if catalogPages.requestID == id {
                catalogPages.fail(id: id, message: event.message ?? String(localized: "Couldn’t load the library."))
                return
            } else if searchRequests.removeValue(forKey: id) != nil {
                finishSearchRequest()
            } else if id == homeListeningRequest {
                homeListeningRequest = nil
                return
            } else if homeRequests.removeValue(forKey: id) != nil {
                return
            } else if downloadsRequest == id {
                downloadsRequest = nil
                isLoadingDownloads = false
            } else if offlineActions.removeValue(forKey: id) != nil {
                refreshDownloads()
                refreshOfflineGroups()
            } else if let group = offlineGroupRequests.first(where: { $0.value == id }) {
                offlineGroupRequests[group.key] = nil
                pendingOfflineGroupRefresh.remove(group.key)
            } else if followingEpisodeRequest == id {
                followingEpisodeRequest = nil
                let waiting = autoplayAfterLookup != nil
                autoplayAfterLookup = nil
                if !waiting { return }
            } else if let request = playbackRequest, request.id == id {
                playbackRequest = nil
                if let source = request.source {
                    leaveMusicPlayback()
                    session.open(source, access: request.access)
                    didOpenPlayback(request: request)
                    return
                }
            } else if id != 0, id != sourceRequest, id != recentRequest {
                return
            }
            errorMessage = event.message
        }
    }

    func refreshSources() {
        guard let bridge else { return }
        let id = nextID()
        sourceRequest = id
        bridge.submit(LibraryRequest(type: .sources, id: id))
        let overviewID = nextID()
        shareOverviewRequest = overviewID
        bridge.submit(.init(type: .shareOverview, id: overviewID))
    }

    private func submitMatch(_ request: LibraryRequest) {
        guard let bridge, let id = request.id else { return }
        matching?.error = nil
        matching?.pending = LibraryMatchPending(id: id, action: request.type)
        bridge.submit(request)
    }

    private func submitMusicMatch(_ request: LibraryRequest) {
        guard let bridge, let id = request.id else { return }
        musicMatching?.error = nil
        musicMatching?.pending = LibraryMatchPending(id: id, action: request.type)
        bridge.submit(request)
    }

    private func receiveMatch(_ event: LibraryEvent) {
        guard let id = event.requestId, let reply = event.matching else { return }
        if var musicFlow = musicMatching, musicFlow.pending?.id == id {
            musicFlow.pending = nil
            switch reply {
            case .musicSearch(let results): musicFlow.search = results
            case .albumPreview(let preview): musicFlow.preview = preview
            case .choose(let outcome):
                musicFlow.completedID = outcome.newItemId
                if musicFlow.reviewRevision != nil {
                    musicReviewAlbums?.removeAll(where: { $0.id == musicFlow.itemID })
                    refreshMusicReview()
                    refreshMusicMatching()
                }
                refreshItems()
            case .again(let outcome):
                if let result = outcome.result {
                    musicFlow.rematchResult = result
                    if result == .newly || result == .changed {
                        musicFlow.completedID = outcome.newItemId
                        refreshItems()
                    }
                } else {
                    musicFlow.error = String(localized: "The library returned an incomplete MusicBrainz response.")
                }
            case .search, .preview:
                musicFlow.error = String(localized: "The library returned an unexpected MusicBrainz response.")
            }
            musicMatching = musicFlow
            if musicFlow.mode == .automatic && musicFlow.rematchResult == .review { openMusicMatchSearch() }
            return
        }
        guard var flow = matching, flow.pending?.id == id else { return }
        flow.pending = nil
        switch reply {
        case .search(let results):
            flow.search = results
        case .preview(let preview):
            flow.preview = preview
        case .choose(let outcome):
            flow.completedID = outcome.newItemId
            refreshItems()
        case .again(let outcome):
            flow.search = nil
            switch outcome.result {
            case .newly, .changed:
                flow.completedID = outcome.newItemId
            case .review:
                flow.message = String(localized: "Several matches fit. Search to choose one.")
            case .notFound:
                flow.message = String(localized: "The current match was kept. Search for another match.")
            case .unchanged, .locked, nil:
                flow.message = String(localized: "The current match was kept.")
            }
            refreshItems()
        case .musicSearch, .albumPreview:
            flow.error = String(localized: "The library returned an unexpected video match response.")
        }
        matching = flow
    }

    private func refreshRecent() {
        guard let bridge else { return }
        let id = nextID()
        recentRequest = id
        bridge.submit(LibraryRequest(type: .continueWatching, id: id))
    }

    private func release(_ ticket: UInt64) {
        bridge?.submit(LibraryRequest(type: .releaseTicket, id: nil, ticket: ticket))
    }

    private func refreshPage() {
        catalogRevision += 1
        catalogPages.invalidate()
        if !isLoadingPage { loadCatalogPage() }
    }

    private func refreshItems() {
        refreshPage()
        refreshRecent()
        refreshDetail()
        refreshInspectedEpisode()
        if isSearching {
            needsSearchRefresh = true
        } else if !searchResults.isEmpty {
            refreshSearch()
        }
        if seasonID != nil {
            episodePages.invalidate()
            if !isLoadingEpisodes { loadEpisodePage() }
        }
    }

    private func refreshDetail() {
        guard let bridge, let detailID else { return }
        if detailRequest != nil {
            needsDetailRefresh = true
            return
        }
        let id = nextID()
        detailRequest = id
        detailError = nil
        needsDetailRefresh = false
        bridge.submit(LibraryRequest(type: detailKind.request, id: id, itemId: detailID, versionId: albumVersionID))
    }

    private func finishSourceChange(_ change: SourceChange, succeeded: Bool) {
        if change.adding && !succeeded, let root = change.root {
            bookmarks[root] = change.previousBookmark
            grants[root] = change.previousBookmark.flatMap { try? SecurityScopedGrant.resolve($0).grant }
        } else if !change.adding && succeeded {
            if let root = change.root {
                bookmarks.removeValue(forKey: root)
                grants.removeValue(forKey: root)
            }
            if case .saved(let id) = networkTarget, !sources.contains(where: { $0.id == id }) {
                disconnectNetwork()
            }
        }
        sourceChange = nil
        isChangingSource = false
        saveBookmarks()
        refreshSources()
        refreshPage()
    }

    private func restoreBookmarks() {
        bookmarks = defaults.dictionary(forKey: bookmarkKey) as? [String: Data] ?? [:]
        for (root, data) in bookmarks {
            guard let resolved = try? SecurityScopedGrant.resolve(data),
                  resolved.grant.url.standardizedFileURL.path == root else {
                continue
            }
            grants[root] = resolved.grant
            if resolved.stale, let refreshed = try? resolved.grant.bookmark() {
                bookmarks[root] = refreshed
            }
        }
        saveBookmarks()
    }

    private func saveBookmarks() {
        defaults.set(bookmarks, forKey: bookmarkKey)
    }

    private func restoreStorageBookmarks() {
        storageBookmarks = defaults.dictionary(forKey: storageBookmarkKey) as? [String: Data] ?? [:]
        for (root, data) in storageBookmarks {
            guard let resolved = try? SecurityScopedGrant.resolve(data, requiresScope: false),
                  resolved.grant.url.standardizedFileURL.resolvingSymlinksInPath().path == root else { continue }
            storageGrants[root] = resolved.grant
            if resolved.stale, let refreshed = try? resolved.grant.bookmark(readOnly: false) {
                storageBookmarks[root] = refreshed
            }
        }
        defaults.set(storageBookmarks, forKey: storageBookmarkKey)
    }

    private func rememberFile(_ grant: SecurityScopedGrant?) {
        guard let grant, let data = try? grant.bookmark() else { return }
        var stored = defaults.dictionary(forKey: fileBookmarkKey) as? [String: Data] ?? [:]
        stored[grant.url.standardizedFileURL.path] = data
        defaults.set(stored, forKey: fileBookmarkKey)
    }

    private func fileBookmark(for path: String) -> Data? {
        let key = URL(fileURLWithPath: path).standardizedFileURL.path
        return defaults.dictionary(forKey: fileBookmarkKey)?[key] as? Data
    }

    private func pruneBookmarks(for sources: [LibrarySource]) {
        let roots = Set(sources.map(\.root))
        let orphaned = bookmarks.keys.filter { !roots.contains($0) }
        guard !orphaned.isEmpty else { return }
        for root in orphaned {
            bookmarks.removeValue(forKey: root)
            grants.removeValue(forKey: root)
        }
        saveBookmarks()
    }

    private func nextID() -> UInt64 {
        defer { nextRequestID += 1 }
        return nextRequestID
    }
}

final class SecurityScopedGrant {
    let url: URL
    private let scoped: Bool

    init(url: URL, requiresScope: Bool = true) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        guard scoped || !requiresScope else {
            throw CocoaError(.fileReadNoPermission)
        }
        self.url = url
        self.scoped = scoped
    }

    static func resolve(_ data: Data, requiresScope: Bool = true) throws -> (grant: SecurityScopedGrant, stale: Bool) {
        var stale = false
        let url = try URL(
            resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
            relativeTo: nil, bookmarkDataIsStale: &stale
        )
        return (try SecurityScopedGrant(url: url, requiresScope: requiresScope), stale)
    }

    func bookmark(readOnly: Bool = true) throws -> Data {
        let options: URL.BookmarkCreationOptions = readOnly
            ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : [.withSecurityScope]
        return try url.bookmarkData(options: options)
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

extension MediaLibrary {
    func refreshMusicMatching() {
        guard musicMatchingRequest == nil else { return }
        submitMusicMatching(.musicMatchingStatus)
    }

    func openMusicReview() {
        isReviewingMusicMatches = true
        refreshMusicReview()
    }

    func closeMusicReview() {
        isReviewingMusicMatches = false
        needsMusicReviewRefresh = false
        musicReviewAlbums = nil
        musicReviewError = nil
        if musicMatching?.reviewRevision != nil { musicMatching = nil }
    }

    func refreshMusicReview() {
        guard isReviewingMusicMatches, let bridge else { return }
        needsMusicReviewRefresh = musicReviewRequest != nil
        guard !needsMusicReviewRefresh else { return }
        let id = nextID()
        musicReviewRequest = id
        bridge.submit(.init(type: .musicReview, id: id))
    }

    func startMusicRematch(all: Bool = false, includeLocked: Bool = false) {
        guard canStartMusicRematch else { return }
        submitMusicMatching(.startMusicRematch, all: all, includeLocked: includeLocked)
    }

    func stopMusicRematch() {
        guard musicMatchingStatus?.run?.isActive == true, !isChangingMusicRematch else { return }
        submitMusicMatching(.stopMusicRematch)
    }

    private func submitMusicMatching(_ type: LibraryRequest.Kind, all: Bool? = nil, includeLocked: Bool? = nil) {
        guard let bridge else { return }
        let id = nextID()
        musicMatchingRequest = id
        if type != .musicMatchingStatus {
            musicRematchError = nil
            isChangingMusicRematch = true
        }
        bridge.submit(.init(type: type, id: id, all: all, includeLocked: includeLocked))
    }

    func refreshArtistMetadataKeys() {
        submitArtistMetadataRequest(.musicKeys)
    }

    func setArtistMetadataKey(_ key: String, provider: ArtistMetadataProvider) {
        submitArtistMetadataRequest(.setMusicKey, provider: provider, key: key)
    }

    func authorizeArtistMetadataKey(_ provider: ArtistMetadataProvider) {
        submitArtistMetadataRequest(.authorizeMusicKey, provider: provider)
    }

    private func submitArtistMetadataRequest(_ kind: LibraryRequest.Kind,
                                             provider: ArtistMetadataProvider? = nil, key: String? = nil) {
        guard let bridge, artistMetadataRequest == nil else { return }
        let id = nextID()
        artistMetadataRequest = id
        changingArtistMetadataProvider = provider
        artistMetadataMessage = nil
        artistMetadataMessageProvider = provider
        bridge.submit(.init(type: kind, id: id, key: key, provider: provider?.rawValue))
    }

    private func finishArtistMetadataRequest(message: String?) {
        artistMetadataRequest = nil
        changingArtistMetadataProvider = nil
        artistMetadataMessage = message
    }

    func setAudioMetadataOnline(_ online: Bool) {
        guard let bridge, audioMetadataRequest == nil else { return }
        let id = nextID()
        audioMetadataRequest = id
        bridge.submit(.init(type: .setAudioMetadata, id: id, online: online))
    }

    func playBook(_ itemID: Int64, position: UInt64? = nil, session: MacPlaybackSession) {
        guard let bridge else { return }
        // The core reads the resume position on a separate connection.
        session.checkpoint()
        cancelPendingPlayback()
        let id = nextID()
        bookPlayRequest = id
        Task { [weak self] in
            await bridge.flush()
            guard self?.bookPlayRequest == id else { return }
            bridge.submit(.init(type: .bookPlay, id: id, itemId: itemID, positionMs: position))
        }
    }

    func continueSeries(_ itemID: Int64) {
        guard let bridge else { return }
        cancelPendingPlayback()
        let id = nextID()
        bookPlayRequest = id
        bridge.submit(.init(type: .continueSeries, id: id, itemId: itemID))
    }

    private func openBookPart(_ ticket: AudiobookTicket, index: Int, position: UInt64,
                              speed: Double, startsPaused: Bool = false, session: MacPlaybackSession) {
        let part = ticket.files[index]
        let source = part.isNetwork
            ? MediaSource(catalogStream: part.url, title: ticket.title)
            : MediaSource(fileURL: URL(fileURLWithPath: part.url), title: ticket.title)
        guard let source else {
            errorMessage = String(localized: "The audiobook file could not be opened.")
            return
        }
        let offset = position >= part.startMs ? position - part.startMs : 0
        let tracking = MacPlaybackSession.BookTracking(speed: speed) { [weak self] local, ended in
            let end = part.startMs + part.durationMs
            let absolute = ended && part.durationMs > 0 ? end : part.startMs + local
            self?.saveBookProgress(ticket, position: absolute)
        } speedChanged: { [weak self] actual in
            guard let self, self.bookPlayback?.ticket.bookId == ticket.bookId else { return }
            self.bookPlayback?.speed = actual
            self.bridge?.submit(.init(type: .bookSpeed, id: nil, itemId: ticket.bookId, speed: actual))
        }
        session.open(source, startAt: offset, book: tracking, startsPaused: startsPaused)
        bookPlayback = BookPlayback(ticket: ticket, part: index, offset: offset, speed: speed)
    }

    func bookPosition(session: MacPlaybackSession) -> UInt64 {
        guard let current = bookPlayback else { return 0 }
        if current.finished { return current.ticket.durationMs }
        let start = current.ticket.files[current.part].startMs
        return start + (session.positionMs ?? current.offset)
    }

    func seekBook(to position: UInt64, session: MacPlaybackSession) {
        guard let current = bookPlayback else { return }
        let target = current.ticket.durationMs > 0
            ? min(position, current.ticket.durationMs - 1) : position
        guard let index = current.ticket.part(at: target) else { return }
        if index == current.part, !current.finished, session.positionMs != nil {
            session.seek(to: target - current.ticket.files[index].startMs)
        } else {
            openBookPart(current.ticket, index: index, position: target, speed: current.speed,
                         startsPaused: !current.finished && !session.isPlaying, session: session)
        }
        saveBookProgress(current.ticket, position: target)
    }

    func useDefaultBookSpeed(session: MacPlaybackSession) {
        guard let current = bookPlayback, session.canChangePlaybackSpeed else { return }
        session.changePlaybackSpeed(audiobookPreferences.defaultSpeed, rememberBookSpeed: false)
        bookPlayback?.speed = session.playbackSpeed
        bridge?.submit(.init(type: .bookSpeed, id: nil, itemId: current.ticket.bookId, speed: 0))
    }

    func skipBook(seconds: Int64, session: MacPlaybackSession) {
        let target = max(0, Int64(bookPosition(session: session)) + seconds * 1_000)
        seekBook(to: UInt64(target), session: session)
    }

    func toggleBookPlayback(session: MacPlaybackSession) {
        if let current = bookPlayback, current.finished {
            seekBook(to: 0, session: session)
        } else {
            session.togglePlayback()
        }
    }

    func setBookSleep(_ sleep: BookSleep?, session: MacPlaybackSession) {
        bookSleepTimer?.invalidate()
        bookSleepTimer = nil
        bookSleep = sleep
        guard let sleep else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self, weak session] _ in
            Task { @MainActor [weak self, weak session] in
                guard let self, let session, self.bookSleep == sleep else { return }
                let done = switch sleep {
                case .time(let deadline): Date.now >= deadline
                case .chapter(let position): self.bookPosition(session: session) >= position
                }
                guard done else { return }
                if session.isPlaying { session.togglePlayback() }
                session.checkpoint()
                self.setBookSleep(nil, session: session)
            }
        }
        bookSleepTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func clearBookPlayback() {
        bookSleepTimer?.invalidate()
        bookSleepTimer = nil
        bookSleep = nil
        bookPlayback = nil
    }

    private func saveBookProgress(_ book: AudiobookTicket, position: UInt64) {
        let value = book.durationMs == 0 ? position : min(position, book.durationMs)
        bridge?.submit(.init(type: .bookProgress, id: nil, itemId: book.bookId, positionMs: value))
    }

    func markBookFinished(_ book: AudiobookDetail, session: MacPlaybackSession) {
        guard let bridge, detailID == book.id, detailRequest == nil else { return }
        if nowPlayingBook?.bookId == book.id { stopPlayback(session: session) }
        let id = nextID()
        detailRequest = id
        bridge.submit(.init(type: .bookFinished, id: id, itemId: book.id, watched: !book.finished))
    }

    func resetBookMatch() {
        bookMatchRequest = nil
        bookMatchError = nil
        bookMatchResults = nil
        bookMatchCompleted = false
    }

    func searchBook(_ itemID: Int64, title: String, author: String) {
        guard let bridge else { return }
        resetBookMatch()
        let id = nextID()
        bookMatchRequest = id
        bridge.submit(.init(type: .bookSearch, id: id, itemId: itemID, author: author, text: title))
    }

    func matchBook(_ itemID: Int64, work: String) {
        guard let bridge else { return }
        bookMatchError = nil
        let id = nextID()
        bookMatchRequest = id
        bridge.submit(.init(type: .bookMatch, id: id, itemId: itemID, work: work))
    }
}

extension MediaLibrary {
    func refreshMusicPlaylists() {
        guard let bridge else { return }
        let id = nextID()
        playlistListRequest = id
        bridge.submit(.init(type: .playlistList, id: id))
    }

    func showMusicPlaylist(_ card: MusicPlaylistCard?) {
        showMusicPlaylist(key: card?.key)
    }

    func showMusicPlaylist(key: String?) {
        guard playlistKey != key else { return }
        playlistKey = key
        musicPlaylist = nil
        playlistDetailRequest = nil
        playlistError = nil
        playlistNotice = nil
        refreshMusicPlaylist()
    }

    func choosePlaylist(for itemID: Int64, versionID: Int64? = nil) {
        guard !isChangingPlaylist else { return }
        playlistError = nil
        playlistAddition = PlaylistAddition(itemID: itemID, versionID: versionID)
        refreshMusicPlaylists()
    }

    func cancelPlaylistAddition() {
        playlistAddition = nil
        playlistError = nil
    }

    func createMusicPlaylist(named name: String, adding item: PlaylistAddition? = nil) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        editPlaylist(item == nil ? .create : .add) { id in
            .init(type: .playlistCreate, id: id, name: name,
                  items: item.map { [$0.itemID] } ?? [], versionId: item?.versionID)
        }
    }

    func addToMusicPlaylist(_ card: MusicPlaylistCard, item: PlaylistAddition) {
        guard card.isPersonal else { return }
        editPlaylist(.add) { id in
            .init(type: .playlistAdd, id: id, playlistId: card.id, items: [item.itemID], versionId: item.versionID)
        }
    }

    func renameMusicPlaylist(_ card: MusicPlaylistCard, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard card.isPersonal, !name.isEmpty, name != card.name else { return }
        editPlaylist(.update) { id in
            .init(type: .playlistRename, id: id, playlistId: card.id, name: name)
        }
    }

    func deleteMusicPlaylist(_ card: MusicPlaylistCard) {
        guard card.isPersonal else { return }
        editPlaylist(.delete(card.key)) { id in
            .init(type: .playlistDelete, id: id, playlistId: card.id)
        }
    }

    func movePlaylistTrack(_ entry: MusicPlaylistEntry, to destination: Int) {
        guard let playlist = musicPlaylist, playlist.card.isPersonal,
              playlist.entries.contains(entry), destination != entry.position,
              destination == -1 || playlist.entries.indices.contains(destination) else { return }
        editPlaylist(.update) { id in
            .init(type: .playlistMove, id: id, playlistId: playlist.card.id, to: destination, position: entry.position)
        }
    }

    func playMusicPlaylist(_ card: MusicPlaylistCard, from position: Int = 0, shuffle: Bool = false,
                           selected: MusicPlaylistEntry? = nil, session: MacPlaybackSession) {
        let start = selected?.position ?? position
        guard (0..<card.count).contains(start), let bridge,
              let id = beginMusicRequest(session: session, opensPlayer: true, presentsPlayer: selected == nil,
                                         playlistKey: card.key) else { return }
        bridge.submit(.init(type: .playlistPlay, id: id, startTrackId: selected?.itemId,
                            position: start, shuffle: shuffle, fileId: selected?.fileId, key: card.key))
    }

    func saveMusicPlaylist(_ card: MusicPlaylistCard) {
        guard card.count > 0, playlistSaveRequest == nil, let bridge else { return }
        playlistError = nil
        playlistNotice = nil
        let id = nextID()
        playlistSaveRequest = id
        bridge.submit(.init(type: .playlistSave, id: id, key: card.key))
    }

    private func refreshMusicPlaylist() {
        guard let bridge, let playlistKey, !isChangingPlaylist else { return }
        let id = nextID()
        playlistDetailRequest = id
        bridge.submit(.init(type: .playlistDetail, id: id, key: playlistKey))
    }

    private func schedulePlaylistRefresh() {
        guard collection == .playlist || playlistAddition != nil else { return }
        playlistRefresh?.cancel()
        playlistRefresh = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            self.refreshMusicPlaylists()
            if self.collection == .playlist { self.refreshMusicPlaylist() }
        }
    }

    private func editPlaylist(_ action: PlaylistMutation.Action, request: (UInt64) -> LibraryRequest) {
        guard let bridge, !isChangingPlaylist else { return }
        playlistError = nil
        playlistNotice = nil
        playlistDetailRequest = nil
        let id = nextID()
        playlistMutation = PlaylistMutation(id: id, action: action)
        bridge.submit(request(id))
    }

    private func receivePlaylistError(_ id: UInt64, message: String?) -> Bool {
        if playlistMutation?.id == id {
            playlistMutation = nil
        } else if playlistListRequest == id {
            playlistListRequest = nil
        } else if playlistDetailRequest == id {
            playlistDetailRequest = nil
        } else if playlistSaveRequest == id {
            playlistSaveRequest = nil
        } else {
            return false
        }
        playlistError = message ?? String(localized: "Couldn’t load the playlist.")
        return true
    }
}

extension MediaLibrary {
    func loadArtistArtwork(_ artist: Int64, refresh: Bool = false) async throws -> ArtistArtworkCollection {
        let change = artworkChanges[artist]
        let reply = try await requestArtwork(.init(type: .artistArtwork, id: nextID(), itemId: artist, refreshArtwork: refresh))
        guard let collection = reply.collection else { throw ArtistArtworkError.unavailable }
        if change != artworkChanges[artist], let updated = artistArtwork[artist] { return updated }
        artistArtwork[artist] = collection
        return collection
    }

    func prepareArtistPicture(_ picture: ArtistArtworkPicture, in collection: ArtistArtworkCollection) async throws -> ArtistArtworkPicture {
        if picture.path != nil { return picture }
        let reply = try await requestArtwork(.init(type: .prepareArtistPicture, id: nextID(), itemId: collection.artistId,
                                                    artworkSubject: collection.subject, pictureId: picture.id))
        guard let resolved = reply.picture else { throw ArtistArtworkError.unavailable }
        if var current = artistArtwork[collection.artistId], current.subject == collection.subject,
           let index = current.pictures.firstIndex(where: { $0.id == resolved.id }) {
            current.pictures[index] = resolved
            artistArtwork[collection.artistId] = current
        }
        return resolved
    }

    func setArtistBackground(_ mode: ArtistArtworkChoice.Mode, picture: ArtistArtworkPicture?,
                             position: Double, for collection: ArtistArtworkCollection) async throws {
        let id = nextID()
        let reply = try await requestArtwork(.init(type: .setArtistBackground, id: id, itemId: collection.artistId,
                                                  artworkSubject: collection.subject, pictureId: picture?.id,
                                                  backgroundMode: mode.rawValue, focalPosition: position))
        guard let updated = reply.collection else { throw ArtistArtworkError.unavailable }
        artworkChanges[collection.artistId] = id
        artistArtwork[collection.artistId] = updated
    }

    private func requestArtwork(_ request: LibraryRequest) async throws -> ArtistArtworkReply {
        guard let bridge, let id = request.id else { throw ArtistArtworkError.unavailable }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ArtistArtworkReply, Error>) in
                beginArtworkRequest(request, id: id, bridge: bridge, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor [self] in cancelArtworkRequest(id) }
        }
    }

    private func beginArtworkRequest(_ request: LibraryRequest, id: UInt64, bridge: RustLibrary,
                                     continuation: CheckedContinuation<ArtistArtworkReply, Error>) {
        guard !Task.isCancelled else {
            continuation.resume(throwing: CancellationError())
            return
        }
        artworkRequests[id] = continuation
        bridge.submit(request)
    }

    private func cancelArtworkRequest(_ id: UInt64) {
        guard let continuation = artworkRequests.removeValue(forKey: id) else { return }
        bridge?.submit(.init(type: .cancelRequest, id: id))
        continuation.resume(throwing: CancellationError())
    }
}
