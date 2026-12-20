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

    func makeNSView(context: Context) -> ScrollAnchor { ScrollAnchor() }

    func updateNSView(_ view: ScrollAnchor, context: Context) {
        view.setPosition(position)
    }

    final class ScrollAnchor: NSView {
        private weak var position: LibraryScrollPosition?
        private weak var scroll: NSScrollView?
        private var pendingRestore: NSPoint?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            connect()
        }

        override func layout() {
            super.layout()
            connect()
            restore()
        }

        func setPosition(_ position: LibraryScrollPosition?) {
            guard self.position !== position else { return }
            self.position = position
            pendingRestore = position?.point
            connect()
            DispatchQueue.main.async { [weak self] in self?.restore() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self, weak position] in
                guard let self, self.position === position else { return }
                self.restore(clamp: true)
            }
        }

        private func connect() {
            let enclosing = enclosingScrollView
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
            pendingRestore = nil
        }

        @objc private func clipBoundsChanged(_ notification: Notification) {
            guard pendingRestore == nil, let clip = notification.object as? NSClipView else { return }
            position?.point = clip.bounds.origin
        }

        private func restore(clamp: Bool = false) {
            guard let scroll, let pendingRestore, let document = scroll.documentView,
                  document.frame.height > 0 else { return }
            let clip = scroll.contentView
            var proposed = clip.bounds
            proposed.origin = pendingRestore
            let constrained = clip.constrainBoundsRect(proposed)
            guard clamp || abs(constrained.origin.y - pendingRestore.y) <= 1 else { return }
            clip.scroll(to: constrained.origin)
            scroll.reflectScrolledClipView(clip)
            self.pendingRestore = nil
        }

        deinit {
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
