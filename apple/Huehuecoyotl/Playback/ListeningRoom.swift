import CoreAudio
import AppKit
import ImageIO
import SwiftUI

struct ListeningRoom: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    @ObservedObject var playback: CatalogMusicPlayback
    @ObservedObject var presentation: ListeningRoomPresentation
    let track: MusicTicket.Metadata
    let fullscreen: Bool
    var back: () -> Void
    var showAlbum: (Int64) -> Void
    var showArtist: (Int64) -> Void
    let artworkNamespace: Namespace.ID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var panel: Panel?
    @State private var showsOutput = false
    @State private var showsPresentation = false

    private enum Panel { case queue, lyrics }
    private var tint: Color { listeningTint(library.listeningVisuals?.color) }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 700
            let availableWidth = geometry.size.width - (wide && panel != nil ? min(320, geometry.size.width * 0.28) : 0)
            let coverSize = min(fullscreen ? 570 : 350,
                                max(148, geometry.size.height * (fullscreen ? 0.63 : 0.57)),
                                max(150, availableWidth * (wide ? 0.47 : 0.62)))
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 22)
                    .padding(.top, fullscreen ? 24 : 12)
                if let failure = playback.status.failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .padding()
                }
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        VStack(spacing: 18) {
                            composition(wide: wide, coverSize: coverSize)
                                .frame(maxWidth: 1400)
                            if !wide, let panel { sidePanel(panel) }
                        }
                        .frame(maxWidth: .infinity, minHeight: max(0, geometry.size.height - 155), alignment: .center)
                        .padding(.horizontal, 22)
                    }
                    if wide, let panel {
                        sidePanel(panel)
                            .frame(width: min(320, geometry.size.width * 0.28))
                            .padding(.trailing, 22)
                            .padding(.vertical, 16)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                ListeningTransport(library: library, session: session, playback: playback)
                    .overlay(alignment: .bottomLeading) {
                        secondaryControls
                    }
                    .overlay(alignment: .bottomTrailing) {
                        trailingControls(showsVolume: wide)
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, fullscreen ? 24 : 15)
            }
        }
        .background { ListeningRoomBackground(tint: tint) }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(Color.white)
        .tint(.white)
        .navigationTitle("Now Playing")
        .task(id: library.nowPlayingMusicTicket) {
            library.loadListeningRoom()
            if panel == .lyrics { library.loadListeningLyrics() }
        }
        .onChange(of: panel) { _ in updateAmbientHold() }
        .onChange(of: showsOutput) { _ in updateAmbientHold() }
        .onChange(of: showsPresentation) { _ in updateAmbientHold() }
        .onDisappear {
            if fullscreen { presentation.setAmbientHeld(false) }
        }
        .accessibilityIdentifier(fullscreen ? "listening-room-fullscreen" : "listening-room")
    }

    private var header: some View {
        HStack {
            Button(action: back) {
                Label(fullscreen ? "Exit Fullscreen" : "Library",
                      systemImage: fullscreen ? "arrow.down.right.and.arrow.up.left" : "chevron.left")
            }
            .accessibilityIdentifier("listening-library")
            .buttonStyle(.borderless)
            if !track.artists.isEmpty {
                Text(track.artists).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if fullscreen {
                Button { showsPresentation.toggle() } label: {
                    Label("Ambient Presentation", systemImage: "moon.stars")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Ambient Presentation")
                .popover(isPresented: $showsPresentation, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Ambient Style", selection: $presentation.style) {
                            ForEach(ListeningAmbientStyle.allCases, id: \.self) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        Picker("Enter Ambient After", selection: $presentation.idleSeconds) {
                            Text("Never").tag(0)
                            ForEach([5, 15, 30, 60], id: \.self) { seconds in
                                Text(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
                                    .tag(seconds)
                            }
                        }
                        if presentation.style == .artist {
                            Picker("Change Background Every", selection: $presentation.rotationSeconds) {
                                ForEach(ListeningRoomPresentation.rotationIntervals, id: \.self) { seconds in
                                    Text(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
                                        .tag(seconds)
                                }
                                Text("Keep one picture").tag(0)
                            }
                            Toggle("Shuffle artwork", isOn: $presentation.shufflesArtwork)
                            Toggle("Include album artwork", isOn: $presentation.includesAlbumArtwork)
                            Toggle("Start with artist page background", isOn: $presentation.startsWithArtistBackground)
                        }
                        Button("Preview Ambient") {
                            showsPresentation = false
                            panel = nil
                            presentation.previewAmbient()
                        }
                    }
                    .padding(14)
                    .frame(width: 344)
                }
            } else {
                Button { presentation.enterFullscreen() } label: {
                    Label("Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("listening-enter-fullscreen")
            }
        }
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func composition(wide: Bool, coverSize: CGFloat) -> some View {
        if wide {
            HStack(alignment: .center, spacing: fullscreen ? 46 : 28) {
                cover(size: coverSize)
                information.frame(maxWidth: coverSize + 75, alignment: .leading)
            }
        } else {
            VStack(alignment: .center, spacing: 16) {
                cover(size: min(coverSize, 245))
                information
                    .frame(maxWidth: min(coverSize, 340), alignment: .leading)
            }
        }
    }

    private func cover(size: CGFloat) -> some View {
        ListeningJacket(library: library, session: session, track: track, size: size)
            .matchedGeometryEffect(id: track.albumId, in: artworkNamespace)
            .id(track.albumId)
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !track.album.isEmpty {
                Text(track.album).font(fullscreen ? .title3 : .callout).foregroundStyle(.secondary)
            }
            Text(track.title)
                .font(.system(size: fullscreen ? 52 : 37, weight: .semibold))
                .tracking(fullscreen ? -1.8 : -0.8)
                .minimumScaleFactor(0.7)
                .lineLimit(3)
                .accessibilityAddTraits(.isHeader)
                .id(track.id)
                .transition(.opacity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: track.id)
            HStack(spacing: 10) {
                if !track.artists.isEmpty, track.artistId > 0 {
                    Button { showArtist(track.artistId) } label: {
                        Label(track.artists, systemImage: "person.crop.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Open Artist")
                } else if !track.artists.isEmpty {
                    Text(track.artists).foregroundStyle(.secondary)
                }
                if track.albumId > 0, !track.album.isEmpty {
                    Button { showAlbum(track.albumId) } label: {
                        Label("Album", systemImage: "opticaldisc")
                    }
                    .buttonStyle(.borderless)
                    .help("Open Album")
                }
            }
            if !format.isEmpty {
                Text(format)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    private var format: String {
        var values: [String] = []
        if !track.codec.isEmpty { values.append(track.codec.uppercased()) }
        if track.bitDepth > 0 { values.append(String(localized: "\(track.bitDepth) bit")) }
        if track.sampleRate > 0 {
            let rate = (Double(track.sampleRate) / 1_000).formatted(.number.precision(.fractionLength(0...2)))
            values.append(String(localized: "\(rate) kHz"))
        }
        return values.joined(separator: " · ")
    }

    private var secondaryControls: some View {
        HStack(spacing: 3) {
            Button { library.toggleListeningFavorite(track.id) } label: {
                Label(library.listeningFavorites.contains(track.id) ? "Remove Favourite" : "Favourite",
                      systemImage: library.listeningFavorites.contains(track.id) ? "heart.fill" : "heart")
                    .labelStyle(.iconOnly)
            }
            .help("Favourite")
            Button { togglePanel(.lyrics) } label: {
                Label("Synced Lyrics", systemImage: panel == .lyrics ? "quote.bubble.fill" : "quote.bubble")
                    .labelStyle(.iconOnly)
            }
            .help("Synced Lyrics")
        }
        .buttonStyle(.borderless)
        .padding(.bottom, 6)
    }

    private func trailingControls(showsVolume: Bool) -> some View {
        HStack(spacing: 4) {
            if showsVolume {
                Slider(value: Binding(get: { playback.effectiveVolume }, set: { playback.changeVolume($0) }),
                       in: 0...100) { Text("Volume") }
                    .frame(width: 70)
                    .disabled(playback.audioPreferences.bitPerfect)
            }
            PlaybackSpeedMenu(speed: playback.effectiveSpeed) { session.changePlaybackSpeed($0) }
                .disabled(!session.canChangePlaybackSpeed || playback.status.ended)
            Button { showsOutput.toggle() } label: {
                Label("Audio Output", systemImage: "speaker.wave.2")
                    .labelStyle(.iconOnly)
            }
            .help("Audio Output and Volume")
            .accessibilityIdentifier("listening-output")
            .popover(isPresented: $showsOutput, arrowEdge: .top) {
                ListeningOutput(session: session, playback: playback)
            }
            Button { togglePanel(.queue) } label: {
                Label("Up Next", systemImage: panel == .queue ? "list.bullet.circle.fill" : "list.bullet")
                    .labelStyle(.iconOnly)
            }
            .help("Up Next")
            .accessibilityIdentifier("listening-queue")
        }
        .buttonStyle(.borderless)
        .padding(.bottom, 6)
    }

    private func togglePanel(_ newPanel: Panel) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
            panel = panel == newPanel ? nil : newPanel
        }
        if panel == .lyrics { library.loadListeningLyrics() }
    }

    private func updateAmbientHold() {
        if fullscreen { presentation.setAmbientHeld(panel != nil || showsOutput || showsPresentation) }
    }

    private func sidePanel(_ panel: Panel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(panel == .queue ? "Up Next" : "Synced Lyrics")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { togglePanel(panel) } label: {
                    Label("Close Panel", systemImage: "xmark").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
            }
            if panel == .queue {
                ListeningQueue(library: library, session: session)
            } else {
                ListeningLyrics(lines: library.listeningLyrics, playback: playback)
            }
        }
        .padding(12)
        .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ListeningMiniPlayer: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    @ObservedObject var playback: CatalogMusicPlayback
    let track: MusicTicket.Metadata
    let artworkNamespace: Namespace.ID
    let open: () -> Void
    @State private var showsQueue = false
    @State private var showsOutput = false

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 8) {
                    LibraryArtwork(path: track.poster, symbol: "music.note", width: 42, height: 42)
                        .matchedGeometryEffect(id: track.albumId, in: artworkNamespace)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.headline).lineLimit(1)
                        if !track.artists.isEmpty {
                            Text(track.artists).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .help("Now Playing")
            .accessibilityIdentifier("listening-open")
            .frame(minWidth: 95, maxWidth: .infinity, alignment: .leading)
            ListeningTransport(library: library, session: session, playback: playback, compact: true)
                .frame(minWidth: 130, maxWidth: 385)
            HStack(spacing: 9) {
                PlaybackSpeedMenu(speed: playback.effectiveSpeed) { session.changePlaybackSpeed($0) }
                    .disabled(!session.canChangePlaybackSpeed || playback.status.ended)
                Button { showsOutput.toggle() } label: {
                    Label("Audio Output", systemImage: "speaker.wave.2").labelStyle(.iconOnly)
                }
                .help("Audio Output and Volume")
                .popover(isPresented: $showsOutput, arrowEdge: .top) {
                    ListeningOutput(session: session, playback: playback)
                }
                Button { showsQueue.toggle() } label: {
                    Label("Up Next", systemImage: "list.bullet").labelStyle(.iconOnly)
                }
                .help("Up Next")
                .popover(isPresented: $showsQueue, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Up Next").font(.headline)
                        ListeningQueue(library: library, session: session)
                    }
                    .padding(12)
                    .frame(width: 300, height: 280)
                }
            }
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .accessibilityIdentifier("listening-compact")
    }
}

private struct ListeningTransport: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    @ObservedObject var playback: CatalogMusicPlayback
    var compact = false

    var body: some View {
        VStack(spacing: compact ? 1 : 7) {
            if !compact { ListeningSeekBar(playback: playback, peaks: library.listeningVisuals?.peaks ?? []) }
            transport
            if compact { ListeningSeekBar(playback: playback, peaks: [], compact: true) }
        }
    }

    private var transport: some View {
        let status = playback.status
        let queue = library.musicQueue
        return HStack(spacing: compact ? 5 : 12) {
            Button {
                if let queue { library.setMusicQueueMode(shuffle: !queue.shuffle, session: session) }
            } label: {
                Label(queue?.shuffle == true ? "Turn Shuffle Off" : "Turn Shuffle On", systemImage: "shuffle")
                    .labelStyle(.iconOnly)
            }
            .foregroundStyle(queue?.shuffle == true ? Color.accentColor : Color.secondary)
            .disabled(queue == nil || library.isChangingMusicQueue)
            .help("Shuffle")
            Button { library.playPreviousMusic(session: session) } label: {
                Label("Previous Track", systemImage: "backward.end.fill").labelStyle(.iconOnly)
            }
            .disabled(library.isChangingMusicQueue || ((queue?.position ?? 0) == 0 && status.position < 3))
            .help("Previous Track")
            Button {
                if status.ended { library.resumeMusicQueue(session: session) }
                else { session.togglePlayback() }
            } label: {
                Label(status.isPlaying ? "Pause" : "Play", systemImage: status.isPlaying ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .frame(width: compact ? 22 : 34, height: compact ? 19 : 32)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.space, modifiers: [])
            .disabled((!status.ready && !status.ended) || playback.signalPath?.unavailable == true)
            .accessibilityIdentifier("listening-play-pause")
            Button { library.playNextMusic(session: session) } label: {
                Label("Next Track", systemImage: "forward.end.fill").labelStyle(.iconOnly)
            }
            .disabled(!library.canPlayNextMusic)
            .help("Next Track")
            Button {
                if let queue { library.setMusicQueueMode(repeatMode: queue.repeatMode.next, session: session) }
            } label: {
                Label(queue?.repeatMode.title ?? "Repeat", systemImage: queue?.repeatMode == .one ? "repeat.1" : "repeat")
                    .labelStyle(.iconOnly)
            }
            .foregroundStyle(queue?.repeatMode != .off && queue != nil ? Color.accentColor : Color.secondary)
            .disabled(queue == nil || library.isChangingMusicQueue)
            .help("Repeat")
        }
        .buttonStyle(.borderless)
    }
}

private struct ListeningSeekBar: View {
    @ObservedObject var playback: CatalogMusicPlayback
    let peaks: [UInt8]
    var compact = false
    @State private var tracking = false
    @State private var position = 0.0
    @FocusState private var waveformFocused: Bool

    var body: some View {
        let duration = playback.status.duration
        if duration.isFinite, duration > 0 {
            let current = min(tracking ? position : playback.status.position, duration)
            HStack(spacing: 7) {
                if !compact { MusicDuration(milliseconds: Int64(current * 1000)).frame(width: 43) }
                if peaks.isEmpty || compact {
                    Slider(value: Binding(get: { current }, set: update), in: 0...duration, onEditingChanged: { active in
                        tracking = active
                        if active { position = current } else { playback.seek(to: min(position, duration)) }
                    }) { Text("Playback Position") }
                } else {
                    waveform(current: current, duration: duration)
                }
                if !compact { MusicDuration(milliseconds: Int64(duration * 1000)).frame(width: 43) }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .disabled(playback.status.ended)
            .onChange(of: playback.source) { _ in tracking = false }
        } else if !compact {
            ProgressView(playback.status.buffering ? "Buffering…" : "Opening Track…")
                .controlSize(.small)
        }
    }

    private func waveform(current: Double, duration: Double) -> some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let visible = max(1, min(peaks.count, Int(size.width / 3)))
                let step = size.width / Double(visible)
                let maximum = Double(max(1, peaks.max() ?? 1))
                for index in 0..<visible {
                    let start = index * peaks.count / visible
                    let end = (index + 1) * peaks.count / visible
                    let amplitude = Double(peaks[start..<end].max() ?? 0) / maximum
                    let height = max(3, size.height * amplitude)
                    let bar = CGRect(x: Double(index) * step, y: (size.height - height) / 2,
                                     width: max(1, step - 1.5), height: height)
                    let color = Double(index) / Double(visible) <= current / duration ? Color.white : Color.white.opacity(0.30)
                    context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(color))
                }
            }
            .accessibilityHidden(true)
            Slider(value: Binding(get: { current }, set: update), in: 0...duration, onEditingChanged: { active in
                tracking = active
                if active { position = current } else { playback.seek(to: min(position, duration)) }
            }) { Text("Playback Position") }
            .focused($waveformFocused)
            .opacity(waveformFocused ? 1 : 0.02)
            .accessibilityValue(Text(Duration.seconds(current).formatted(.time(pattern: .minuteSecond))))
            .accessibilityIdentifier("listening-waveform-seek")
        }
        .frame(height: 27)
    }

    private func update(_ value: Double) {
        position = value
        if !tracking { playback.seek(to: value) }
    }
}

private struct ListeningOutput: View {
    @ObservedObject var session: MacPlaybackSession
    @ObservedObject var playback: CatalogMusicPlayback

    private var devices: [String] {
        session.musicOutputDevices.keys.sorted { first, second in
            let firstName = session.musicOutputDevices[first] ?? ""
            let secondName = session.musicOutputDevices[second] ?? ""
            let order = firstName.localizedStandardCompare(secondName)
            return order == .orderedSame ? first < second : order == .orderedAscending
        }
    }

    @Environment(\.openURL) private var openURL
    @State private var showsDevices = true
    @State private var showsAdvanced = false

    private var selectedUID: String { session.musicAudioPreferences.deviceUID }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Where do you want to listen?").font(.headline)
            activeOutput
            DisclosureGroup("Devices", isExpanded: $showsDevices) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("On This Mac").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        deviceRow("", name: String(localized: "Follow System"), symbol: "macwindow")
                        if !selectedUID.isEmpty, session.musicOutputDevices[selectedUID] == nil {
                            Label("Preferred device disconnected", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(devices, id: \.self) { uid in
                            if let name = session.musicOutputDevices[uid],
                               session.musicOutputTransports[uid] != kAudioDeviceTransportTypeAirPlay {
                                deviceRow(uid, name: name, symbol: deviceIcon(uid))
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 140)
                VStack(alignment: .leading, spacing: 4) {
                    Text("AirPlay").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Button {
                        guard let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") else { return }
                        openURL(url) { accepted in
                            if !accepted {
                                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/System Settings.app"),
                                                                   configuration: .init(), completionHandler: nil)
                            }
                        }
                    } label: {
                        Label("Open macOS Sound Settings…", systemImage: "airplay.audio")
                    }
                    Text(selectedUID.isEmpty
                         ? "Choose an AirPlay receiver in Sound. This changes the output for your Mac."
                         : "Choose Follow System first to hear music on the Mac’s AirPlay output.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
            Divider()
            Slider(value: Binding(get: { playback.effectiveVolume }, set: { playback.changeVolume($0) }), in: 0...100) {
                Text("App Volume")
            }
            .disabled(playback.audioPreferences.bitPerfect)
            DisclosureGroup("Advanced Audio", isExpanded: $showsAdvanced) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Request Bit-perfect Music", isOn: $session.musicAudioPreferences.bitPerfect)
                        .disabled(!session.musicRouteSupportsBitPerfectRequest)
                    if !session.musicRouteSupportsBitPerfectRequest {
                        Text("Bit-perfect is unavailable on wireless output. Your local preference is retained.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let path = playback.signalPath, path.sourceRate > 0 {
                        Text("Source: \(path.sourceRate) Hz · \(path.sourceChannels) channels")
                        if session.isWirelessMusicOutput(path.deviceUID) {
                            Text("Receiver output format is unavailable.")
                        } else if path.outputRate > 0 {
                            Text("Engine output: \(path.outputRate) Hz · \(path.outputChannels) channels")
                        }
                    }
                }
                .font(.caption)
                .padding(.top, 6)
            }
        }
        .padding(14)
        .frame(width: 350)
    }

    @ViewBuilder
    private var activeOutput: some View {
        if let path = playback.signalPath, !path.unavailable {
            VStack(alignment: .leading, spacing: 3) {
                Text(path.deviceName ?? String(localized: "Active Output")).fontWeight(.semibold)
                if session.isWirelessMusicOutput(path.deviceUID) {
                    Label("Shared Wireless Output", systemImage: "speaker.wave.2")
                } else if path.exclusive {
                    Text(path.formatMatches ? "Exclusive Output · Bit-perfect" : "Exclusive Output · Converted")
                } else if path.usingDefaultFallback {
                    Text("Shared Output · Using System Default")
                } else if playback.audioPreferences.bitPerfect {
                    Text("Shared Output · Exclusive Access Unavailable")
                } else {
                    Text("Shared Output")
                }
            }
            .accessibilityElement(children: .combine)
        } else if playback.signalPath?.unavailable == true {
            Label("Audio Output Unavailable", systemImage: "speaker.slash")
        } else {
            Text("Waiting for audio output").foregroundStyle(.secondary)
        }
    }

    private func deviceRow(_ uid: String, name: String, symbol: String) -> some View {
        Button {
            session.musicAudioPreferences.deviceUID = uid
        } label: {
            HStack {
                Label(name, systemImage: symbol)
                Spacer()
                if selectedUID == uid { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedUID == uid ? .isSelected : [])
    }

    private func deviceIcon(_ uid: String) -> String {
        switch session.musicOutputTransports[uid] {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "headphones"
        case kAudioDeviceTransportTypeUSB: "cable.connector"
        default: "speaker.wave.2"
        }
    }
}

private struct ListeningQueue: View {
    @ObservedObject var library: MediaLibrary
    let session: MacPlaybackSession

    var body: some View {
        if let queue = library.musicQueue, queue.count > 0 {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(queue.entries, id: \.index) { entry in
                            row(entry, in: queue).id(entry.index)
                        }
                    }
                }
                .frame(minHeight: 103, idealHeight: 220, maxHeight: 450)
                .onAppear { proxy.scrollTo(queue.position, anchor: .top) }
                .onChange(of: queue.position) { proxy.scrollTo($0, anchor: .top) }
            }
        } else {
            Text("The music queue is empty").foregroundStyle(.secondary)
        }
    }

    private func row(_ entry: MusicQueueEntry, in queue: MusicQueue) -> some View {
        let current = entry.index == queue.position
        return HStack(spacing: 3) {
            Button { library.jumpToMusic(entry, session: session) } label: {
                HStack(spacing: 6) {
                    LibraryArtwork(path: entry.poster, symbol: "music.note", width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).font(.callout.weight(.medium)).lineLimit(1)
                        if current { Text("Now Playing").font(.caption).foregroundStyle(.secondary) }
                        else { MusicDuration(milliseconds: entry.durationMs).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(current ? .isSelected : [])
            .disabled(library.isChangingMusicQueue)
            Menu {
                Button("Move Up") { library.moveMusic(entry, to: entry.index - 1, session: session) }
                    .disabled(entry.index == 0)
                Button("Move Down") { library.moveMusic(entry, to: entry.index + 1, session: session) }
                    .disabled(entry.index + 1 >= queue.count)
                Divider()
                Button("Remove from Queue", role: .destructive) { library.removeMusic(entry, session: session) }
            } label: {
                Label("Queue Actions for \(entry.title)", systemImage: "ellipsis").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(library.isChangingMusicQueue)
        }
        .padding(5)
        .background(current ? .white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct ListeningLyrics: View {
    let lines: [ListeningLyric]?
    @ObservedObject var playback: CatalogMusicPlayback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let lines, !lines.isEmpty {
            let current = lines.last { $0.seconds <= playback.status.position }?.id
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(lines) { line in
                            Button { playback.seek(to: line.seconds) } label: {
                                Text(line.text)
                                    .font(.headline)
                                    .foregroundStyle(current == line.id ? .primary : .secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(current == line.id ? .isSelected : [])
                            .id(line.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 100, maxHeight: 430)
                .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
                .onChange(of: current) { newLine in
                    guard let newLine else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                        proxy.scrollTo(newLine, anchor: .center)
                    }
                }
            }
        } else if lines != nil {
            Text("No synced lyrics for this track.").font(.callout).foregroundStyle(.secondary)
        } else {
            ProgressView("Looking for synced lyrics…").controlSize(.small)
        }
    }
}

struct ListeningAmbient: View {
    @ObservedObject var library: MediaLibrary
    let track: MusicTicket.Metadata
    let visuals: MusicPresentation?
    @ObservedObject var presentation: ListeningRoomPresentation

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var displayed: AmbientFrame?
    @State private var incoming: AmbientFrame?

    struct Rotation: Equatable {
        let artist: Int64
        let fallbackArtist: String?
        let style: ListeningAmbientStyle
        let seconds: Int
        let shuffle: Bool
        let covers: Bool
        let preferred: Bool
        let reduceMotion: Bool
    }

    private struct AmbientFrame {
        let image: CGImage
        let tint: String?
        var fillsScreen: Bool { Double(image.width) / Double(image.height) >= 1.35 }
    }

    private var rotation: Rotation {
        let fallbackArtist = track.artistId > 0 ? nil : (track.artists.isEmpty ? track.album : track.artists)
        return .init(artist: track.artistId, fallbackArtist: fallbackArtist,
              style: presentation.style, seconds: presentation.rotationSeconds,
              shuffle: presentation.shufflesArtwork, covers: presentation.includesAlbumArtwork,
              preferred: presentation.startsWithArtistBackground, reduceMotion: reduceMotion)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let hasPhoto = displayed != nil || incoming != nil
            let coverSize = min(size.width * (hasPhoto ? 0.17 : 0.55),
                                size.height * (hasPhoto ? 0.23 : 0.57))
            ZStack(alignment: hasPhoto ? .bottomLeading : .center) {
                ListeningRoomBackground(tint: listeningTint(visuals?.color))
                if let displayed { backdrop(displayed, size: size) }
                if let incoming {
                    backdrop(incoming, size: size).transition(.opacity).zIndex(1)
                }
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let phase = Int(context.date.timeIntervalSinceReferenceDate / 60) % 4
                    VStack(alignment: hasPhoto ? .leading : .center, spacing: 14) {
                        LibraryArtwork(path: track.artwork, symbol: "music.note", width: coverSize, height: coverSize)
                            .shadow(color: .black.opacity(0.42), radius: 22, y: 12)
                        Text(track.title)
                            .font(.system(size: min(72, max(24, size.width * 0.045)), weight: .semibold))
                            .lineLimit(3)
                            .minimumScaleFactor(0.7)
                            .accessibilityAddTraits(.isHeader)
                        if !track.artists.isEmpty || !track.album.isEmpty {
                            Text([track.artists, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .multilineTextAlignment(hasPhoto ? .leading : .center)
                    .padding(size.width * 0.07)
                    .offset(x: reduceMotion ? 0 : Double(phase) * 2 - 3,
                            y: reduceMotion ? 0 : Double(phase % 2) * 4 - 2)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 2), value: phase)
                }
                .zIndex(2)
                Button {
                    presentation.wake()
                } label: {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Wake Playback Controls")
                .accessibilityIdentifier("listening-ambient-wake")
                .keyboardShortcut(.escape, modifiers: [])
                .zIndex(3)
            }
            .clipped()
            .task(id: rotation) {
                let pixels = Int(min(2560, max(600, max(size.width, size.height) * displayScale)))
                await rotate(rotation, pixels: pixels)
            }
        }
        .foregroundStyle(Color.white)
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("listening-ambient")
    }

    private func backdrop(_ frame: AmbientFrame, size: CGSize) -> some View {
        ZStack(alignment: .trailing) {
            ListeningRoomBackground(tint: listeningTint(frame.tint))
            Image(decorative: frame.image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: frame.fillsScreen ? .fill : .fit)
                .frame(width: frame.fillsScreen ? size.width : size.width * 0.64,
                       height: frame.fillsScreen ? size.height : size.height * 0.87)
                .clipped()
                .padding(.trailing, frame.fillsScreen ? 0 : size.width * 0.05)
            LinearGradient(colors: [.black.opacity(0.82), .black.opacity(0.18), .clear],
                           startPoint: .bottomLeading, endPoint: .topTrailing)
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func rotate(_ config: Rotation, pixels: Int) async {
        if let incoming {
            displayed = incoming
            self.incoming = nil
        }
        guard config.style == .artist else { displayed = nil; return }
        let collection = config.artist > 0 ? try? await library.loadArtistArtwork(config.artist) : nil
        guard !Task.isCancelled else { return }
        let pictures = collection?.ambientPictures(includeCovers: config.covers, usePreferred: config.preferred,
                                                  shuffle: config.shuffle) ?? []
        if pictures.isEmpty {
            let path = visuals?.artistPhoto ?? ""
            let fallback = path.isEmpty && config.covers ? track.artwork : path
            let image = await decode(fallback, pixels: pixels)
            guard !Task.isCancelled else { return }
            if let image { await show(image, reduceMotion: config.reduceMotion) }
            else { displayed = nil }
            return
        }

        let clock = ContinuousClock()
        var candidates = pictures
        var index = 0
        var shownAt: ContinuousClock.Instant?
        while !Task.isCancelled, !candidates.isEmpty {
            let item = candidates[index]
            let resolved: ArtistArtworkPicture?
            if let collection {
                resolved = try? await library.prepareArtistPicture(item, in: collection)
            } else {
                resolved = item
            }
            let frame = await decode(resolved?.path ?? "", pixels: pixels)
            guard !Task.isCancelled else { return }
            guard let frame else {
                candidates.remove(at: index)
                if candidates.isEmpty {
                    if shownAt == nil { displayed = nil }
                    return
                }
                index %= candidates.count
                continue
            }
            // Decode the next image before its deadline, holding the current one through any delay.
            if let shownAt {
                if candidates.count < 2 { return }
                try? await clock.sleep(until: shownAt.advanced(by: .seconds(config.seconds)))
                guard !Task.isCancelled else { return }
            }
            shownAt = clock.now
            await show(frame, reduceMotion: config.reduceMotion)
            if config.seconds == 0 || candidates.count == 1 { return }
            index = (index + 1) % candidates.count
        }
    }

    private func show(_ frame: AmbientFrame, reduceMotion: Bool) async {
        guard !Task.isCancelled else { return }
        if displayed == nil || reduceMotion {
            displayed = frame
            return
        }
        withAnimation(.easeInOut(duration: 1.25)) { incoming = frame }
        try? await Task.sleep(nanoseconds: 1_250_000_000)
        guard !Task.isCancelled else { return }
        withTransaction(Transaction(animation: nil)) {
            displayed = frame
            incoming = nil
        }
    }

    private func decode(_ path: String, pixels: Int) async -> AmbientFrame? {
        guard !path.isEmpty, !Task.isCancelled,
              let image = await LibraryArtwork.thumbnail(path: path, maxPixelSize: pixels)
        else { return nil }
        return await Task.detached(priority: .utility) {
            var bytes = [UInt8](repeating: 0, count: 4)
            let tint = bytes.withUnsafeMutableBytes { buffer -> String? in
                guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return nil }
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return String(format: "#%02x%02x%02x", Int(buffer[0]) / 2, Int(buffer[1]) / 2, Int(buffer[2]) / 2)
            }
            return AmbientFrame(image: image, tint: tint)
        }.value
    }
}

private struct ListeningRoomBackground: View {
    let tint: Color

    var body: some View {
        ZStack {
            Color(red: 0.067, green: 0.058, blue: 0.096)
            RadialGradient(colors: [tint.opacity(0.72), tint.opacity(0.15), .clear],
                           center: .topLeading, startRadius: 16, endRadius: 650)
        }
    }
}

private func listeningTint(_ value: String?) -> Color {
    guard let value, value.first == "#", value.count == 7, let hex = UInt32(value.dropFirst(), radix: 16)
    else { return Color(red: 0.34, green: 0.25, blue: 0.54) }
    return Color(red: Double((hex >> 16) & 255) / 255,
                 green: Double((hex >> 8) & 255) / 255,
                 blue: Double(hex & 255) / 255)
}

private struct ListeningJacket: View {
    @ObservedObject var library: MediaLibrary
    let session: MacPlaybackSession
    let track: MusicTicket.Metadata
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reversed = false
    @State private var showsTracks = false
    @State private var backImage: CGImage?
    @FocusState private var focusedSide: Side?
    private enum Side: Hashable { case front, back }

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Button { flip(toBack: true) } label: {
                    LibraryArtwork(path: track.artwork, symbol: "music.note", width: size, height: size)
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "arrow.clockwise")
                                .font(.callout.weight(.medium))
                                .padding(8)
                                .background(.black.opacity(0.55), in: Circle())
                                .padding(8)
                                .accessibilityHidden(true)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Flip Album Cover")
                .help("See the reverse and tracklist")
                .focused($focusedSide, equals: .front)
                .accessibilityHidden(reversed)
                .allowsHitTesting(!reversed)
                .modifier(JacketRotation(angle: reversed ? 180 : 0))

                reverse
                    .accessibilityHidden(!reversed)
                    .allowsHitTesting(reversed)
                    .modifier(JacketRotation(angle: reversed ? 0 : -180))
            }
            .frame(width: size, height: size)
            .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 9))
            .shadow(color: .black.opacity(0.39), radius: 15, y: 7)
        }
        .task(id: library.nowPlayingMusicTicket) {
            backImage = nil
            if reversed { library.loadListeningReverse() }
        }
        .task(id: library.listeningBackCover) {
            guard let bytes = library.listeningBackCover else {
                backImage = nil
                return
            }
            let image = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
                let options = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1_200,
                ] as CFDictionary
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
            }.value
            if !Task.isCancelled { backImage = image }
        }
        .accessibilityIdentifier("listening-album-cover")
    }

    private var reverse: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(backImage != nil && !showsTracks ? "Back Cover" : "Tracklist")
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if backImage != nil {
                    Button(showsTracks ? "Artwork" : "Tracks") { showsTracks.toggle() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                Button { flip(toBack: false) } label: {
                    Label("Front Cover", systemImage: "arrow.counterclockwise").labelStyle(.iconOnly)
                }
                .focused($focusedSide, equals: .back)
                .buttonStyle(.borderless)
                .help("Front Cover")
            }
            if let backImage, !showsTracks {
                Image(decorative: backImage, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Album Back Cover")
            } else if let album = library.listeningAlbum, !album.tracks.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(album.tracks) { song in
                            Button {
                                library.playMusic(itemID: album.id, startingAt: song.id,
                                                  versionID: album.versionId, session: session)
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    if track.id == song.id { Image(systemName: "waveform") }
                                    else if song.number > 0 { Text(song.number.formatted()).monospacedDigit() }
                                    Text(song.title).lineLimit(1)
                                    Spacer(minLength: 1)
                                    if size >= 200 { MusicDuration(milliseconds: song.durationMs) }
                                }
                                .font(.caption)
                                .foregroundStyle(track.id == song.id ? .primary : .secondary)
                                .contentShape(Rectangle())
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                            .disabled(song.fileId <= 0 || library.isPreparingMusicPlayback)
                            .accessibilityAddTraits(track.id == song.id ? .isSelected : [])
                        }
                    }
                }
                HStack(spacing: 5) {
                    if let year = album.year { Text(String(year)) }
                    if !album.genre.isEmpty { Text(album.genre) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
                Text("Tracklist unavailable").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(11)
        .frame(width: size, height: size, alignment: .topLeading)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 9))
    }

    private func flip(toBack: Bool) {
        if toBack { library.loadListeningReverse() }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.42)) { reversed = toBack }
        focusedSide = toBack ? .back : .front
    }
}

private struct JacketRotation: AnimatableModifier {
    var angle: Double

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        content
            .opacity(abs(angle) >= 90 ? 0 : 1)
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.54)
    }
}
