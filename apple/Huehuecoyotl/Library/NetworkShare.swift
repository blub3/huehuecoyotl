import Foundation

enum NetworkProtocol: String, Encodable, CaseIterable {
    case smb, nfs, webdav, sftp, ftp, s3

    var title: String {
        switch self {
        case .smb: return "SMB"
        case .nfs: return "NFS"
        case .webdav: return "WebDAV"
        case .sftp: return "SFTP"
        case .ftp: return "FTP / FTPS"
        case .s3: return "S3"
        }
    }

    var supportsTLS: Bool { self == .webdav || self == .ftp || self == .s3 }

    func defaultPort(tls: Bool) -> Int {
        switch self {
        case .smb: return 445
        case .nfs: return 2049
        case .webdav, .s3: return tls ? 443 : 80
        case .sftp: return 22
        case .ftp: return 21
        }
    }

    var location: String {
        switch self {
        case .smb: return String(localized: "Share")
        case .nfs: return String(localized: "Export Path")
        case .s3: return String(localized: "Bucket")
        default: return String(localized: "Base Path")
        }
    }
}

struct NetworkSpec: Encodable {
    var `protocol`: NetworkProtocol = .smb
    var host = ""
    var port: Int?
    var share = ""
    var user = ""
    var tls = false
    var implicitTLS = false
    var hostKey: String?
    var region: String?
    var pathStyle = false
    var path: String?
}

struct NetworkEntry: Decodable, Identifiable {
    let name: String
    let path: String
    let isDir: Bool
    let isVideo: Bool
    let size: UInt64
    var id: String { path }
}

struct NetworkFolder {
    let path: String
    let parent: String
    let entries: [NetworkEntry]
}
