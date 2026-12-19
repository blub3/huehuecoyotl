import Foundation
import Combine

struct NearbyServer: Identifiable {
    let id: String
    let name: String
    let host: String
    let port: Int
    let transport: NetworkProtocol
    let tls: Bool
}

@MainActor
final class NetworkDiscovery: NSObject, ObservableObject {
    @Published private(set) var servers: [NearbyServer] = []
    @Published private(set) var isSearching = false
    @Published private(set) var accessDenied = false

    // The local service types scanned by the Linux share picker.
    private static let types: [String: (NetworkProtocol, Bool)] = [
        "_smb._tcp.": (.smb, false),
        "_nfs._tcp.": (.nfs, false),
        "_webdav._tcp.": (.webdav, false),
        "_webdavs._tcp.": (.webdav, true),
        "_ftp._tcp.": (.ftp, false),
        "_sftp-ssh._tcp.": (.sftp, false)
    ]

    private var browsers: [NetServiceBrowser] = []
    private var services: [String: NetService] = [:]
    private var timeout: Task<Void, Never>?

    func search() {
        stop()
        servers = []
        accessDenied = false
        isSearching = true
        browsers = Self.types.keys.map { type in
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.searchForServices(ofType: type, inDomain: "local.")
            return browser
        }
        timeout = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            self?.stop()
        }
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        for browser in browsers {
            browser.delegate = nil
            browser.stop()
        }
        browsers.removeAll()
        for service in services.values {
            service.delegate = nil
            service.stop()
        }
        services.removeAll()
        isSearching = false
    }

    private struct Advertisement {
        let type: String
        let domain: String
        let name: String
        var id: String { "\(type)\n\(domain)\n\(name)" }

        init(_ service: NetService) {
            type = service.type
            domain = service.domain
            name = service.name
        }
    }
}

extension NetworkDiscovery: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser,
                                       didFind service: NetService, moreComing: Bool) {
        let browserID = ObjectIdentifier(browser)
        let advertisement = Advertisement(service)
        DispatchQueue.main.async { [weak self] in
            guard let self, browsers.contains(where: { ObjectIdentifier($0) == browserID }),
                  services[advertisement.id] == nil else { return }
            let service = NetService(domain: advertisement.domain, type: advertisement.type, name: advertisement.name)
            services[advertisement.id] = service
            service.delegate = self
            service.resolve(withTimeout: 4)
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser,
                                       didRemove service: NetService, moreComing: Bool) {
        let browserID = ObjectIdentifier(browser)
        let id = Advertisement(service).id
        DispatchQueue.main.async { [weak self] in
            guard let self, browsers.contains(where: { ObjectIdentifier($0) == browserID }) else { return }
            if let removed = services.removeValue(forKey: id) {
                removed.delegate = nil
                removed.stop()
            }
            servers.removeAll { $0.id == id }
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errors: [String: NSNumber]) {
        guard errors[NetService.errorCode]?.intValue == -65570 else { return } // kDNSServiceErr_PolicyDenied
        let browserID = ObjectIdentifier(browser)
        DispatchQueue.main.async { [weak self] in
            guard let self, browsers.contains(where: { ObjectIdentifier($0) == browserID }) else { return }
            accessDenied = true
        }
    }

    nonisolated func netServiceDidResolveAddress(_ service: NetService) {
        let advertisement = Advertisement(service)
        let serviceID = ObjectIdentifier(service)
        let port = service.port
        guard let host = service.hostName, !host.isEmpty, (1...65535).contains(port) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, services[advertisement.id].map(ObjectIdentifier.init) == serviceID,
                  let (transport, tls) = Self.types[advertisement.type] else { return }
            servers.removeAll { $0.id == advertisement.id }
            let hostname = host.hasSuffix(".") ? String(host.dropLast()) : host
            servers.append(NearbyServer(id: advertisement.id, name: advertisement.name, host: hostname,
                                        port: port, transport: transport, tls: tls))
            servers.sort {
                let comparison = $0.name.localizedStandardCompare($1.name)
                return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
            }
        }
    }
}
