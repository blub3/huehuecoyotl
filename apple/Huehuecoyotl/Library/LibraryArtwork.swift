import ImageIO
import SwiftUI

struct LibraryArtwork: View {
    let path: String
    let symbol: String
    let width: CGFloat
    let height: CGFloat
    var contentMode: ContentMode = .fill
    var showsPlaceholder = true

    @State private var artwork: Artwork?

    private struct Artwork {
        let path: String
        let image: CGImage
    }

    var body: some View {
        ZStack {
            if showsPlaceholder { Rectangle().fill(.quaternary) }
            if let artwork, artwork.path == path {
                Image(decorative: artwork.image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if showsPlaceholder {
                Image(systemName: symbol)
                    .font(.system(size: max(14, min(width, height) / 4)))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: path) {
            artwork = nil
            guard !path.isEmpty else { return }
            let image = await Self.thumbnail(path: path, maxPixelSize: Int(max(width, height) * 2))
            guard !Task.isCancelled, let image else { return }
            artwork = Artwork(path: path, image: image)
        }
    }

    static func thumbnail(path: String, maxPixelSize: Int) async -> CGImage? {
        await Task<CGImage?, Never>.detached(priority: .utility) {
            let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, readOptions) else {
                return nil
            }
            let thumbnailOptions = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
        }.value
    }
}

/// Sizes the thumbnail within the height the transport already needs.
struct PlaybackBarArtworkSpace {
    let width: CGFloat
    let controlsHeight: CGFloat
    let compactSide: CGFloat
    let verticalInset: CGFloat

    func frame(aspectRatio: CGFloat) -> CGSize {
        guard controlsHeight > compactSide + 1 else {
            return CGSize(width: compactSide, height: compactSide)
        }
        let barHeight = controlsHeight + 2 * verticalInset
        let availableHeight = min(90, controlsHeight, (barHeight * 0.83).rounded())
        let availableWidth = min(160, max(compactSide, (width * 0.18).rounded(.down)))
        let height = min(availableHeight, availableWidth / aspectRatio)
        return CGSize(width: height * aspectRatio, height: height)
    }
}

struct PlaybackBarArtwork: View {
    let path: String
    let symbol: String
    let placeholderAspect: CGFloat
    let space: PlaybackBarArtworkSpace

    @State private var thumbnail: Thumbnail?

    private struct Thumbnail {
        let path: String
        let image: CGImage
    }

    var body: some View {
        let image = thumbnail.flatMap { $0.path == path ? $0.image : nil }
        let aspect = image.map { CGFloat($0.width) / CGFloat($0.height) } ?? placeholderAspect
        let slot = space.frame(aspectRatio: aspect)
        let height = min(slot.height, slot.width / aspect)
        let width = height * aspect
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(.quaternary)
                    .overlay {
                        Image(systemName: symbol)
                            .font(.system(size: max(12, min(width, height) / 4)))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .frame(width: slot.width, height: slot.height)
        .accessibilityHidden(true)
        .task(id: path) {
            thumbnail = nil
            guard !path.isEmpty, let image = await LibraryArtwork.thumbnail(path: path, maxPixelSize: 320),
                  !Task.isCancelled else { return }
            thumbnail = Thumbnail(path: path, image: image)
        }
    }
}

struct PlaybackArtworkBar<Leading: View, Transport: View, Trailing: View>: View {
    let compactSide: CGFloat
    let verticalInset: CGFloat
    var insertsSpacer = false
    @ViewBuilder let leading: (PlaybackBarArtworkSpace) -> Leading
    @ViewBuilder let transport: () -> Transport
    @ViewBuilder let trailing: () -> Trailing

    @State private var width: CGFloat = 0
    @State private var transportHeight: CGFloat = 0
    @State private var trailingHeight: CGFloat = 0

    var body: some View {
        HStack(spacing: 12) {
            leading(PlaybackBarArtworkSpace(width: width, controlsHeight: max(transportHeight, trailingHeight),
                                            compactSide: compactSide, verticalInset: verticalInset))
            if insertsSpacer { Spacer(minLength: 3) }
            transport()
                .fixedSize(horizontal: false, vertical: true)
                .reportPlaybackBarSize { transportHeight = $0.height.rounded(.down) }
            trailing()
                .fixedSize(horizontal: false, vertical: true)
                .reportPlaybackBarSize { trailingHeight = $0.height.rounded(.down) }
        }
        .reportPlaybackBarSize { width = $0.width.rounded(.down) }
        .padding(.horizontal, 15)
        .padding(.vertical, verticalInset)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

private extension View {
    func reportPlaybackBarSize(_ update: @escaping (CGSize) -> Void) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { update(geometry.size) }
                    .onChange(of: geometry.size, perform: update)
            }
        }
    }
}
