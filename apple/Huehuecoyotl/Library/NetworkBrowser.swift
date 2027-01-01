import SwiftUI

struct NetworkBrowser: View {
    @ObservedObject var library: MediaLibrary
    let play: (NetworkEntry) -> Void
    var chooseLocalFolder: (() -> Void)?
    var didSave: (() -> Void)?

    @StateObject private var discovery = NetworkDiscovery()
    @State private var spec = NetworkSpec()
    @State private var port = ""
    @State private var password = ""
    @State private var showsAddress = false
    @State private var content: LibrarySource.Content = .video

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
                        if chooseLocalFolder != nil {
                            Button("Back to Sources") { library.disconnectNetwork() }
                        }
                        Button("Try Again") { library.retrySavedNetworkFolder() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                connectionForm
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle(library.networkTitle ?? String(localized: "Add Source"))
        .onChange(of: library.networkNotice) { notice in
            if notice != nil { didSave?() }
        }
    }

    private var connectionForm: some View {
        Form {
            if let chooseLocalFolder {
                Section("On This Mac") {
                    Button(action: chooseLocalFolder) {
                        Label("Choose Folder…", systemImage: "folder")
                    }
                    Text("Choose a folder on this Mac, an external drive, or a volume in Finder.")
                        .foregroundStyle(.secondary)
                }
            }
            if !library.savedShares.isEmpty {
                Section("Saved Shares") {
                    ForEach(library.savedShares) { source in
                        Button {
                            library.connectNetwork(source)
                        } label: {
                            HStack {
                                Label(source.name, systemImage: "folder")
                                Spacer()
                                if !source.online {
                                    Text("Unavailable").foregroundStyle(.secondary)
                                } else if source.connected {
                                    Text("Connected").foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .help(source.url)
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
            DisclosureGroup("Connect by Address…", isExpanded: $showsAddress) {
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
                CredentialField(String(localized: "Server"), prompt: "nas.local", text: $spec.host)
                CredentialField(String(localized: "Port"), prompt: String(localized: "Default"), text: $port)
                CredentialField(spec.protocol.location, prompt: String(localized: "Enter location"), text: $spec.share)
                if spec.protocol != .nfs {
                    Text("Authentication").font(.headline)
                    CredentialField(spec.protocol == .s3 ? String(localized: "Access Key ID") : String(localized: "User Name"),
                                    prompt: String(localized: "Enter user name or key ID"), text: $spec.user)
                    CredentialField(spec.protocol == .s3 ? String(localized: "Secret Access Key") : String(localized: "Password"),
                                    prompt: String(localized: "Enter password or secret key"), text: $password, secure: true)
                }
                if spec.protocol == .smb {
                    smbSharePicker
                }
                if spec.protocol == .sftp {
                    CredentialField(String(localized: "Server Fingerprint"), prompt: "SHA256:…", text: Binding(
                        get: { spec.hostKey ?? "" },
                        set: { spec.hostKey = $0 }
                    ))
                }
                if spec.protocol.supportsTLS {
                    Toggle("Use TLS", isOn: $spec.tls)
                }
                if spec.protocol == .ftp, spec.tls {
                    Toggle("Implicit TLS", isOn: $spec.implicitTLS)
                }
                if spec.protocol == .s3 {
                    CredentialField(String(localized: "Region"), prompt: String(localized: "Enter region"), text: Binding(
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
                if chooseLocalFolder != nil {
                    Button("Change Source") { library.disconnectNetwork() }
                        .disabled(library.isSavingNetworkFolder)
                }
            }
            .padding(12)
            Divider()
            if folder.entries.isEmpty {
                Text(library.isBrowsingScanFolders ? "No subfolders" : "No media or subfolders")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(folder.entries) { entry in
                    Button {
                        if entry.isDir {
                            if let guess = entry.guess { content = guess }
                            library.browseNetwork(path: entry.path)
                        } else {
                            play(entry)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Label(entry.name, systemImage: entry.isDir ? "folder" : (entry.isVideo ? "film" : "music.note"))
                            Spacer()
                            if entry.alreadyScanned == true {
                                Text("Already in Scan List").foregroundStyle(.secondary)
                            }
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
            if library.canSaveNetworkFolder || library.isBrowsingScanFolders ||
                library.networkError != nil || library.networkNotice != nil {
                Divider()
                HStack {
                    if let error = library.networkError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    } else if let notice = library.networkNotice {
                        Text(notice).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if library.canSaveNetworkFolder {
                        Picker("Media Type", selection: $content) {
                            Text(LibrarySource.Content.video.title).tag(LibrarySource.Content.video)
                            Text(LibrarySource.Content.music.title).tag(LibrarySource.Content.music)
                            Text(LibrarySource.Content.audiobooks.title).tag(LibrarySource.Content.audiobooks)
                        }
                        .fixedSize()
                        if library.isSavingNetworkFolder {
                            ProgressView().controlSize(.small)
                        }
                        Button("Add to Scan List") { library.saveNetworkFolder(content: content) }
                            .buttonStyle(.borderedProminent)
                            .disabled(library.isBrowsingNetwork || library.isSavingNetworkFolder || library.isChangingSource)
                    } else if library.isBrowsingScanFolders, library.networkError == nil {
                        Text("This folder is already in the scan list.")
                            .foregroundStyle(.secondary)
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
        showsAddress = true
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

/// Explicit field boundaries remain visible inside grouped settings forms.
struct CredentialField: View {
    let title: String
    let prompt: String
    @Binding var text: String
    var secure = false
    @FocusState private var focused: Bool

    init(_ title: String, prompt: String, text: Binding<String>, secure: Bool = false) {
        self.title = title
        self.prompt = prompt
        _text = text
        self.secure = secure
    }

    var body: some View {
        LabeledContent {
            Group {
                if secure {
                    SecureField(title, text: $text, prompt: Text(prompt))
                } else {
                    TextField(title, text: $text, prompt: Text(prompt))
                }
            }
            .labelsHidden()
            .textFieldStyle(.plain)
            .focused($focused)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(focused ? Color.accentColor : Color(nsColor: .separatorColor),
                                  lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(title)
        } label: {
            Text(title)
        }
    }
}
