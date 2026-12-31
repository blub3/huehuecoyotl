import AppKit
import SwiftUI

enum LibrarySearchScope: Hashable {
    case library
    case type(MediaLibrary.Collection)
    case collection(MediaLibrary.Collection)

    var kind: MediaLibrary.Collection? {
        switch self {
        case .library: nil
        case .type(let kind), .collection(let kind): kind
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .library: "Library"
        case .type(let kind), .collection(let kind): kind.searchGroupTitle
        }
    }
}

enum LibrarySearchHit: Identifiable {
    case item(LibraryItem)
    case playlist(MusicPlaylistCard)

    var id: String {
        switch self {
        case .item(let item): "item:\(item.id)"
        case .playlist(let card): "playlist:\(card.key)"
        }
    }
}

struct LibrarySearchGroup: Identifiable {
    let kind: MediaLibrary.Collection
    let hits: [LibrarySearchHit]
    var id: MediaLibrary.Collection { kind }
}

struct LibraryMenuAction: Identifiable {
    let id: String
    let title: LocalizedStringKey
    var enabled = true
    var checked: Bool? = nil
    let perform: () -> Void
}

struct LibraryMenuContext {
    let find: () -> Void
    let back: (() -> Void)?
    let forward: (() -> Void)?
    let sources: LibraryMenuAction?
    let playlist: LibraryMenuAction?
    let sort: [LibraryMenuAction]
    let filters: [LibraryMenuAction]
    let playback: [LibraryMenuAction]
}

private struct LibraryMenuKey: FocusedValueKey {
    typealias Value = LibraryMenuContext
}

extension FocusedValues {
    var libraryMenu: LibraryMenuContext? {
        get { self[LibraryMenuKey.self] }
        set { self[LibraryMenuKey.self] = newValue }
    }
}

struct LibraryCommands: Commands {
    @FocusedValue(\.libraryMenu) private var library

    var body: some Commands {
        CommandGroup(after: .newItem) {
            if let sources = library?.sources { action(sources) }
            if let playlist = library?.playlist { action(playlist) }
        }
        CommandGroup(after: .toolbar) {
            Button("Find in Library") { library?.find() }
                .keyboardShortcut("f")
                .disabled(library == nil)
            Divider()
            Button("Back") { library?.back?() }
                .disabled(library?.back == nil)
            Button("Forward") { library?.forward?() }
                .disabled(library?.forward == nil)
            if let sorts = library?.sort, !sorts.isEmpty {
                Menu("Sort By") { ForEach(sorts) { action($0) } }
            }
            if let filters = library?.filters, !filters.isEmpty {
                Menu("Filter") { ForEach(filters) { action($0) } }
            }
        }
    }

    private func action(_ action: LibraryMenuAction) -> some View {
        LibraryCommandItem(action: action)
    }
}

struct LibraryPlaybackMenuItems: View {
    @FocusedValue(\.libraryMenu) private var library

    var body: some View {
        if let actions = library?.playback, !actions.isEmpty {
            Divider()
            ForEach(actions) { action in
                LibraryCommandItem(action: action)
            }
        }
    }
}

private struct LibraryCommandItem: View {
    let action: LibraryMenuAction

    var body: some View {
        Group {
            if let checked = action.checked {
                Toggle(action.title, isOn: Binding(get: { checked }, set: { _ in action.perform() }))
            } else {
                Button(action.title, action: action.perform)
            }
        }
        .disabled(!action.enabled)
    }
}

struct LibraryWindowEvents: NSViewRepresentable {
    var handle: @MainActor (NSEvent, NSWindow) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handle = handle
    }

    final class MonitorView: NSView {
        var handle: (@MainActor (NSEvent, NSWindow) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .swipe]) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil, self.handle?(event, window) == true else { return event }
                return nil
            }
        }

        private func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

final class LibraryScrollPosition {
    var expandedMusicTrack: String?
    var point = NSPoint.zero
    var playlistKey: String?
    var playlistEntry: Int?
    weak var restoration: LibraryScrollRestoration.ScrollAnchor?
    let galleryItems = NSHashTable<GalleryScrollMarker.Marker>.weakObjects()
    private(set) var galleryAnchor: GalleryAnchor?
    private var shouldRestore = false

    func takeRestoration() -> Bool {
        defer { shouldRestore = false }
        return shouldRestore
    }

    struct GalleryAnchor {
        let id: GalleryScrollItemID
        let index: Int
        let width: CGFloat
        let offset: CGFloat
    }

    @MainActor
    var galleryScrollView: NSScrollView? {
        galleryItems.allObjects.lazy
            .filter { $0.window != nil }
            .compactMap(\.enclosingScrollView)
            .first
    }

    @MainActor
    func captureGalleryAnchor() {
        shouldRestore = true
        galleryAnchor = nil
        guard let scroll = galleryScrollView, let document = scroll.documentView else { return }
        point = scroll.contentView.bounds.origin
        let visible = scroll.documentVisibleRect
        let first = galleryItems.allObjects
            .filter { $0.enclosingScrollView === scroll }
            .map { ($0, document.convert($0.bounds, from: $0)) }
            .filter { $0.1.intersects(visible) }
            .min { left, right in
                if left.1.minY != right.1.minY { return left.1.minY < right.1.minY }
                return left.1.minX < right.1.minX
            }
        if let (marker, frame) = first, let id = marker.id {
            galleryAnchor = GalleryAnchor(id: id, index: marker.index, width: scroll.contentView.bounds.width,
                                          offset: visible.minY - frame.minY)
        }
    }

    @MainActor
    func galleryFrame(for id: GalleryScrollItemID, in scroll: NSScrollView) -> CGRect? {
        guard let document = scroll.documentView,
              let marker = galleryItems.allObjects.first(where: { $0.id == id && $0.enclosingScrollView === scroll })
        else { return nil }
        return document.convert(marker.bounds, from: marker)
    }

    @MainActor
    func estimatedGalleryOffset(for anchor: GalleryAnchor, in scroll: NSScrollView) -> CGFloat? {
        guard let document = scroll.documentView else { return nil }
        let frames = galleryItems.allObjects
            .filter { $0.id?.section == anchor.id.section && $0.enclosingScrollView === scroll }
            .map { (index: $0.index, frame: document.convert($0.bounds, from: $0)) }
            .filter { $0.frame.height > 0 }
            .sorted { $0.index < $1.index }
        guard let first = frames.first,
              let nextRow = frames.first(where: { $0.frame.minY > first.frame.minY + 1 })
        else { return nil }

        // Offscreen cards in a lazy grid have no frame until SwiftUI lays them
        // out. Use two realized rows to bring the saved card near the viewport.
        let columns = nextRow.index - first.index
        guard columns > 0 else { return nil }
        let rowDelta = floor(CGFloat(anchor.index - first.index) / CGFloat(columns))
        return first.frame.minY + rowDelta * (nextRow.frame.minY - first.frame.minY) + anchor.offset
    }
}

struct GalleryScrollItemID: Hashable {
    let item: Int64
    var section: String = ""
}

struct GalleryScrollMarker: NSViewRepresentable {
    let id: GalleryScrollItemID
    let index: Int
    @Environment(\.libraryScrollPosition) private var position

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        if view.position !== position {
            view.position?.galleryItems.remove(view)
            view.position = position
            position?.galleryItems.add(view)
        }
        view.id = id
        view.index = index
    }

    final class Marker: NSView {
        weak var position: LibraryScrollPosition?
        var id: GalleryScrollItemID?
        var index = 0

        override func layout() {
            super.layout()
            position?.restoration?.galleryItemDidLayout(id)
        }
    }
}

private struct LibraryScrollKey: EnvironmentKey {
    static let defaultValue: LibraryScrollPosition? = nil
}

extension EnvironmentValues {
    var libraryScrollPosition: LibraryScrollPosition? {
        get { self[LibraryScrollKey.self] }
        set { self[LibraryScrollKey.self] = newValue }
    }
}

struct LibraryScrollRestoration: NSViewRepresentable {
    var position: LibraryScrollPosition?
    var revealGalleryItem: ((GalleryScrollItemID) -> Void)? = nil
    var loadNextBatch: (() -> Void)? = nil

    func makeNSView(context: Context) -> ScrollAnchor { ScrollAnchor() }

    func updateNSView(_ view: ScrollAnchor, context: Context) {
        view.revealGalleryItem = revealGalleryItem
        view.setPosition(position)
        view.loadNextBatch = loadNextBatch
        view.schedulePrefetch()
    }

    final class ScrollAnchor: NSView {
        private weak var position: LibraryScrollPosition?
        private weak var scroll: NSScrollView?
        private var pendingRestore: NSPoint?
        private var pendingGalleryAnchor: LibraryScrollPosition.GalleryAnchor?
        private var requestedGalleryItem = false
        private var estimatedGalleryPosition = false
        private var galleryRestoreScheduled = false
        private var scrollMonitor: Any?
        var revealGalleryItem: ((GalleryScrollItemID) -> Void)?
        var loadNextBatch: (() -> Void)?
        private var prefetchScheduled = false

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            connect()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor); self.scrollMonitor = nil }
            if window != nil {
                scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    guard let self, self.pendingRestore != nil, let scroll = self.scroll,
                          event.window === scroll.window,
                          scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else { return event }
                    self.cancelRestoration()
                    return event
                }
                restore()
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            connect()
            restore()
            schedulePrefetch()
        }

        func setPosition(_ position: LibraryScrollPosition?) {
            guard self.position !== position else { return }
            self.position = position
            let restoresPosition = position?.takeRestoration() == true
            pendingRestore = restoresPosition ? position?.point : nil
            pendingGalleryAnchor = restoresPosition ? position?.galleryAnchor : nil
            requestedGalleryItem = false
            estimatedGalleryPosition = false
            position?.restoration = self
            connect()
            DispatchQueue.main.async { [weak self] in self?.restore() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self, weak position] in
                guard let self, self.position === position else { return }
                self.restore(clamp: true)
            }
        }

        private func connect() {
            // The marker can resolve the native scroll view when SwiftUI hosts
            // the restoration background separately from the scroll content.
            let gallery = pendingGalleryAnchor == nil ? nil : position?.galleryScrollView
            let enclosing = gallery ?? enclosingScrollView ?? position?.galleryScrollView
            guard scroll !== enclosing else { return }
            NotificationCenter.default.removeObserver(self)
            scroll = enclosing
            guard let enclosing else { return }
            let clip = enclosing.contentView
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(liveScrollStarted),
                                                   name: NSScrollView.willStartLiveScrollNotification, object: enclosing)
            NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }

        @objc private func liveScrollStarted(_ notification: Notification) {
            cancelRestoration()
        }

        private func cancelRestoration() {
            pendingRestore = nil
            pendingGalleryAnchor = nil
            requestedGalleryItem = false
            estimatedGalleryPosition = false
            schedulePrefetch()
        }

        @objc private func clipBoundsChanged(_ notification: Notification) {
            guard pendingRestore == nil, let clip = notification.object as? NSClipView else { return }
            position?.point = clip.bounds.origin
            schedulePrefetch()
        }

        func schedulePrefetch() {
            guard loadNextBatch != nil, !prefetchScheduled else { return }
            prefetchScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.prefetchScheduled = false
                guard self.window != nil, self.pendingRestore == nil,
                      let scroll = self.scroll, let document = scroll.documentView,
                      document.bounds.height > 0,
                      document.bounds.maxY - scroll.documentVisibleRect.maxY <= 320 else { return }
                self.loadNextBatch?()
            }
        }

        private func restore(clamp: Bool = false) {
            guard pendingRestore != nil else { return }
            if pendingGalleryAnchor != nil, position?.galleryScrollView == nil, !clamp { return }
            connect()
            guard let scroll, let pendingRestore, let document = scroll.documentView,
                  document.frame.height > 0 else { return }
            let clip = scroll.contentView
            var proposed = clip.bounds
            proposed.origin = pendingRestore
            var restoredGalleryItem = false
            if let anchor = pendingGalleryAnchor, abs(clip.bounds.width - anchor.width) > 1 {
                if let frame = position?.galleryFrame(for: anchor.id, in: scroll), frame.height > 0 {
                    proposed.origin.y = frame.minY + anchor.offset
                    restoredGalleryItem = true
                } else if !clamp {
                    if !estimatedGalleryPosition, let estimate = position?.estimatedGalleryOffset(for: anchor, in: scroll) {
                        estimatedGalleryPosition = true
                        DispatchQueue.main.async { [weak self] in
                            guard self?.pendingRestore != nil, self?.pendingGalleryAnchor?.id == anchor.id else { return }
                            let clip = scroll.contentView
                            var target = clip.bounds
                            target.origin.y = estimate
                            clip.scroll(to: clip.constrainBoundsRect(target).origin)
                            scroll.reflectScrolledClipView(clip)
                        }
                    } else if !requestedGalleryItem, !estimatedGalleryPosition {
                        requestedGalleryItem = true
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.pendingRestore != nil, !self.estimatedGalleryPosition,
                                  self.pendingGalleryAnchor?.id == anchor.id else { return }
                            self.revealGalleryItem?(anchor.id)
                        }
                    }
                    return
                }
            }
            let constrained = clip.constrainBoundsRect(proposed)
            guard clamp || restoredGalleryItem || abs(constrained.origin.y - proposed.origin.y) <= 1 else { return }
            self.pendingRestore = nil
            pendingGalleryAnchor = nil
            clip.scroll(to: constrained.origin)
            scroll.reflectScrolledClipView(clip)
        }

        func galleryItemDidLayout(_ id: GalleryScrollItemID?) {
            guard pendingRestore != nil, !galleryRestoreScheduled,
                  scroll == nil || id == pendingGalleryAnchor?.id ||
                  (!estimatedGalleryPosition && id?.section == pendingGalleryAnchor?.id.section) else { return }
            galleryRestoreScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.galleryRestoreScheduled = false
                self?.restore()
            }
        }

        deinit {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            NotificationCenter.default.removeObserver(self)
        }
    }
}

struct LibrarySearchResultRow: View {
    let hit: LibrarySearchHit
    var highlighted = false
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 9) {
                LibraryArtwork(path: artwork, symbol: symbol, width: 30, height: 30)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background {
                if highlighted { RoundedRectangle(cornerRadius: 5).fill(.selection.opacity(0.35)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private var title: String {
        switch hit {
        case .item(let item): item.title
        case .playlist(let card): card.title
        }
    }

    private var subtitle: String {
        switch hit {
        case .item(let item):
            if item.kind == .episode {
                let episode = item.episodeNo.map { String(localized: "Episode \($0)") } ?? ""
                let season = item.seasonNo.map { String(localized: "Season \($0)") } ?? ""
                return [item.subtitle, season, episode].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            return item.gallerySubtitle
        case .playlist(let card): return card.rule ?? String(localized: "Personal Playlist")
        }
    }

    private var artwork: String {
        switch hit {
        case .item(let item): item.poster
        case .playlist(let card): card.covers.first ?? ""
        }
    }

    private var symbol: String {
        switch hit {
        case .item(let item): item.gallerySymbol
        case .playlist(let card): card.isPersonal ? "music.note.list" : "sparkles"
        }
    }
}
