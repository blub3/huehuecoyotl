import SwiftUI

let galleryPageInset: CGFloat = 22

enum GalleryWidth {
    static let detail: CGFloat = 1050
    static let prose: CGFloat = 620
}

struct GalleryPage<Content: View>: View {
    var maxWidth: CGFloat = .infinity
    var loadNextBatch: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.libraryScrollPosition) private var scrollPosition

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24, content: content)
                    .frame(maxWidth: maxWidth, alignment: .leading)
                    .padding(galleryPageInset)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .background {
                        LibraryScrollRestoration(position: scrollPosition, revealGalleryItem: { id in
                            proxy.scrollTo(id.item, anchor: .top)
                        }, loadNextBatch: loadNextBatch)
                    }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

extension View {
    func galleryScrollItem(_ item: Int64, index: Int, section: String = "") -> some View {
        let id = GalleryScrollItemID(item: item, section: section)
        return background { GalleryScrollMarker(id: id, index: index).allowsHitTesting(false) }
    }
}

struct LibraryBatchFooter: View {
    let loading: Bool
    let error: String?
    let retry: () -> Void
    @State private var showsProgress = false

    var body: some View {
        Group {
            if let error {
                HStack(spacing: 9) {
                    Text("Couldn’t load more items.")
                        .foregroundStyle(.secondary)
                        .help(error)
                    Button("Retry", action: retry)
                        .accessibilityIdentifier("library-batch-retry")
                }
                .frame(maxWidth: .infinity)
            } else if loading {
                VStack {
                    if showsProgress {
                        ProgressView("Loading more…").controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
                .task {
                    showsProgress = false
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    if !Task.isCancelled { showsProgress = true }
                }
            }
        }
        .onChange(of: loading) { if !$0 { showsProgress = false } }
    }
}

struct GalleryHero<Content: View>: View {
    let title: String
    let artwork: String
    let symbol: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 38, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            content()
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 245, alignment: .bottomLeading)
        .background {
            GeometryReader { geometry in
                ZStack {
                    LinearGradient(colors: [Color(red: 0.06, green: 0.10, blue: 0.18),
                                            Color(red: 0.17, green: 0.28, blue: 0.43)],
                                   startPoint: .bottomLeading, endPoint: .topTrailing)
                    if !artwork.isEmpty {
                        LibraryArtwork(path: artwork, symbol: symbol, width: geometry.size.width,
                                       height: geometry.size.height, showsPlaceholder: false)
                        LinearGradient(stops: [.init(color: Color.black.opacity(0.9), location: 0),
                                               .init(color: Color.black.opacity(0.68), location: 0.52),
                                               .init(color: Color.black.opacity(0.15), location: 1)],
                                       startPoint: .bottomLeading, endPoint: .topTrailing)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .frame(maxWidth: GalleryWidth.detail, alignment: .leading)
    }
}

struct GalleryHeading: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
    }
}

struct GalleryShelf<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            GalleryHeading(title: title)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14, content: content)
                    .padding(3)
            }
            .scrollIndicators(.automatic)
        }
    }
}

struct GalleryTile: View {
    enum Shape {
        case poster, landscape, square, portrait

        var ratio: CGFloat {
            switch self {
            case .poster: 2 / 3
            case .landscape: 16 / 9
            case .square: 1
            case .portrait: 4 / 5
            }
        }
    }

    let title: String
    let subtitle: String
    let artwork: String
    let symbol: String
    var shape: Shape = .landscape
    var progress: Double = 0
    var saved = false
    var completed: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geometry in
                LibraryArtwork(path: artwork, symbol: symbol, width: geometry.size.width,
                               height: geometry.size.height)
            }
            .aspectRatio(shape.ratio, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) {
                if saved {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.65), in: Circle())
                        .padding(5)
                        .accessibilityLabel("Saved Offline")
                }
            }
            Text(title).font(.headline).lineLimit(1).help(title)
            if !subtitle.isEmpty {
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).help(subtitle)
            }
            if let completed {
                Label(completed, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.secondary)
            } else if progress > 0 {
                ProgressView(value: min(progress, 1)).accessibilityLabel("Playback progress")
            }
        }
        .padding(3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct GalleryFormatChoice: Identifiable {
    let id: Int64
    let title: String
    let details: String
    let size: Int64
    let available: Bool
}

struct GalleryFormatSheet: View {
    @Environment(\.dismiss) private var dismiss
    let heading: LocalizedStringKey
    let title: String
    let choices: [GalleryFormatChoice]
    let selected: Int64?
    let select: (Int64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GalleryHeading(title: heading)
            Text(title).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 7) {
                    ForEach(choices) { choice in
                        Button {
                            select(choice.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected == choice.id ? "checkmark.circle.fill" : "opticaldisc")
                                    .foregroundStyle(selected == choice.id ? Color.accentColor : .secondary)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(choice.title).font(.headline)
                                    if !choice.details.isEmpty {
                                        Text(choice.details).font(.callout).foregroundStyle(.secondary)
                                    }
                                    if !choice.available { Text("Unavailable").font(.callout).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                if choice.size > 0 {
                                    Text(ByteCountFormatter.string(fromByteCount: choice.size, countStyle: .file))
                                        .monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            .padding(10)
                            .background(selected == choice.id ? Color.accentColor.opacity(0.14)
                                        : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected == choice.id ? .isSelected : [])
                        .accessibilityIdentifier("gallery-format-\(choice.id)")
                    }
                }
                .padding(3)
            }
            .frame(height: min(320, CGFloat(choices.count) * 76 + 8))
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 430, idealWidth: 520)
    }
}

extension LibraryItem {
    var gallerySymbol: String {
        switch kind {
        case .album, .track: "music.note"
        case .artist, .person: "person.crop.circle"
        case .show, .season, .episode: "tv"
        case .audiobook: "headphones"
        case .bookSeries: "books.vertical"
        default: "film"
        }
    }

    var galleryShape: GalleryTile.Shape {
        switch kind {
        case .album, .artist, .track, .person: .square
        case .audiobook, .bookSeries: .portrait
        case .episode: .landscape
        default: .poster
        }
    }

    var gallerySubtitle: String {
        let credit = artist.isEmpty ? subtitle : artist
        let detail = kind == .artist ? String(localized: "\(albums) albums") : year.map(String.init)
        return [credit, detail ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
