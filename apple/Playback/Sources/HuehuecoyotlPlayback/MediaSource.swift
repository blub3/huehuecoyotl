import Foundation

public struct MediaSource: Equatable, Sendable {
    public let url: URL
    private let catalogTitle: String?

    public var title: String {
        if let catalogTitle { return catalogTitle }
        if url.isFileURL {
            return url.lastPathComponent
        }
        return url.host ?? ""
    }

    private init(url: URL, catalogTitle: String? = nil) {
        self.url = url
        self.catalogTitle = catalogTitle
    }

    public init?(fileURL: URL, title: String? = nil) {
        guard fileURL.isFileURL, !fileURL.hasDirectoryPath else { return nil }
        self.init(url: fileURL, catalogTitle: title?.isEmpty == false ? title : nil)
    }

    /// An internal stream issued by the library catalog.
    public init?(catalogStream: String, title: String) {
        guard let url = URL(string: catalogStream), url.scheme == "coyotl",
              let host = url.host, Int64(host) != nil, url.user == nil,
              url.password == nil, url.port == nil,
              !url.path.isEmpty, !url.hasDirectoryPath else { return nil }
        self.init(url: url, catalogTitle: title.isEmpty ? url.lastPathComponent : title)
    }

    public init?(httpsAddress: String) {
        let address = httpsAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: address),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true,
              let url = components.url else { return nil }
        self.init(url: url)
    }
}
