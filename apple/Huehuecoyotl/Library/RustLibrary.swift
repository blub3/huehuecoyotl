import Foundation

struct LibrarySource: Decodable, Identifiable {
    enum Content: String, Codable {
        case video, music, audiobooks

        var title: String {
            switch self {
            case .video: String(localized: "Movies & Shows")
            case .music: String(localized: "Music")
            case .audiobooks: String(localized: "Audiobooks")
            }
        }
    }

    let id: Int64
    let name: String
    let root: String
    let kind: String
    let content: Content
    let files: Int
    let scanning: Bool
    let online: Bool
    let connecting: Bool

    var isLocal: Bool { kind == "local" }
}

struct LibraryItem: Decodable, Identifiable {
    enum Kind: String, Decodable {
        case movie, show, season, episode, video, album, artist, track, audiobook, person
        case bookSeries = "book_series"
    }

    let id: Int64
    let kind: Kind
    let title: String
    let subtitle: String
    let parentId: Int64?
    let albums: Int
    let hiresAlbums: Int
    let artist: String
    let durationMs: Int64
    let format: String
    let plays: Int
    let year: Int?
    let seasonNo: Int?
    let episodeNo: Int?
    let poster: String
    let overview: String
    let runtimeMin: Int?
    let progress: Double
    let onDisk: Bool
    let watched: Bool
    let unwatched: Int
    let saved: Bool
    let canSave: Bool
    let exportFile: ExportFile?

    var isWatched: Bool {
        switch kind {
        case .show, .season: return onDisk && unwatched == 0
        case .movie, .episode, .video: return watched
        case .audiobook: return watched
        case .album, .artist, .track, .person, .bookSeries: return false
        }
    }

    var seasonTitle: String {
        if seasonNo == 0 { return String(localized: "Specials") }
        if !title.isEmpty { return title }
        return seasonNo.map { String(localized: "Season \($0)") } ?? String(localized: "Season")
    }
}

struct ExportFile: Decodable {
    let id: Int64
    let name: String
}

struct VideoDetail: Decodable {
    let item: LibraryItem
    let originalTitle: String
    let rating: Double?
    let runtimeMin: Int?
    let genres: [String]
    let cast: [String]
    let poster: String
    let backdrop: String
    let files: [VideoLibraryFile]
    let lastFileId: Int64
    let parentTitle: String
    let seasons: [LibraryItem]
    let nextUp: LibraryItem?

    func playbackFile(selectedID: Int64?) -> VideoLibraryFile? {
        files.first { $0.id == selectedID }
            ?? files.first { $0.id == lastFileId && $0.isAvailable }
            ?? files.first(where: \.isAvailable)
            ?? files.first
    }
}

struct VideoLibraryFile: Decodable, Identifiable {
    let export: ExportFile
    let format: String
    let codec: String
    let width: Int?
    let height: Int?
    let hdr: String
    let edition: String
    let sourceName: String
    let sourceKind: String
    let size: Int64
    let positionMs: UInt64
    let online: Bool
    let saved: Bool
    let probe: MediaProbe?

    var id: Int64 { export.id }
    var isAvailable: Bool { online || saved }
}

struct MusicAlbum: Decodable {
    let id: Int64
    let title: String
    let artist: String
    let artistCredit: String?
    let artistId: Int64
    let year: Int?
    let genre: String
    let posterFull: String
    let poster: String
    let playable: Bool
    let versionId: Int64
    let releaseType: String
    let versions: [MusicAlbumFormat]
    let otherEditions: [MusicAlbumEdition]
    let tracks: [MusicTrack]
}

struct MusicAlbumFormat: Decodable, Identifiable {
    let id: Int64
    let edition: String
    let codec: String
    let sampleRate: Int
    let bitDepth: Int
    let lossless: Bool
    let bitrate: Int
    let size: Int64
    let tracks: Int
    let hires: Bool
    let online: Bool
    let saved: Bool
    let sourceName: String
    let sourceKind: String
}

struct MusicAlbumEdition: Decodable, Identifiable {
    let id: Int64
    let title: String
    let year: Int?
    let poster: String
    let tracks: Int
}

struct MusicArtist: Decodable {
    let id: Int64
    let title: String
    let artworkSubject: String?
    let background: String?
    let image: String
    let biography: String
    let biographyCredit: ArtistMetadataCredit?
    let biographyArticle: URL?
    let portraitCredit: ArtistMetadataCredit?
    let albums: [Release]
    let appearsOn: [Release]
    let names: ArtistNames

    struct Release: Decodable, Identifiable {
        enum Kind: String, CaseIterable, Decodable {
            case album, ep, single, compilation, other
        }

        let id: Int64
        let title: String
        let year: Int?
        let releaseType: Kind
        let poster: String
    }
}

struct MusicTrack: Decodable, Identifiable {
    let id: Int64
    let disc: Int
    let number: Int
    let title: String
    let artists: String
    let durationMs: Int64
    let fileId: Int64
}

enum MusicRepeatMode: String, Codable {
    case off, all, one

    var next: Self {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }

    var title: String {
        switch self {
        case .off: String(localized: "Repeat Off")
        case .all: String(localized: "Repeat All")
        case .one: String(localized: "Repeat One")
        }
    }
}

struct MusicQueue: Decodable {
    enum CodingKeys: String, CodingKey {
        case count, position, entries, shuffle, hasFollowing, canStepForward, replacesPlayback
        case repeatMode = "repeat"
    }

    let count: Int
    let position: Int
    let entries: [MusicQueueEntry]
    let shuffle: Bool
    let repeatMode: MusicRepeatMode
    let hasFollowing: Bool
    let canStepForward: Bool
    let replacesPlayback: Bool
}

struct MusicQueueEntry: Decodable {
    enum CodingKeys: String, CodingKey {
        case index, fileId, title, artists, album, durationMs, poster
        case trackId = "id"
    }

    let index: Int
    let trackId: Int64
    let fileId: Int64
    let title: String
    let artists: String
    let album: String
    let durationMs: Int64
    let poster: String
}

struct MusicTickets: Decodable {
    enum Action: String, Decodable {
        case play, next, stop
    }

    let action: Action
    let requestId: UInt64?
    let startMs: UInt64?
    let currentTicket: UInt64?
    let current: MusicTicket?
    let next: MusicTicket?
}

struct MusicTicket: Decodable {
    struct Metadata: Decodable {
        let id: Int64
        let title: String
        let artists: String
        let album: String
        let albumId: Int64
        let artistId: Int64
        let poster: String
        let posterFull: String
        let durationMs: Int64
        let codec: String
        let sampleRate: Int64
        let bitDepth: Int64

        var artwork: String { posterFull.isEmpty ? poster : posterFull }
    }

    let ticket: UInt64
    let fileId: Int64?
    let url: String
    let isNetwork: Bool
    let entry: Metadata
}

struct MusicPresentation: Decodable {
    let color: String?
    let peaks: [UInt8]?
    let artistPhoto: String?
    let lyrics: String?
    let bytes: [UInt8]?
}

struct RecentVideo: Decodable, Identifiable {
    let id: Int64
    let title: String
    let path: String
    let poster: String
    let backdrop: String
    let positionMs: UInt64
    let durationMs: UInt64
}

enum ArtistMetadataProvider: String, CaseIterable, Identifiable {
    case theAudioDB = "theaudiodb"
    case fanartTV = "fanarttv"

    var id: String { rawValue }
    var name: String { self == .theAudioDB ? "TheAudioDB" : "Fanart.tv" }
}

struct ArtistMetadataKeys: Decodable {
    enum Status: String, Decodable {
        case none, keystore, session, rejected, unavailable
    }

    let theaudiodb: Status
    let fanarttv: Status
    let message: String

    subscript(provider: ArtistMetadataProvider) -> Status {
        switch provider {
        case .theAudioDB: theaudiodb
        case .fanartTV: fanarttv
        }
    }
}

struct LibraryEvent: Decodable {
    enum Kind: String, Decodable {
        case sources, page, detail, episodes, matching, playback, scan, changed, downloads, error
        case downloadsChanged = "downloads_changed"
        case exportConflict = "export_conflict"
        case albumDetail = "album_detail"
        case artistDetail = "artist_detail"
        case artistArtwork = "artist_artwork"
        case artistMerge = "artist_merge"
        case bookDetail = "book_detail"
        case continueSeries = "continue_series"
        case audioMetadata = "audio_metadata"
        case musicKeys = "music_keys"
        case musicMatchingStatus = "music_matching_status"
        case musicReview = "music_review"
        case bookGroup = "book_group"
        case bookTicket = "book_ticket"
        case bookCandidates = "book_candidates"
        case playlistList = "playlist_list"
        case playlistDetail = "playlist_detail"
        case playlistSaved = "playlist_saved"
        case musicQueue = "music_queue"
        case musicTickets = "music_tickets"
        case musicPresentation = "music_presentation"
        case musicTags = "music_tags"
        case offlineGroupState = "offline_group_state"
        case continueWatching = "continue_watching"
        case watchStateChanged = "watch_state_changed"
        case keyStatus = "key_status"
        case networkFolder = "network_folder"
        case networkShares = "network_shares"
        case shareOverview = "share_overview"
        case shareFolders = "share_folders"
    }

    let type: Kind
    let requestId: UInt64?
    let sources: [LibrarySource]?
    let items: [LibraryItem]?
    let detail: VideoDetail?
    let album: MusicAlbum?
    let artist: MusicArtist?
    let artwork: ArtistArtworkReply?
    let mergeReply: ArtistMergeReply?
    let online: Bool?
    let musicKeys: ArtistMetadataKeys?
    let musicMatching: MusicMatchingStatus?
    let reviewAlbums: [MusicReviewAlbum]?
    let book: AudiobookDetail?
    let bookGroup: AudiobookGroup?
    let bookTicket: AudiobookTicket?
    let bookCandidates: AudiobookCandidates?
    let playlists: MusicPlaylists?
    let playlist: MusicPlaylist?
    let started: UInt64?
    let musicQueue: MusicQueue?
    let musicTickets: MusicTickets?
    let presentation: MusicPresentation?
    let tagReply: MusicTagReply?
    let recent: [RecentVideo]?
    let downloads: [LibraryDownload]?
    let usedBytes: UInt64?
    let storageDir: String?
    let paths: [String]?
    let offlineGroupState: OfflineGroupState?
    let matching: LibraryMatchReply?
    let total: Int?
    let offset: Int?
    let path: String?
    let parent: String?
    let entries: [NetworkEntry]?
    let shares: [String]?
    let shareOverview: ShareOverview?
    let shareFolders: ShareFolderPage?
    let streamUrl: String?
    let title: String?
    let itemId: Int64?
    let tracked: Bool?
    let subtitles: [PlaybackSubtitle]?
    let trackPreferences: TrackPreferences?
    let audioLanguages: [String]?
    let subtitleLanguages: [String]?
    let ticket: UInt64?
    let resumeMs: UInt64?
    let sourceId: Int64?
    let running: Bool?
    let hasKey: Bool?
    let fromEnv: Bool?
    let keyState: String?
    let message: String?
}

struct LibraryRequest: Encodable {
    enum Kind: String, Encodable {
        case sources, browse, search, detail, episodes, play, rescan, progress, downloads
        case saveOffline = "save_offline"
        case exportItem = "export_item"
        case albumDetail = "album_detail"
        case artistDetail = "artist_detail"
        case artistArtwork = "artist_artwork"
        case prepareArtistPicture = "prepare_artist_picture"
        case setArtistBackground = "set_artist_background"
        case cancelRequest = "cancel_request"
        case setArtistName = "set_artist_name"
        case artistMergeCandidates = "artist_merge_candidates"
        case artistMergePreview = "artist_merge_preview"
        case artistMerge = "artist_merge"
        case artistMergeUndo = "artist_merge_undo"
        case bookDetail = "book_detail"
        case continueSeries = "continue_series"
        case playlistList = "playlist_list"
        case playlistDetail = "playlist_detail"
        case playlistCreate = "playlist_create"
        case playlistRename = "playlist_rename"
        case playlistDelete = "playlist_delete"
        case playlistAdd = "playlist_add"
        case playlistMove = "playlist_move"
        case playlistPlay = "playlist_play"
        case playlistSave = "playlist_save"
        case playMusic = "play_music"
        case playTracks = "play_tracks"
        case prepareAudioMetadata = "prepare_audio_metadata"
        case setAudioMetadata = "set_audio_metadata"
        case musicKeys = "music_keys"
        case setMusicKey = "set_music_key"
        case authorizeMusicKey = "authorize_music_key"
        case musicMatchingStatus = "music_matching_status"
        case musicReview = "music_review"
        case startMusicRematch = "start_music_rematch"
        case stopMusicRematch = "stop_music_rematch"
        case bookPlay = "book_play"
        case bookProgress = "book_progress"
        case bookSpeed = "book_speed"
        case bookFinished = "book_finished"
        case bookSearch = "book_search"
        case bookMatch = "book_match"
        case musicQueueState = "music_queue_state"
        case musicQueueMode = "music_queue_mode"
        case musicTags = "music_tags"
        case insertMusic = "insert_music"
        case moveMusic = "move_music"
        case removeMusic = "remove_music"
        case jumpMusic = "jump_music"
        case clearMusic = "clear_music"
        case resumeMusic = "resume_music"
        case stepMusic = "step_music"
        case trackVisuals = "track_visuals"
        case musicPlaybackSidecar = "music_playback_sidecar"
        case finishMusic = "finish_music"
        case advanceMusic = "advance_music"
        case musicProgress = "music_progress"
        case setOfflineStorage = "set_offline_storage"
        case clearOfflineStorage = "clear_offline_storage"
        case offlineGroupState = "offline_group_state"
        case pauseOfflineGroup = "pause_offline_group"
        case resumeOfflineGroup = "resume_offline_group"
        case deleteOfflineGroup = "delete_offline_group"
        case pauseDownload = "pause_download"
        case resumeDownload = "resume_download"
        case deleteDownload = "delete_download"
        case addFolder = "add_folder"
        case removeFolder = "remove_folder"
        case openPath = "open_path"
        case followingEpisode = "following_episode"
        case continueWatching = "continue_watching"
        case setWatched = "set_watched"
        case setTrackPreferences = "set_track_preferences"
        case releaseTicket = "release_ticket"
        case keyStatus = "key_status"
        case authorizeTmdbKey = "authorize_tmdb_key"
        case setTmdbKey = "set_tmdb_key"
        case clearTmdbKey = "clear_tmdb_key"
        case matchSearch = "match_search"
        case matchPreview = "match_preview"
        case matchChoose = "match_choose"
        case matchAgain = "match_again"
        case browseNetwork = "browse_network"
        case listSmbShares = "list_smb_shares"
        case openNetwork = "open_network"
        case shareOverview = "share_overview"
        case shareBrowse = "share_browse"
        case shareCreate = "share_create"
        case shareAddFolder = "share_add_folder"
        case shareRemove = "share_remove"
        case shareUpdatePassword = "share_update_password"
        case shareAuthorize = "share_authorize"
        case addNetworkFolder = "add_network_folder"
        case disconnectNetwork = "disconnect_network"
    }

    enum ProgressState: String, Encodable {
        case playing, paused, ended
    }

    let type: Kind
    let id: UInt64?
    var path: String?
    var content: LibrarySource.Content?
    var sourceId: Int64?
    var shareId: Int64?
    var shareFolder: NewShareFolder?
    var itemId: Int64?
    var keep: Int64?
    var drop: Int64?
    var playlistId: Int64?
    var name: String?
    var nameChoice: ArtistNameChoice?
    var items: [Int64]?
    var startTrackId: Int64?
    var versionId: Int64?
    var next: Bool?
    var from: Int?
    var to: Int?
    var position: Int?
    var afterEnd: Bool?
    var previous: Bool?
    var cover: Bool?
    var shuffle: Bool?
    var repeatMode: MusicRepeatMode?
    var tagRequest: MusicTagRequest?
    var fileId: Int64?
    var downloadId: Int64?
    var replacing: [String]?
    var seasonId: Int64?
    var kind: String?
    var offset: Int?
    var sort: CatalogSort?
    var filter: String?
    var limit: Int?
    var key: String?
    var provider: String?
    var refreshArtwork: Bool?
    var artworkSubject: String?
    var pictureId: String?
    var backgroundMode: String?
    var focalPosition: Double?
    var online: Bool?
    var all: Bool?
    var includeLocked: Bool?
    var speed: Double?
    var author: String?
    var artist: String?
    var work: String?
    var watched: Bool?
    var ticket: UInt64?
    var positionMs: UInt64?
    var durationMs: UInt64?
    var state: ProgressState?
    var text: String?
    var year: Int?
    var choice: LibraryMatchChoice?
    var unlock: Bool?
    var spec: NetworkSpec?
    var password: String?
    var trackPreferences: TrackPreferences?
}

struct PlaybackSubtitle: Decodable {
    let path: String
    let language: String
    let forced: Bool
}

struct TrackPreferences: Codable {
    var audioLang = ""
    var subLang = ""
    var subOff = false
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
