import SwiftUI

struct NetworkBrowser: View {
    @ObservedObject var library: MediaLibrary
    let play: (NetworkEntry) -> Void

    @StateObject private var discovery = NetworkDiscovery()
    @State private var spec = NetworkSpec()
    @State private var port = ""
    @State private var password = ""

    var body: some View {
        Group {
            if let folder = library.networkFolder {
                browser(folder)
            } else if library.isBrowsingNetwork {
                VStack(spacing: 14) {
                    ProgressView("Connecting to Server…")
                    Button("Cancel") { library.disconnectNetwork() }
                }
            } else if library.isBrowsingSavedSource {
                VStack(spacing: 14) {
                    if let error = library.networkError {
                        Label(error, systemImage: "exclamationmark.triangle")
                    }
                    HStack {
                        Button("Back to Network Shares") { library.disconnectNetwork() }
                        Button("Try Again") { library.retrySavedNetworkFolder() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                connectionForm
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle(library.networkTitle ?? String(localized: "Network Shares"))
    }

    private var connectionForm: some View {
        Form {
            let saved = library.sources.filter { !$0.isLocal }
            if !saved.isEmpty {
                Section("Saved Folders") {
                    ForEach(saved) { source in
                        Button {
                            library.connectNetwork(source)
                        } label: {
                            HStack {
                                Label(source.name, systemImage: "folder")
                                Spacer()
                                if source.scanning {
                                    Text("Scanning…").foregroundStyle(.secondary)
                                } else if source.connecting {
                                    Text("Connecting…").foregroundStyle(.secondary)
                                } else if !source.online {
                                    Text("Unavailable").foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .help(source.root)
                    }
                }
            }
            Section("Nearby Servers") {
                ForEach(discovery.servers) { server in
                    Button {
                        use(server)
                    } label: {
                        HStack {
                            Label(server.name, systemImage: "externaldrive.connected.to.line.below")
                            Spacer()
                            Text(server.tls && server.transport == .webdav ? "WebDAV (HTTPS)" : server.transport.title)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.borderless)
                    .help(server.host)
                }
                if discovery.isSearching {
                    ProgressView("Looking for nearby servers…").controlSize(.small)
                } else {
                    if discovery.accessDenied && discovery.servers.isEmpty {
                        Text("Allow Local Network access in System Settings to find nearby servers.")
                            .foregroundStyle(.secondary)
                    } else if discovery.servers.isEmpty {
                        Text("No nearby servers found").foregroundStyle(.secondary)
                    }
                    Button("Search Again") { discovery.search() }
                }
            }
            Section("Connect to a Server") {
                Picker("Protocol", selection: Binding(
                    get: { spec.protocol },
                    set: { transport in
                        spec.protocol = transport
                        spec.tls = transport == .webdav || transport == .s3
                        spec.implicitTLS = false
                        library.clearSMBLookup()
                    }
                )) {
                    ForEach(NetworkProtocol.allCases, id: \.self) { transport in
                        Text(transport.title).tag(transport)
                    }
                }
                TextField("Server", text: $spec.host, prompt: Text("nas.local"))
                TextField("Port", text: $port, prompt: Text("Default"))
                TextField(spec.protocol.location, text: $spec.share)
                if spec.protocol != .nfs {
                    TextField(spec.protocol == .s3 ? "Access Key ID" : "User Name", text: $spec.user)
                    SecureField(spec.protocol == .s3 ? "Secret Access Key" : "Password", text: $password)
                }
                if spec.protocol == .smb {
                    smbSharePicker
                }
                if spec.protocol == .sftp {
                    TextField("Server Fingerprint", text: Binding(
                        get: { spec.hostKey ?? "" },
                        set: { spec.hostKey = $0 }
                    ), prompt: Text("SHA256:…"))
                }
                if spec.protocol.supportsTLS {
                    Toggle("Use TLS", isOn: $spec.tls)
                }
                if spec.protocol == .ftp, spec.tls {
                    Toggle("Implicit TLS", isOn: $spec.implicitTLS)
                }
                if spec.protocol == .s3 {
                    TextField("Region", text: Binding(
                        get: { spec.region ?? "" },
                        set: { spec.region = $0 }
                    ))
                    Toggle("Use Path-Style URLs", isOn: $spec.pathStyle)
                }
                Button("Connect") { connect() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canConnect)
            }
            if let error = library.networkError {
                Label(error, systemImage: "exclamationmark.triangle")
            }
        }
        .formStyle(.grouped)
        .onAppear { discovery.search() }
        .onDisappear {
            discovery.stop()
            library.clearSMBLookup()
        }
        .onChange(of: spec.host) { _ in library.clearSMBLookup() }
        .onChange(of: spec.user) { _ in library.clearSMBLookup() }
        .onChange(of: password) { _ in library.clearSMBLookup() }
        .onChange(of: port) { _ in library.clearSMBLookup() }
        .onSubmit { connect() }
    }

    private var smbSharePicker: some View {
        Group {
            HStack {
                Button("List Shares") {
                    var server = spec
                    server.port = Int(portText)
                    library.listSMBShares(server, password: password)
                }
                .disabled(!canReachServer || library.isListingSMBShares)
                if library.isListingSMBShares {
                    ProgressView().controlSize(.small)
                }
            }
            if let error = library.smbLookupError {
                Label(error, systemImage: "exclamationmark.triangle")
                Text("You can enter the share name to connect directly.").foregroundStyle(.secondary)
            } else if let shares = library.smbShares {
                if shares.isEmpty {
                    Text("This server did not list any shares for this account.").foregroundStyle(.secondary)
                } else {
                    Picker("Available Shares", selection: $spec.share) {
                        if !shares.contains(spec.share) {
                            Text("Choose a share").tag(spec.share)
                        }
                        ForEach(shares, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
        }
    }

    private func browser(_ folder: NetworkFolder) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    library.browseNetwork(path: folder.parent)
                } label: {
                    Label("Parent Folder", systemImage: "arrow.up")
                }
                .disabled(folder.parent.isEmpty || library.isBrowsingNetwork)
                Text(folder.path)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path)
                Spacer()
                if library.isBrowsingNetwork {
                    ProgressView().controlSize(.small)
                }
                Button("Disconnect") { library.disconnectNetwork() }
                    .disabled(library.isSavingNetworkFolder)
            }
            .padding(12)
            Divider()
            if folder.entries.isEmpty {
                Text("No media or subfolders").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(folder.entries) { entry in
                    Button {
                        if entry.isDir {
                            library.browseNetwork(path: entry.path)
                        } else {
                            play(entry)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Label(entry.name, systemImage: entry.isDir ? "folder" : (entry.isVideo ? "film" : "music.note"))
                            Spacer()
                            if entry.isDir {
                                Image(systemName: "chevron.right").accessibilityHidden(true)
                            } else {
                                if entry.size > 0 {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: entry.size), countStyle: .file))
                                        .foregroundStyle(.secondary)
                                }
                                Image(systemName: "play.fill").accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                }
                .disabled(library.isBrowsingNetwork)
            }
            if library.canSaveNetworkFolder || library.networkError != nil || library.networkNotice != nil {
                Divider()
                HStack {
                    if let error = library.networkError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    } else if let notice = library.networkNotice {
                        Text(notice).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if library.canSaveNetworkFolder {
                        if library.isSavingNetworkFolder {
                            ProgressView().controlSize(.small)
                        }
                        Button("Add Folder to Library") { library.saveNetworkFolder() }
                            .disabled(library.isBrowsingNetwork || library.isSavingNetworkFolder)
                    }
                }
                .padding(12)
            }
        }
    }

    private var portText: String { port.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canReachServer: Bool {
        !spec.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (portText.isEmpty || Int(portText).map({ (1...65535).contains($0) }) == true)
    }

    private var canConnect: Bool {
        guard canReachServer else { return false }
        if spec.protocol == .smb || spec.protocol == .s3 {
            guard !spec.share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        }
        if spec.protocol == .sftp {
            guard spec.hostKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return false }
        }
        return spec.protocol != .s3 || !spec.user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func use(_ server: NearbyServer) {
        spec = NetworkSpec(protocol: server.transport, host: server.host, tls: server.tls)
        port = server.port == server.transport.defaultPort(tls: server.tls) ? "" : String(server.port)
        password = ""
        library.clearSMBLookup()
    }

    private func connect() {
        guard canConnect else { return }
        var connection = spec
        connection.host = connection.host.trimmingCharacters(in: .whitespacesAndNewlines)
        connection.port = Int(portText)
        connection.hostKey = connection.protocol == .sftp
            ? connection.hostKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        library.connectNetwork(connection, password: connection.protocol == .nfs ? "" : password)
        password = ""
    }
}
