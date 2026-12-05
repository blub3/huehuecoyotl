import Foundation

public struct MediaSource: Equatable, Sendable {
    public let url: URL

    public var title: String {
        if url.isFileURL {
            return url.lastPathComponent
        }
        return url.host ?? ""
    }

    private init(url: URL) {
        self.url = url
    }

    public init?(fileURL: URL) {
        guard fileURL.isFileURL, !fileURL.hasDirectoryPath else { return nil }
        self.init(url: fileURL)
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
