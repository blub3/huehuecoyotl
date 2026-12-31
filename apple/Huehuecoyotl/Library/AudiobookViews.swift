import SwiftUI

struct AudiobookDetailView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let showBook: (Int64) -> Void
    let showGroup: (Int64, Bool) -> Void
    @State private var showsMatch = false

    var body: some View {
        Group {
            if let book = library.book {
                GalleryPage(maxWidth: GalleryWidth.detail) {
                    bookHeader(book)
                    if !book.description.isEmpty {
                        Text(book.description)
                            .frame(maxWidth: GalleryWidth.prose, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    if !book.chapters.isEmpty {
                        let position = UInt64(max(0, book.positionMs))
                        let chapter = book.finished || position == 0 ? nil : book.chapters.last { $0.startMs <= position }
                        AudiobookChapters(chapters: book.chapters, current: chapter?.startMs) { position in
                            library.playBook(book.id, position: position, session: session)
                        }
                        .disabled(book.drm || library.isPreparingPlayback)
                    }
                }
                .navigationTitle(book.title)
                .sheet(isPresented: $showsMatch, onDismiss: { library.resetBookMatch() }) {
                    AudiobookMatchSheet(library: library, book: book)
                }
            } else if let group = library.bookGroup {
                groupView(group)
            } else if let error = library.detailError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                ProgressView("Loading audiobooks…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bookHeader(_ book: AudiobookDetail) -> some View {
        HStack(alignment: .top, spacing: 20) {
            LibraryArtwork(path: book.posterFull, symbol: "headphones", width: 136, height: 176, contentMode: .fit)
            VStack(alignment: .leading, spacing: 9) {
                Text(book.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                ForEach(book.authors) { person in
                    Button(person.name) { showGroup(person.id, false) }
                        .buttonStyle(.link)
                }
                ForEach(book.narrators) { person in
                    Button("Read by \(person.name)") { showGroup(person.id, false) }
                        .buttonStyle(.link)
                }
                if book.seriesId > 0 {
                    Button { showGroup(book.seriesId, true) } label: {
                        if let position = book.seriesPosition {
                            Text("\(book.series), Book \(position.formatted())")
                        } else {
                            Text(book.series)
                        }
                    }
                    .buttonStyle(.link)
                }
                HStack {
                    MusicDuration(milliseconds: book.durationMs)
                    if let year = book.year { Text(verbatim: String(year)) }
                    if !book.publisher.isEmpty { Text(book.publisher) }
                    if !book.language.isEmpty { Text(book.language) }
                }
                .foregroundStyle(.secondary)
                if book.drm {
                    Label("This audiobook is copy-protected.", systemImage: "lock")
                        .foregroundStyle(.secondary)
                }
                if book.positionMs > 0 && !book.finished && book.durationMs > 0 {
                    ProgressView(value: min(Double(book.positionMs) / Double(book.durationMs), 1))
                        .frame(maxWidth: 260)
                        .accessibilityLabel("Listening progress")
                }
                HStack {
                    Button {
                        library.playBook(book.id, session: session)
                    } label: {
                        Label(book.positionMs > 0 && !book.finished ? "Resume Listening" : "Play Audiobook", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(book.drm || library.isPreparingPlayback)
                    Menu {
                        if book.positionMs > 0 && !book.finished && !book.drm {
                            Button("Start Over") { library.playBook(book.id, position: 0, session: session) }
                                .disabled(library.isPreparingPlayback)
                        }
                        Button(book.finished ? "Mark as Unfinished" : "Mark as Finished") {
                            library.markBookFinished(book, session: session)
                        }
                        Button("Search Open Library…") { showsMatch = true }
                        SaveAsButton(library: library, file: nil, itemID: book.id,
                                     groupPickerTitle: String(localized: "Copy Audiobook Files Into"))
                    } label: { Label("More Actions", systemImage: "ellipsis.circle") }
                    .fixedSize()
                }
                OfflineGroupControl(library: library, itemID: book.id, title: book.title, kind: .audiobook)
            }
        }
    }

    private func groupView(_ group: AudiobookGroup) -> some View {
        GalleryPage {
            HStack(spacing: 17) {
                if let image = group.image, !image.isEmpty {
                    LibraryArtwork(path: image, symbol: "person.crop.circle", width: 96, height: 96)
                }
                Text(group.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            }
            if let biography = group.biography, !biography.isEmpty {
                Text(biography)
                    .frame(maxWidth: GalleryWidth.prose, alignment: .leading)
                    .textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 10) {
                GalleryHeading(title: "Books")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 205), spacing: 14, alignment: .top)],
                          alignment: .leading, spacing: 16) {
                    ForEach(Array(group.books.enumerated()), id: \.element.id) { index, book in
                        Button { showBook(book.id) } label: {
                            GalleryTile(title: book.title, subtitle: "", artwork: book.poster,
                                        symbol: "headphones", shape: .portrait,
                                        completed: book.finished ? "Finished" : nil)
                        }
                        .buttonStyle(.plain)
                        .galleryScrollItem(book.id, index: index)
                    }
                }
            }
        }
        .navigationTitle(group.title)

    }
}

private struct AudiobookMatchSheet: View {
    @ObservedObject var library: MediaLibrary
    let book: AudiobookDetail
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var author = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Search Open Library").font(.title2.bold())
            HStack {
                TextField("Title", text: $title)
                TextField("Author", text: $author)
                Button("Search") { library.searchBook(book.id, title: title, author: author) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(library.bookMatchRequest != nil)
            }
            if let error = library.bookMatchError {
                Text(error).foregroundStyle(.secondary)
            }
            if library.bookMatchRequest != nil {
                ProgressView()
            } else if let results = library.bookMatchResults, results.isEmpty {
                Text("No matching books found.").foregroundStyle(.secondary)
            }
            List(library.bookMatchResults ?? book.candidates) { candidate in
                Button {
                    library.matchBook(book.id, work: candidate.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(candidate.title).font(.headline)
                            if !candidate.authors.isEmpty { Text(candidate.authors).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if let year = candidate.year { Text(verbatim: String(year)) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(library.bookMatchRequest != nil)
            }
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .frame(width: 520, height: 420)
        .onAppear {
            title = book.title
            author = book.authors.first?.name ?? ""
        }
        .onChange(of: library.bookMatchCompleted) { completed in
            if completed { dismiss() }
        }
    }
}

private struct AudiobookChapters: View {
    let chapters: [AudiobookChapter]
    let current: UInt64?
    let seek: (UInt64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GalleryHeading(title: "Chapters")
            ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                Divider()
                Button {
                    seek(chapter.startMs)
                } label: {
                    HStack {
                        Text((index + 1).formatted()).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 25, alignment: .trailing)
                        if current == chapter.startMs {
                            Image(systemName: "speaker.wave.2.fill").accessibilityLabel("Current chapter")
                        }
                        Text(chapter.title.isEmpty ? "Chapter \(index + 1)" : chapter.title)
                        Spacer()
                        MusicDuration(milliseconds: chapter.durationMs)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct AudiobookPlayer: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let book: AudiobookTicket
    @State private var sliderPosition: Double?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 20) {
                    LibraryArtwork(path: book.poster, symbol: "headphones", width: 112, height: 136, contentMode: .fit)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        if !book.authors.isEmpty { Text(book.authors).foregroundStyle(.secondary) }
                    }
                }
                if let failure = session.playbackFailure {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                } else if session.positionMs == nil {
                    ProgressView("Opening audiobook…")
                } else {
                    TimelineView(.periodic(from: .now, by: 0.3)) { _ in
                        controls(position: library.bookPosition(session: session))
                    }
                }
                if session.mkv == nil, case .ready = session.native.state {
                    NativeAirPlayPicker(player: session.native.player)
                        .frame(width: 30, height: 24)
                }
                Divider()
                TimelineView(.periodic(from: .now, by: 0.7)) { _ in
                    let position = library.bookPosition(session: session)
                    let chapter = book.chapters.last { $0.startMs <= position }
                    AudiobookChapters(chapters: book.chapters, current: chapter?.startMs) {
                        library.seekBook(to: $0, session: session)
                    }
                    .disabled(session.positionMs == nil)
                }
            }
            .frame(maxWidth: 740, alignment: .leading)
            .padding(26)
        }
        .overlay(alignment: .bottomTrailing) {
            if let mkv = session.mkv {
                // libmpv starts its audio stream when the native rendering view is created.
                MKVVideo(playback: mkv).id(mkv.id)
                    .frame(width: 1, height: 1)
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func controls(position: UInt64) -> some View {
        VStack(spacing: 10) {
            if book.durationMs > 0 {
                Slider(value: Binding(
                    get: { sliderPosition ?? Double(min(book.durationMs, position)) },
                    set: { sliderPosition = $0 }
                ), in: 0...Double(book.durationMs), onEditingChanged: { editing in
                    if editing {
                        sliderPosition = Double(position)
                    } else if let value = sliderPosition {
                        library.seekBook(to: UInt64(value), session: session)
                        sliderPosition = nil
                    }
                })
                .accessibilityLabel("Audiobook position")
            }
            HStack {
                MusicDuration(milliseconds: Int64(sliderPosition ?? Double(position)))
                Spacer()
                MusicDuration(milliseconds: Int64(book.durationMs))
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            HStack(spacing: 15) {
                let back = library.audiobookPreferences.skipBack
                let forward = library.audiobookPreferences.skipForward
                Button {
                    library.skipBook(seconds: -Int64(back), session: session)
                } label: {
                    Label("\(back) s", systemImage: "gobackward")
                }
                .accessibilityLabel("Back \(back) seconds")
                Button {
                    library.toggleBookPlayback(session: session)
                } label: {
                    Label(session.isPlaying ? "Pause" : "Play", systemImage: session.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                Button {
                    library.skipBook(seconds: Int64(forward), session: session)
                } label: {
                    Label("\(forward) s", systemImage: "goforward")
                }
                .accessibilityLabel("Forward \(forward) seconds")
                Menu {
                    Picker("Speed", selection: Binding(
                        get: { session.playbackSpeed },
                        set: { session.changePlaybackSpeed($0) }
                    )) {
                        ForEach((5...30).map { Double($0) / 10 }.filter(session.playbackSpeedRange.contains), id: \.self) {
                            Text(PlaybackSpeed.title($0)).tag($0)
                        }
                    }
                    Divider()
                    Button("Use Default Speed") { library.useDefaultBookSpeed(session: session) }
                } label: {
                    Label(PlaybackSpeed.title(session.playbackSpeed), systemImage: "speedometer")
                }
                .disabled(!session.canChangePlaybackSpeed)
                sleepMenu(position: position)
            }
        }
        .disabled(session.positionMs == nil)
    }

    private func sleepMenu(position: UInt64) -> some View {
        Menu {
            Button("Off") { library.setBookSleep(nil, session: session) }
            ForEach([5, 15, 30, 60], id: \.self) { minutes in
                Button("\(minutes) minutes") {
                    library.setBookSleep(.time(.now.addingTimeInterval(Double(minutes * 60))), session: session)
                }
            }
            if let chapter = book.chapters.last(where: { $0.startMs <= position && position < $0.endMs }) {
                Button("End of Chapter") { library.setBookSleep(.chapter(chapter.endMs), session: session) }
            }
        } label: {
            Label(library.bookSleep == nil ? "Sleep Timer" : "Sleep Timer On", systemImage: "moon")
        }
    }
}
