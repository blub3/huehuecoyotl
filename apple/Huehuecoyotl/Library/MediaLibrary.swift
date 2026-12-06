import Foundation
import HuehuecoyotlPlayback
import UniformTypeIdentifiers

@MainActor
final class MediaLibrary: ObservableObject {
    enum Collection: String {
        case movie, show
    }

    @Published private(set) var sources: [LibrarySource] = []
    @Published private(set) var items: [LibraryItem] = []
    @Published private(set) var recent: [RecentVideo] = []
    @Published private(set) var detail: VideoDetail?
    @Published private(set) var detailError: String?
    @Published private(set) var episodes: [LibraryItem] = []
    @Published private(set) var episodeTotal = 0
    @Published private(set) var episodeOffset = 0
    @Published private(set) var isLoadingEpisodes = false
    @Published private(set) var episodeError: String?
    @Published private(set) var hasMetadataKey: Bool?
    @Published private(set) var metadataKeyFromEnvironment = false
    @Published private(set) var isSavingMetadataKey = false
    @Published private(set) var metadataMessage: String?
    @Published private(set) var matching: VideoMatchFlow?
    @Published private(set) var networkFolder: NetworkFolder?
    @Published private(set) var networkTitle: String?
    @Published private(set) var networkError: String?
    @Published private(set) var networkNotice: String?
    @Published private(set) var isBrowsingNetwork = false
    @Published private(set) var isSavingNetworkFolder = false
    @Published private(set) var smbShares: [String]?
    @Published private(set) var smbLookupError: String?
    @Published private(set) var isListingSMBShares = false
    @Published private(set) var total = 0
    @Published private(set) var offset = 0
    @Published private(set) var isLoadingPage = false
    @Published private(set) var isChangingSource = false
    @Published private(set) var scanStatus: [Int64: ScanStatus] = [:]
    @Published var errorMessage: String?

    struct ScanStatus {
        let running: Bool
        let message: String
    }

    private struct SourceChange {
        let requestID: UInt64
        let root: String
        let previousBookmark: Data?
        let adding: Bool
    }

    private struct PlaybackRequest {
        let id: UInt64
        let source: MediaSource?
        let access: SecurityScopedGrant?
        let startOver: Bool
        var fromNetworkBrowser = false
    }

    private enum NetworkTarget {
        case temporary(NetworkSpec, password: String)
        case saved(Int64)
    }

    private var bridge: RustLibrary?
    private var eventsTask: Task<Void, Never>?
    private var nextRequestID: UInt64 = 1
    private var sourceRequest: UInt64?
    private var lastSourceResponse: UInt64 = 0
    private var pageRequest: UInt64?
    private var playbackRequest: PlaybackRequest?
    private var recentRequest: UInt64?
    private var detailID: Int64?
    private var detailRequest: UInt64?
    private var needsDetailRefresh = false
    private var seasonID: Int64?
    private var episodeRequest: UInt64?
    private var needsEpisodeRefresh = false
    private var metadataRequest: UInt64?
    private var sourceChange: SourceChange?
    private var networkTarget: NetworkTarget?
    private var networkRequest: UInt64?
    private var networkSaveRequest: UInt64?
    private var smbLookupRequest: UInt64?
    private var collection: Collection = .movie
    private var needsPageRefresh = false
    let episodePageSize = 40

    private let bookmarkKey = "MediaLibraryBookmarks"
    private let fileBookmarkKey = "PlaybackFileBookmarks"
    private var bookmarks: [String: Data] = [:]
    private var grants: [String: SecurityScopedGrant] = [:]

    deinit {
        eventsTask?.cancel()
    }

    func start(session: MacPlaybackSession) {
        guard bridge == nil else { return }
        restoreBookmarks()
        let support: URL
        do {
            support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            ).appendingPathComponent("Huehuecoyotl", isDirectory: true)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let bridge = RustLibrary(directory: support, language: Locale.preferredLanguages.first ?? "en")
        self.bridge = bridge
        refreshSources()
        requestPage(at: 0)
        refreshRecent()
        bridge.submit(LibraryRequest(type: .keyStatus, id: nextID()))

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
            self?.isLoadingPage = false
        }
    }

    func flush() async {
        await bridge?.flush()
    }

    func select(_ collection: Collection) {
        guard collection != self.collection else { return }
        self.collection = collection
        items = []
        total = 0
        offset = 0
        requestPage(at: 0)
    }

    func requestPage(at offset: Int) {
        guard let bridge else { return }
        let id = nextID()
        pageRequest = id
        needsPageRefresh = false
        isLoadingPage = true
        bridge.submit(LibraryRequest(type: .browse, id: id, kind: collection.rawValue, offset: offset))
    }

    func showDetails(_ itemID: Int64?) {
        guard detailID != itemID else { return }
        detailID = itemID
        detailRequest = nil
        needsDetailRefresh = false
        detail = nil
        detailError = nil
        selectSeason(nil)
        refreshDetail()
    }

    func selectSeason(_ id: Int64?) {
        guard seasonID != id else { return }
        if let id, detail?.seasons.contains(where: { $0.id == id }) != true { return }
        seasonID = id
        episodes = []
        episodeTotal = 0
        episodeOffset = 0
        isLoadingEpisodes = false
        episodeRequest = nil
        episodeError = nil
        requestEpisodes(at: 0)
    }

    func requestEpisodes(at offset: Int) {
        guard let bridge, let seasonID else { return }
        let id = nextID()
        episodeRequest = id
        needsEpisodeRefresh = false
        episodeError = nil
        isLoadingEpisodes = true
        bridge.submit(LibraryRequest(type: .episodes, id: id, seasonId: seasonID,
                                     offset: offset, limit: episodePageSize))
    }

    func updateMetadataKey(_ key: String?) {
        guard let bridge, !isSavingMetadataKey else { return }
        let id = nextID()
        metadataRequest = id
        isSavingMetadataKey = true
        metadataMessage = nil
        bridge.submit(LibraryRequest(type: key == nil ? .clearTmdbKey : .setTmdbKey, id: id, key: key))
    }

    func beginMatching(_ item: LibraryItem) {
        guard item.kind == .movie || item.kind == .show else { return }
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
                                   choice: VideoMatchChoice(id: candidate.id, kind: candidate.kind)))
    }

    func leaveMatchPreview() {
        guard matching?.isUpdating == false else { return }
        matching?.pending = nil
        matching?.candidate = nil
        matching?.preview = nil
        matching?.error = nil
    }

    func chooseMatch(files: [VideoMatchChoice.File]) {
        guard let flow = matching, flow.pending == nil, flow.preview != nil,
              let candidate = flow.candidate else { return }
        submitMatch(LibraryRequest(type: .matchChoose, id: nextID(), itemId: flow.item.id,
                                   choice: VideoMatchChoice(id: candidate.id, kind: candidate.kind, files: files)))
    }

    func matchAutomaticallyAgain() {
        guard let itemID = matching?.item.id, matching?.pending == nil else { return }
        matching?.message = nil
        submitMatch(LibraryRequest(type: .matchAgain, id: nextID(), itemId: itemID))
    }

    func addFolder(_ url: URL, replacingRoot: String? = nil) {
        guard let bridge, sourceChange == nil else { return }
        let root = url.standardizedFileURL.path
        guard root != "/", !root.contains("\\") else {
            errorMessage = String(localized: "Choose a media folder with a supported path.")
            return
        }
        guard replacingRoot == nil || replacingRoot == root else {
            errorMessage = String(localized: "Select the original folder to restore access.")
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
            bridge.submit(LibraryRequest(type: .addFolder, id: id, path: root))
        } catch {
            errorMessage = error.localizedDescription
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
        guard let bridge, sourceChange == nil else { return }
        let id = nextID()
        sourceChange = SourceChange(requestID: id, root: source.root, previousBookmark: nil, adding: false)
        isChangingSource = true
        bridge.submit(LibraryRequest(type: .removeFolder, id: id, sourceId: source.id))
    }

    var canSaveNetworkFolder: Bool {
        if case .temporary = networkTarget { return networkFolder != nil }
        return false
    }

    var isBrowsingSavedSource: Bool {
        if case .saved = networkTarget { return true }
        return false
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
        session.close()
        networkError = nil
        playbackRequest = PlaybackRequest(id: id, source: nil, access: nil, startOver: false,
                                          fromNetworkBrowser: true)
        bridge.submit(request)
    }

    func saveNetworkFolder() {
        guard let bridge, case .temporary(var spec, let password) = networkTarget,
              let folder = networkFolder, !isSavingNetworkFolder else { return }
        spec.path = folder.path
        let id = nextID()
        networkSaveRequest = id
        networkError = nil
        networkNotice = nil
        isSavingNetworkFolder = true
        bridge.submit(LibraryRequest(type: .addNetworkFolder, id: id, spec: spec, password: password))
    }

    private func networkCommand(_ type: LibraryRequest.Kind, path: String) -> LibraryRequest? {
        guard let networkTarget else { return nil }
        let id = nextID()
        switch networkTarget {
        case .temporary(let spec, let password):
            return LibraryRequest(type: type, id: id, path: path, spec: spec, password: password)
        case .saved(let sourceID):
            return LibraryRequest(type: type, id: id, path: path, sourceId: sourceID)
        }
    }

    func play(itemID: Int64, session: MacPlaybackSession, startOver: Bool = false) {
        play(itemID: itemID, access: nil, session: session, startOver: startOver)
    }

    func play(_ item: RecentVideo, session: MacPlaybackSession, startOver: Bool = false) {
        let access = fileBookmark(for: item.path).flatMap { try? SecurityScopedGrant.resolve($0).grant }
        play(itemID: item.id, access: access, session: session, startOver: startOver)
    }

    private func play(itemID: Int64, access: SecurityScopedGrant?, session: MacPlaybackSession, startOver: Bool) {
        guard let bridge else { return }
        session.close()
        let id = nextID()
        playbackRequest = PlaybackRequest(id: id, source: nil, access: access, startOver: startOver)
        bridge.submit(LibraryRequest(type: .play, id: id, itemId: itemID))
    }

    func open(_ source: MediaSource, session: MacPlaybackSession) {
        cancelPendingPlayback()
        let ext = source.url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        guard source.url.isFileURL, ext == "mkv" || type?.conforms(to: .movie) == true else {
            session.open(source)
            return
        }
        start(session: session)
        guard let bridge else {
            session.open(source)
            return
        }
        session.close()
        let access = try? SecurityScopedGrant(url: source.url, requiresScope: false)
        rememberFile(access)
        let id = nextID()
        playbackRequest = PlaybackRequest(id: id, source: source, access: access, startOver: false)
        bridge.submit(LibraryRequest(type: .openPath, id: id, path: source.url.path))
    }

    func setWatched(_ watched: Bool, itemID: Int64) {
        bridge?.submit(LibraryRequest(type: .setWatched, id: nil, itemId: itemID, watched: watched))
    }

    func cancelPendingPlayback() {
        playbackRequest = nil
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
            if networkSaveRequest == id {
                networkSaveRequest = nil
                isSavingNetworkFolder = false
                networkNotice = String(localized: "Folder added to Sources.")
            }
        case .page:
            guard let id = event.requestId, id == pageRequest,
                  let items = event.items, let total = event.total, let offset = event.offset else { return }
            if offset > 0, items.isEmpty {
                requestPage(at: max(0, offset - 100))
                return
            }
            self.items = items
            self.total = total
            self.offset = offset
            isLoadingPage = false
            if needsPageRefresh {
                requestPage(at: offset)
            }
        case .detail:
            guard let id = event.requestId, id == detailRequest, let detail = event.detail else { return }
            detailRequest = nil
            self.detail = detail
            if needsDetailRefresh { refreshDetail() }
        case .episodes:
            guard let id = event.requestId, id == episodeRequest, let items = event.items,
                  let total = event.total, let offset = event.offset else { return }
            episodeRequest = nil
            if offset > 0, items.isEmpty {
                requestEpisodes(at: max(0, offset - episodePageSize))
                return
            }
            episodes = items
            episodeTotal = total
            episodeOffset = offset
            isLoadingEpisodes = false
            if needsEpisodeRefresh { requestEpisodes(at: offset) }
        case .keyStatus:
            hasMetadataKey = event.hasKey
            metadataKeyFromEnvironment = event.fromEnv ?? false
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
                session.open(source, startAt: request.startOver ? 0 : (event.resumeMs ?? 0),
                             tracking: .init(ticket: ticket, library: bridge), tracks: tracks,
                             recordProgress: event.tracked == true)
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
            session.open(source, startAt: request.startOver ? 0 : (event.resumeMs ?? 0),
                         tracking: .init(ticket: ticket, library: bridge), access: request.access, tracks: tracks)
        case .continueWatching:
            guard let id = event.requestId, id == recentRequest, let items = event.recent else { return }
            recent = items
        case .scan:
            guard let id = event.sourceId, let running = event.running else { return }
            scanStatus[id] = ScanStatus(running: running, message: event.message ?? "")
            refreshSources()
            if !running {
                refreshPage()
            }
        case .changed:
            refreshSources()
            refreshItems()
        case .watchStateChanged:
            refreshItems()
        case .error:
            guard let id = event.requestId else { return }
            if let change = sourceChange, change.requestID == id {
                finishSourceChange(change, succeeded: false)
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
            } else if detailRequest == id {
                detailRequest = nil
                detailError = event.message
                return
            } else if episodeRequest == id {
                episodeRequest = nil
                isLoadingEpisodes = false
                episodeError = event.message
                return
            } else if metadataRequest == id {
                metadataRequest = nil
                isSavingMetadataKey = false
                metadataMessage = event.message
                return
            } else if pageRequest == id {
                isLoadingPage = false
            } else if let request = playbackRequest, request.id == id {
                playbackRequest = nil
                if let source = request.source {
                    session.open(source, access: request.access)
                    return
                }
            } else if id != 0, id != sourceRequest, id != recentRequest {
                return
            }
            errorMessage = event.message
        }
    }

    private func refreshSources() {
        guard let bridge else { return }
        let id = nextID()
        sourceRequest = id
        bridge.submit(LibraryRequest(type: .sources, id: id))
    }

    private func submitMatch(_ request: LibraryRequest) {
        guard let bridge, let id = request.id else { return }
        matching?.error = nil
        matching?.pending = VideoMatchFlow.Pending(id: id, action: request.type)
        bridge.submit(request)
    }

    private func receiveMatch(_ event: LibraryEvent) {
        guard let id = event.requestId, var flow = matching, flow.pending?.id == id,
              let reply = event.matching else { return }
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
        if !isLoadingPage {
            requestPage(at: offset)
        } else {
            needsPageRefresh = true
        }
    }

    private func refreshItems() {
        refreshPage()
        refreshRecent()
        refreshDetail()
        if isLoadingEpisodes {
            needsEpisodeRefresh = true
        } else {
            requestEpisodes(at: episodeOffset)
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
        bridge.submit(LibraryRequest(type: .detail, id: id, itemId: detailID))
    }

    private func finishSourceChange(_ change: SourceChange, succeeded: Bool) {
        if change.adding && !succeeded {
            bookmarks[change.root] = change.previousBookmark
            grants[change.root] = change.previousBookmark.flatMap { try? SecurityScopedGrant.resolve($0).grant }
        } else if !change.adding && succeeded {
            bookmarks.removeValue(forKey: change.root)
            grants.removeValue(forKey: change.root)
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
        bookmarks = UserDefaults.standard.dictionary(forKey: bookmarkKey) as? [String: Data] ?? [:]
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
        UserDefaults.standard.set(bookmarks, forKey: bookmarkKey)
    }

    private func rememberFile(_ grant: SecurityScopedGrant?) {
        guard let grant, let data = try? grant.bookmark() else { return }
        var stored = UserDefaults.standard.dictionary(forKey: fileBookmarkKey) as? [String: Data] ?? [:]
        stored[grant.url.standardizedFileURL.path] = data
        UserDefaults.standard.set(stored, forKey: fileBookmarkKey)
    }

    private func fileBookmark(for path: String) -> Data? {
        let key = URL(fileURLWithPath: path).standardizedFileURL.path
        return UserDefaults.standard.dictionary(forKey: fileBookmarkKey)?[key] as? Data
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

    static func resolve(_ data: Data) throws -> (grant: SecurityScopedGrant, stale: Bool) {
        var stale = false
        let url = try URL(
            resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
            relativeTo: nil, bookmarkDataIsStale: &stale
        )
        return (try SecurityScopedGrant(url: url), stale)
    }

    func bookmark() throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}
