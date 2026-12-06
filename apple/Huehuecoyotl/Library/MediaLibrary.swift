import Foundation
import HuehuecoyotlPlayback

@MainActor
final class MediaLibrary: ObservableObject {
    enum Collection: String {
        case movie, show
    }

    @Published private(set) var sources: [LibrarySource] = []
    @Published private(set) var items: [LibraryItem] = []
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

    private var bridge: RustLibrary?
    private var nextRequestID: UInt64 = 1
    private var sourceRequest: UInt64?
    private var lastSourceResponse: UInt64 = 0
    private var pageRequest: UInt64?
    private var playbackRequest: UInt64?
    private var sourceChange: SourceChange?
    private var collection: Collection = .movie
    private var needsPageRefresh = false

    private let bookmarkKey = "MediaLibraryBookmarks"
    private var bookmarks: [String: Data] = [:]
    private var grants: [String: FolderGrant] = [:]

    func run(session: MacPlaybackSession) async {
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

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        for await bytes in bridge.events {
            do {
                receive(try decoder.decode(LibraryEvent.self, from: bytes), session: session)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        self.bridge = nil
        isLoadingPage = false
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
            let grant = try FolderGrant(url: url)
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
        grants[source.root] != nil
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

    func play(_ item: LibraryItem) {
        let id = nextID()
        playbackRequest = id
        bridge?.submit(LibraryRequest(type: .play, id: id, itemId: item.id))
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
        case .playback:
            guard let id = event.requestId, id == playbackRequest else { return }
            playbackRequest = nil
            guard let path = event.path, let source = MediaSource(fileURL: URL(fileURLWithPath: path)) else {
                errorMessage = String(localized: "This item needs archive or network playback, which is not available in this build.")
                return
            }
            session.open(source)
        case .scan:
            guard let id = event.sourceId, let running = event.running else { return }
            scanStatus[id] = ScanStatus(running: running, message: event.message ?? "")
            if !running {
                refreshSources()
                refreshPage()
            }
        case .changed:
            refreshSources()
            refreshPage()
        case .error:
            guard let id = event.requestId else { return }
            if let change = sourceChange, change.requestID == id {
                finishSourceChange(change, succeeded: false)
            } else if pageRequest == id {
                isLoadingPage = false
            } else if playbackRequest == id {
                playbackRequest = nil
            } else if id != 0, id != sourceRequest {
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

    private func refreshPage() {
        if !isLoadingPage {
            requestPage(at: offset)
        } else {
            needsPageRefresh = true
        }
    }

    private func finishSourceChange(_ change: SourceChange, succeeded: Bool) {
        if change.adding && !succeeded {
            bookmarks[change.root] = change.previousBookmark
            grants[change.root] = change.previousBookmark.flatMap { try? FolderGrant.resolve($0).grant }
        } else if !change.adding && succeeded {
            bookmarks.removeValue(forKey: change.root)
            grants.removeValue(forKey: change.root)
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
            guard let resolved = try? FolderGrant.resolve(data),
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

private final class FolderGrant {
    let url: URL

    init(url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        self.url = url
    }

    static func resolve(_ data: Data) throws -> (grant: FolderGrant, stale: Bool) {
        var stale = false
        let url = try URL(
            resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
            relativeTo: nil, bookmarkDataIsStale: &stale
        )
        return (try FolderGrant(url: url), stale)
    }

    func bookmark() throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    }

    deinit {
        url.stopAccessingSecurityScopedResource()
    }
}
