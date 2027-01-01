import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ArtistArtworkError: LocalizedError {
    case unavailable
    case message(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Artwork is unavailable.")
        case .message(let text): text
        }
    }
}

enum ArtistArtworkKind: String, CaseIterable, Decodable, Identifiable {
    case background, portrait, promotional, banner, cover, back, disc, logo

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .background: "Artist Background"
        case .portrait: "Artist Portrait"
        case .promotional: "Artist Photography"
        case .banner: "Artist Banner"
        case .cover: "Album Cover"
        case .back: "Album Back Cover"
        case .disc: "Disc Artwork"
        case .logo: "Artist Logo"
        }
    }

    var canBeBackground: Bool {
        switch self {
        case .background, .portrait, .promotional, .cover: true
        default: false
        }
    }
}

struct ArtistMetadataCredit: Decodable, Equatable {
    let source: URL
    let author: String
    let license: String
    let licenseUrl: URL
    let changes: String?
}

struct ArtistPortraitCredit: View {
    let credit: ArtistMetadataCredit

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Link("Photo by \(credit.author)", destination: credit.source)
            HStack(spacing: 5) {
                Link(credit.license, destination: credit.licenseUrl)
                Text("· Cropped for display").foregroundStyle(.secondary)
            }
            if let changes = credit.changes {
                Text(LocalizedStringKey(changes)).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }
}

struct ArtistArtworkPicture: Decodable, Identifiable, Equatable {
    let id: String
    let kind: ArtistArtworkKind
    let albumId: Int64?
    let album: String?
    let provider: String?
    let path: String?
    let thumbnail: String?
    let width: Int?
    let height: Int?
    let format: String?
    let byteCount: Int64?
    let original: Bool
    let exportable: Bool
    let credit: ArtistMetadataCredit?

    var canUseAsBackground: Bool { provider != "wikimedia" && kind.canBeBackground }

    var dimensions: String? {
        guard let width, let height else { return nil }
        return "\(width) × \(height)"
    }

    var aspect: Double? {
        guard let width, let height, height > 0 else { return nil }
        return Double(width) / Double(height)
    }

    var sourceLabel: String? {
        switch provider {
        case "fanarttv": "Fanart.tv"
        case "theaudiodb": "TheAudioDB"
        case "wikimedia": "Wikimedia Commons"
        case "coverartarchive": "Cover Art Archive"
        default: nil
        }
    }

    var title: String { album ?? String(localized: kind.title) }

    func export(to destination: URL) throws {
        guard let path, exportable else { throw ArtistArtworkError.unavailable }
        let source = URL(fileURLWithPath: path)
        let cache = source.deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let existingParent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        let canonical = existingParent.appendingPathComponent(destination.lastPathComponent).resolvingSymlinksInPath()
        guard !canonical.pathComponents.starts(with: cache.pathComponents) else {
            throw ArtistArtworkError.message(String(localized: "Choose a destination outside the artwork cache."))
        }
        try Data(contentsOf: source).write(to: destination, options: .atomic)
    }
}

struct ArtistArtworkChoice: Decodable, Equatable {
    enum Mode: String, CaseIterable, Decodable, Identifiable {
        case automatic, manual, off
        var id: String { rawValue }
        var title: LocalizedStringResource {
            switch self {
            case .automatic: "Automatic"
            case .manual: "Selected Image"
            case .off: "Off"
            }
        }
    }

    let mode: Mode
    let pictureId: String?
    let position: Double
}

struct ArtistArtworkCollection: Decodable, Equatable {
    let artistId: Int64
    let subject: String
    let name: String
    let biography: String
    let portrait: String
    let biographyCredit: ArtistMetadataCredit?
    let portraitCredit: ArtistMetadataCredit?
    let releaseCount: Int
    let choice: ArtistArtworkChoice
    var pictures: [ArtistArtworkPicture]

    var preferred: ArtistArtworkPicture? {
        pictures.first { $0.id == choice.pictureId && $0.path != nil }
    }

    var pageBackground: ArtistArtworkPicture? {
        if choice.mode == .off { return nil }
        if let preferred { return preferred }
        return pictures.filter {
            $0.path != nil && ($0.kind == .background || $0.kind == .promotional)
                && ($0.aspect ?? 0) >= 1.3
        }.max { ($0.width ?? 0) < ($1.width ?? 0) }
    }

    var pagePosition: Double { preferred == nil ? 0.65 : choice.position }

    func ambientPictures(includeCovers: Bool, usePreferred: Bool, shuffle: Bool) -> [ArtistArtworkPicture] {
        let eligible = pictures.filter { $0.canUseAsBackground && (includeCovers || $0.kind != .cover) }
        let landscapes = eligible.filter {
            ($0.kind == .background || $0.kind == .promotional) && ($0.aspect ?? 1.6) >= 1.3
        }.sorted {
            if ($0.path != nil) != ($1.path != nil) { return $0.path != nil }
            return ($0.width ?? 0) > ($1.width ?? 0)
        }
        let fallback = eligible.filter { $0.kind == .portrait || $0.kind == .cover }
        var ordered = landscapes
        ordered.append(contentsOf: eligible.filter {
            ($0.kind == .background || $0.kind == .promotional) && !landscapes.contains($0)
        })
        ordered.append(contentsOf: fallback)
        var paths = Set<String>()
        ordered = ordered.filter { picture in
            guard let path = picture.path else { return true }
            return paths.insert(path).inserted
        }
        if shuffle, let first = ordered.first {
            ordered = [first] + ordered.dropFirst().shuffled()
        }
        if usePreferred, let preferred, eligible.contains(preferred) {
            ordered.removeAll { $0.id == preferred.id || ($0.path != nil && $0.path == preferred.path) }
            ordered.insert(preferred, at: 0)
        }
        return ordered
    }
}

struct ArtistArtworkReply: Decodable {
    let collection: ArtistArtworkCollection?
    let picture: ArtistArtworkPicture?
}

struct ArtistGalleryPage<Content: View>: View {
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { viewport in
            GalleryPage { content(viewport.size.width) }
        }
    }
}

struct ArtistPageArtwork: ViewModifier {
    let picture: ArtistArtworkPicture?
    let position: Double
    let viewportWidth: CGFloat
    @State private var decoded: CGImage?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection

    private var background: Color { Color(nsColor: .windowBackgroundColor) }

    func body(content: Content) -> some View {
        content.background {
            if let picture, let path = picture.path {
                GeometryReader { geo in
                    let size = CGSize(width: viewportWidth, height: geo.size.height + galleryPageInset)
                    Color.clear
                        .overlay(alignment: .topLeading) {
                            if let decoded {
                                let ratio = CGFloat(decoded.width) / CGFloat(decoded.height)
                                let width = max(size.width, ratio * size.height)
                                let height = width / ratio
                                Image(decorative: decoded, scale: 1)
                                    .resizable()
                                    .frame(width: width, height: height)
                                    .offset(x: (size.width - width) * position)
                            }
                        }
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .overlay {
                            LinearGradient(stops: [
                                .init(color: background, location: 0),
                                .init(color: background.opacity(colorScheme == .dark ? 0.94 : 0.98), location: 0.36),
                                .init(color: background.opacity(colorScheme == .dark ? 0.34 : 0.49), location: 0.70),
                                .init(color: background.opacity(0.10), location: 1),
                            ], startPoint: .leading, endPoint: .trailing)
                        }
                        .overlay {
                            LinearGradient(stops: [
                                .init(color: background.opacity(0), location: 0.25),
                                .init(color: background.opacity(0.60), location: 0.72),
                                .init(color: background, location: 1),
                            ], startPoint: .top, endPoint: .bottom)
                        }
                        .offset(x: layoutDirection == .leftToRight ? -galleryPageInset : galleryPageInset,
                                y: -galleryPageInset)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .task(id: path) {
                    decoded = nil
                    let image = await LibraryArtwork.thumbnail(path: path, maxPixelSize: 1920)
                    if !Task.isCancelled { decoded = image }
                }
            }
        }
    }
}

struct ArtistArtworkWindow: View {
    @ObservedObject var library: MediaLibrary
    let session: MacPlaybackSession
    let artistID: Int64
    @State private var category: ArtistArtworkKind?
    @State private var selectedID: String?
    @State private var page: Page = .gallery
    @State private var position = 0.65
    @State private var resolved: ArtistArtworkPicture?
    @State private var isLoadingPreview = false
    @State private var isWorking = false
    @State private var error: String?
    @State private var notice: String?

    private enum Page { case gallery, image, artist }

    private struct CollectionRequest: Equatable {
        let artistID: Int64
        let revision: UInt64
    }

    private var collection: ArtistArtworkCollection? { library.artistArtwork[artistID] }
    private var selected: ArtistArtworkPicture? {
        if let resolved, resolved.id == selectedID { return resolved }
        return collection?.pictures.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let collection {
                switch page {
                case .gallery: gallery(collection)
                case .image: imagePreview(collection)
                case .artist: artistPreview(collection)
                }
            } else if error == nil {
                ProgressView("Loading artwork…").frame(maxHeight: .infinity)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).padding(10)
            } else if let notice {
                Text(notice).foregroundStyle(.secondary).padding(10)
            }
        }
        .frame(minWidth: 480, minHeight: 365)
        .navigationTitle(collection.map { "\($0.name) · Artist Artwork" } ?? String(localized: "Artist Artwork"))
        .task(id: CollectionRequest(artistID: artistID, revision: library.artistArtworkRevision)) {
            library.start(session: session)
            await load()
        }
        .task(id: PreviewRequest(page: page, picture: selectedID)) {
            if page != .gallery { await loadPreview() }
        }
        .onChange(of: category) { _ in
            if !visiblePictures.contains(where: { $0.id == selectedID }) { choosePicture(visiblePictures.first) }
        }
        .onChange(of: collection?.subject) { _ in
            category = nil
            closePreview()
            choosePicture(visiblePictures.first)
        }
    }

    private var visiblePictures: [ArtistArtworkPicture] {
        collection?.pictures.filter { category == nil || $0.kind == category } ?? []
    }

    private func gallery(_ collection: ArtistArtworkCollection) -> some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack { galleryHeader(collection); Spacer(); galleryFilters(collection) }
                VStack(alignment: .leading, spacing: 9) { galleryHeader(collection); galleryFilters(collection) }
            }
            .padding(16)
            Divider()
            if visiblePictures.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled").font(.title2)
                    Text(category == nil ? "No artwork available" : "No artwork in this category").font(.headline)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 146, maximum: 224), spacing: 12, alignment: .top)],
                              alignment: .leading, spacing: 16) {
                        ForEach(visiblePictures) { picture in
                            artworkCell(picture, collection: collection)
                        }
                    }
                    .padding(16)
                }
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack { previewButtons; Spacer(); backgroundButtons(collection) }
                VStack(alignment: .leading) { previewButtons; backgroundButtons(collection) }
            }
            .padding(12)
        }
    }

    private func galleryHeader(_ collection: ArtistArtworkCollection) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(collection.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("\(collection.pictures.count) images").foregroundStyle(.secondary)
        }
    }

    private func galleryFilters(_ collection: ArtistArtworkCollection) -> some View {
        HStack(spacing: 10) {
            Picker("Category", selection: $category) {
                Text("All Artwork").tag(Optional<ArtistArtworkKind>.none)
                ForEach(ArtistArtworkKind.allCases.filter { kind in collection.pictures.contains { $0.kind == kind } }) { kind in
                    Text(kind.title).tag(Optional(kind))
                }
            }
            Picker("Artist Background", selection: Binding(
                get: { library.artistArtwork[artistID]?.choice.mode ?? .automatic },
                set: { mode in
                    if mode == .manual { changeBackground(mode, picture: selected) }
                    else { changeBackground(mode, picture: nil) }
                })) {
                    Text("Automatic").tag(ArtistArtworkChoice.Mode.automatic)
                    if collection.choice.mode == .manual {
                        Text("Selected Image").tag(ArtistArtworkChoice.Mode.manual)
                    }
                    Text("Off").tag(ArtistArtworkChoice.Mode.off)
                }
                .disabled(isWorking)
            Button { startOperation { await load(refresh: true) } } label: {
                Label("Refresh Artwork", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
            }
            .help("Refresh artwork from configured providers")
            .disabled(isWorking)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func artworkCell(_ picture: ArtistArtworkPicture, collection: ArtistArtworkCollection) -> some View {
        Button {
            choosePicture(picture)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                GeometryReader { geometry in
                    LibraryArtwork(path: picture.thumbnail ?? picture.path ?? "",
                                   symbol: picture.path == nil ? "icloud.and.arrow.down" : "photo",
                                   width: geometry.size.width, height: geometry.size.height, contentMode: .fit)
                }
                .aspectRatio(1.5, contentMode: .fit)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .bottomLeading) {
                    if collection.pageBackground?.id == picture.id {
                        Label("Artist Background", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.medium)).padding(4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                            .padding(4)
                    }
                }
                Text(picture.title).font(.headline).lineLimit(1)
                if picture.album != nil {
                    Text(picture.kind.title).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selectedID == picture.id ? Color.accentColor.opacity(0.13) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(selectedID == picture.id ? Color.accentColor : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedID == picture.id ? .isSelected : [])
        .task(id: picture.id) {
            if picture.path == nil {
                _ = try? await library.prepareArtistPicture(picture, in: collection)
            }
        }
        .contextMenu {
            Button("Open Preview") { choosePicture(picture); page = .image }
            Button("Save Image As…") { choosePicture(picture); savePicture() }.disabled(!picture.exportable)
        }
    }

    private var previewButtons: some View {
        HStack {
            Button("Open Preview") { page = .image }.disabled(selected == nil)
            saveButton
        }
    }

    private var saveButton: some View {
        let restriction = selected.flatMap { picture -> String? in
            guard !picture.exportable else { return nil }
            if picture.provider == "wikimedia" {
                return String(localized: "Export with attribution is unavailable in this version.")
            }
            if let source = picture.sourceLabel {
                return String(localized: "\(source) hasn’t confirmed export rights for this image.")
            }
            return String(localized: "Export rights haven’t been confirmed for this image.")
        }
        return HStack(spacing: 8) {
            if let restriction {
                Text(restriction)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Save Image As…", action: savePicture)
                .fixedSize()
                .disabled(isWorking || selected?.exportable != true)
                .help(restriction ?? String(localized: "Save the available image without applying the page’s effects"))
        }
    }

    private func backgroundButtons(_ collection: ArtistArtworkCollection) -> some View {
        HStack {
            if page != .artist {
                Button("Preview on Artist Page") {
                    position = collection.choice.pictureId == selectedID ? collection.choice.position : 0.65
                    page = .artist
                }
                .disabled(selected?.canUseAsBackground != true)
            }
            Button("Set as Artist Background") {
                if page != .artist { position = collection.choice.pictureId == selectedID ? collection.choice.position : 0.65 }
                changeBackground(.manual, picture: selected)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isWorking || selected?.canUseAsBackground != true)
        }
    }

    private func imagePreview(_ collection: ArtistArtworkCollection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { closePreview() } label: { Label("Artwork Gallery", systemImage: "chevron.left") }
                .buttonStyle(.link)
            if let picture = selected {
                GeometryReader { geometry in
                    LibraryArtwork(path: picture.path ?? "", symbol: "photo",
                                   width: geometry.size.width, height: geometry.size.height, contentMode: .fit)
                }
                .frame(minHeight: 175)
                .overlay { if isLoadingPreview { ProgressView() } }
                HStack { Text(picture.title).font(.headline); Spacer(); saveButton }
                if let credit = picture.credit {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                        GridRow { Text("Source"); Link("Wikimedia Commons", destination: credit.source) }
                        GridRow { Text("Photo"); Text(credit.author) }
                        GridRow { Text("License"); Link(credit.license, destination: credit.licenseUrl) }
                        if let changes = credit.changes {
                            GridRow { Text("Changes"); Text(LocalizedStringKey(changes)) }
                        }
                    }
                    .font(.callout)
                }
                DisclosureGroup("Image Information") {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                        GridRow { Text("Category"); Text(picture.kind.title) }
                        if let dimensions = picture.dimensions {
                            GridRow { Text("Resolution"); Text(dimensions) }
                        }
                        if let aspect = picture.aspect {
                            GridRow { Text("Aspect Ratio"); Text(aspect.formatted(.number.precision(.fractionLength(2)))) }
                        }
                        if let format = picture.format {
                            GridRow { Text("Format"); Text(format.uppercased()) }
                        }
                        if let bytes = picture.byteCount {
                            GridRow { Text("Size"); Text(bytes, format: .byteCount(style: .file)) }
                        }
                        if let source = picture.sourceLabel {
                            GridRow { Text("Source"); Text(source) }
                        }
                        GridRow {
                            Text("Availability")
                            Text(picture.path == nil ? "Online" : (picture.original ? "Original cached" : "Cached copy"))
                        }
                        if collection.pageBackground?.id == picture.id {
                            GridRow { Text("Artist Background"); Text("Selected") }
                        }
                    }
                    .font(.callout)
                    .padding(.vertical, 6)
                }
                backgroundButtons(collection)
            }
        }
        .padding(16)
    }

    private func artistPreview(_ collection: ArtistArtworkCollection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { closePreview() } label: { Label("Artwork Gallery", systemImage: "chevron.left") }
                    .buttonStyle(.link)
                Spacer()
                Slider(value: $position, in: 0...1) { Text("Horizontal Position") }
                    .frame(maxWidth: 190)
            }
            .padding(14)
            Divider()
            ArtistGalleryPage { viewportWidth in
                VStack(alignment: .leading, spacing: 24) {
                    HStack(spacing: 19) {
                        LibraryArtwork(path: collection.portrait, symbol: "person.crop.circle", width: 132, height: 132)
                            .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 9) {
                            Text(collection.name).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                            Text("\(collection.releaseCount) releases").foregroundStyle(.secondary)
                            Button { } label: { Label("Play Artist", systemImage: "play.fill") }
                                .buttonStyle(.borderedProminent).disabled(true)
                            if let credit = collection.portraitCredit {
                                ArtistPortraitCredit(credit: credit)
                            }
                        }
                    }
                    ArtistBiographyView(biography: collection.biography, credit: collection.biographyCredit)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(ArtistPageArtwork(picture: selected, position: position, viewportWidth: viewportWidth))
                GalleryHeading(title: "Discography")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 125, maximum: 205), spacing: 14, alignment: .top)],
                          alignment: .leading, spacing: 16) {
                    ForEach(collection.pictures.filter { $0.kind == .cover && $0.path != nil }.prefix(6)) { picture in
                        GalleryTile(title: picture.title, subtitle: "", artwork: picture.thumbnail ?? picture.path ?? "",
                                    symbol: "music.note", shape: .square)
                    }
                }
            }
            .overlay { if isLoadingPreview { ProgressView() } }
            Divider()
            backgroundButtons(collection).padding(12)
        }
    }

    private struct PreviewRequest: Equatable {
        let page: Page
        let picture: String?
    }

    private func choosePicture(_ picture: ArtistArtworkPicture?) {
        selectedID = picture?.id
        resolved = nil
        error = nil
        notice = nil
    }

    private func closePreview() {
        page = .gallery
        isLoadingPreview = false
        error = nil
    }

    private func startOperation(_ work: @escaping @MainActor () async -> Void) {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        notice = nil
        Task {
            defer { isWorking = false }
            await work()
        }
    }

    private func load(refresh: Bool = false) async {
        do {
            let updated = try await library.loadArtistArtwork(artistID, refresh: refresh)
            if !updated.pictures.contains(where: { $0.id == selectedID }) {
                choosePicture(updated.pageBackground ?? updated.pictures.first)
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadPreview() async {
        guard let selected, let collection, selected.path == nil else { return }
        isLoadingPreview = true
        defer { if !Task.isCancelled { isLoadingPreview = false } }
        do {
            let picture = try await library.prepareArtistPicture(selected, in: collection)
            guard !Task.isCancelled, picture.id == selectedID else { return }
            resolved = picture
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func changeBackground(_ mode: ArtistArtworkChoice.Mode, picture: ArtistArtworkPicture?) {
        guard let collection else { return }
        startOperation {
            do {
                try await library.setArtistBackground(mode, picture: picture, position: position, for: collection)
                if page == .artist { closePreview() }
                notice = String(localized: "Artist background updated.")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func savePicture() {
        guard let selected, selected.exportable, let collection else { return }
        startOperation {
            do {
                let picture = try await library.prepareArtistPicture(selected, in: collection)
                guard let path = picture.path, picture.exportable else { throw ArtistArtworkError.unavailable }
                let source = URL(fileURLWithPath: path)
                let panel = NSSavePanel()
                panel.title = String(localized: "Save Image As…")
                panel.allowedContentTypes = [UTType(filenameExtension: source.pathExtension) ?? .image]
                panel.canCreateDirectories = true
                panel.isExtensionHidden = false
                let base = "\(picture.album ?? collection.name) - \(String(localized: picture.kind.title))"
                    .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                panel.nameFieldStringValue = base + "." + source.pathExtension
                let quality = picture.original ? String(localized: "Original image") : String(localized: "Cached copy")
                panel.message = [quality, picture.dimensions, picture.sourceLabel].compactMap { $0 }.joined(separator: " · ")
                guard await panel.begin() == .OK, let destination = panel.url else { return }
                try await Task.detached(priority: .utility) { try picture.export(to: destination) }.value
                notice = String(localized: "Image saved.")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
