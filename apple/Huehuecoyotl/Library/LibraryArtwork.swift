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

    private static func thumbnail(path: String, maxPixelSize: Int) async -> CGImage? {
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
