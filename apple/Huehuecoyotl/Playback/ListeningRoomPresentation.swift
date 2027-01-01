import AppKit
import SwiftUI

enum ListeningAmbientStyle: String, CaseIterable {
    case gallery, artist

    var title: LocalizedStringKey {
        switch self {
        case .gallery: "Gallery"
        case .artist: "Artist Photography"
        }
    }
}

/// Presentation state belongs to the window. It never owns a playback engine or ticket.
@MainActor
final class ListeningRoomPresentation: ObservableObject {
    enum Stage: Equatable { case windowed, fullscreen, ambient }
    static let rotationIntervals = [5, 15, 30, 60, 120, 300, 600, 900]

    @Published private(set) var stage: Stage = .windowed
    @Published var style: ListeningAmbientStyle {
        didSet { defaults.set(style.rawValue, forKey: "ListeningRoomAmbientStyle") }
    }
    @Published var idleSeconds: Int {
        didSet {
            defaults.set(idleSeconds, forKey: "ListeningRoomAmbientDelay")
            recordInteraction()
        }
    }
    @Published var rotationSeconds: Int {
        didSet { defaults.set(rotationSeconds, forKey: "ListeningRoomRotationInterval") }
    }
    @Published var shufflesArtwork: Bool {
        didSet { defaults.set(shufflesArtwork, forKey: "ListeningRoomShuffleArtwork") }
    }
    @Published var includesAlbumArtwork: Bool {
        didSet { defaults.set(includesAlbumArtwork, forKey: "ListeningRoomIncludeAlbumArtwork") }
    }
    @Published var startsWithArtistBackground: Bool {
        didSet { defaults.set(startsWithArtistBackground, forKey: "ListeningRoomPreferredBackgroundFirst") }
    }

    private let defaults: UserDefaults
    private weak var window: NSWindow?
    private var activity: Any?
    private var observers: [NSObjectProtocol] = []
    private var idleTask: Task<Void, Never>?
    private var previousMouseEvents = false
    private var ownsFullscreen = false
    private var enteringFullscreen = false
    private var cursorHidden = false
    private var holdsAmbient = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        style = defaults.string(forKey: "ListeningRoomAmbientStyle")
            .flatMap(ListeningAmbientStyle.init(rawValue:)) ?? .gallery
        let savedDelay = defaults.object(forKey: "ListeningRoomAmbientDelay") as? Int ?? 15
        idleSeconds = [0, 5, 15, 30, 60].contains(savedDelay) ? savedDelay : 15
        let savedRotation = defaults.object(forKey: "ListeningRoomRotationInterval") as? Int ?? 300
        rotationSeconds = (savedRotation == 0 || Self.rotationIntervals.contains(savedRotation)) ? savedRotation : 300
        shufflesArtwork = defaults.bool(forKey: "ListeningRoomShuffleArtwork")
        includesAlbumArtwork = defaults.object(forKey: "ListeningRoomIncludeAlbumArtwork") as? Bool ?? true
        startsWithArtistBackground = defaults.object(forKey: "ListeningRoomPreferredBackgroundFirst") as? Bool ?? true
    }

    func attach(to window: NSWindow?) {
        guard self.window !== window else { return }
        detach()
        self.window = window
        guard let window else { return }
        observe(NSWindow.didEnterFullScreenNotification, in: window) { room, window in
            room.enteringFullscreen = false
            if room.stage == .windowed, room.ownsFullscreen {
                room.ownsFullscreen = false
                window.toggleFullScreen(nil)
            } else {
                room.recordInteraction()
            }
        }
        observe(NSWindow.willExitFullScreenNotification, in: window) { room, _ in
            room.ownsFullscreen = false
            room.enteringFullscreen = false
            room.restoreWindowed()
        }
        observe(NSWindow.didBecomeKeyNotification, in: window) { room, _ in room.recordInteraction() }
        observe(NSWindow.didResignKeyNotification, in: window) { room, _ in
            room.wake()
            room.idleTask?.cancel()
        }
        observe(NSWindow.willCloseNotification, in: window) { room, _ in room.detach() }
    }

    func enterFullscreen() {
        guard stage == .windowed, let window, !enteringFullscreen else { return }
        stage = .fullscreen
        previousMouseEvents = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        activity = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged,
            .rightMouseDragged, .scrollWheel, .keyDown, .flagsChanged, .swipe, .magnify, .rotate,
        ]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if self.stage == .ambient {
                self.wake()
                // The input that wakes the view does not operate a newly revealed control.
                return nil
            }
            if event.type == .keyDown, event.keyCode == 53, !self.holdsAmbient {
                self.exitFullscreen()
                return nil
            }
            self.recordInteraction()
            return event
        }
        ownsFullscreen = !window.styleMask.contains(.fullScreen)
        if ownsFullscreen {
            enteringFullscreen = true
            window.toggleFullScreen(nil)
        } else {
            recordInteraction()
        }
    }

    func exitFullscreen() {
        guard stage != .windowed else { return }
        restoreWindowed()
        if ownsFullscreen, !enteringFullscreen {
            ownsFullscreen = false
            if let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }

    func setAmbientHeld(_ held: Bool) {
        holdsAmbient = held
        recordInteraction()
    }

    func previewAmbient() {
        guard stage == .fullscreen, window?.isKeyWindow == true else { return }
        idleTask?.cancel()
        stage = .ambient
        if let position = window?.mouseLocationOutsideOfEventStream,
           window?.contentView?.frame.contains(position) == true {
            NSCursor.hide()
            cursorHidden = true
        }
    }

    func wake() {
        guard stage == .ambient else { return }
        restoreCursor()
        stage = .fullscreen
        recordInteraction()
    }

    private func recordInteraction() {
        idleTask?.cancel()
        guard stage == .fullscreen, !holdsAmbient, !enteringFullscreen,
              window?.isKeyWindow == true, idleSeconds > 0 else { return }
        let delay = UInt64(idleSeconds) * 1_000_000_000
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.previewAmbient()
        }
    }

    private func restoreWindowed() {
        if stage != .windowed { window?.acceptsMouseMovedEvents = previousMouseEvents }
        stage = .windowed
        idleTask?.cancel()
        holdsAmbient = false
        restoreCursor()
        if let activity { NSEvent.removeMonitor(activity) }
        activity = nil
    }

    private func restoreCursor() {
        if cursorHidden { NSCursor.unhide() }
        cursorHidden = false
    }

    private func detach() {
        restoreWindowed()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        ownsFullscreen = false
        enteringFullscreen = false
        window = nil
    }

    private func observe(_ name: Notification.Name, in window: NSWindow,
                         action: @escaping @MainActor (ListeningRoomPresentation, NSWindow) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
            [weak self, weak window] _ in
            guard let presentation = self, let observedWindow = window else { return }
            Task { @MainActor [weak presentation, weak observedWindow] in
                if let presentation, let observedWindow { action(presentation, observedWindow) }
            }
        })
    }
}

struct ListeningRoomWindowAttachment: NSViewRepresentable {
    let presentation: ListeningRoomPresentation

    func makeNSView(context: Context) -> Attachment {
        let view = Attachment()
        view.presentation = presentation
        return view
    }

    func updateNSView(_ view: Attachment, context: Context) {}

    static func dismantleNSView(_ nsView: Attachment, coordinator: ()) {
        nsView.presentation?.attach(to: nil)
    }

    final class Attachment: NSView {
        weak var presentation: ListeningRoomPresentation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.presentation?.attach(to: self.window)
            }
        }
    }
}

struct ListeningLyric: Equatable, Identifiable {
    let id: Int
    let seconds: Double
    let text: String

    static func parse(_ lrc: String) -> [Self] {
        var offset = 0.0
        var entries: [(time: Double, text: String)] = []
        for line in lrc.split(whereSeparator: \.isNewline) {
            var rest = line.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\u{feff}")))
            var times: [Double] = []
            while rest.first == "[", let end = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<end]
                rest = String(rest[rest.index(after: end)...])
                if tag.hasPrefix("offset:"), let milliseconds = Int(tag.dropFirst(7)) {
                    offset = Double(milliseconds) / 1_000
                }
                let parts = tag.split(separator: ":", maxSplits: 1)
                if parts.count == 2, let minutes = Int(parts[0]), minutes >= 0,
                   let seconds = Double(parts[1]), seconds >= 0, seconds < 60 {
                    times.append(Double(minutes) * 60 + seconds)
                }
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { entries.append(contentsOf: times.map { ($0, text) }) }
        }
        return entries.enumerated().sorted { left, right in
            left.element.time == right.element.time ? left.offset < right.offset : left.element.time < right.element.time
        }.map { entry in
            Self(id: entry.offset, seconds: max(0, entry.element.time + offset), text: entry.element.text)
        }
    }
}
