import SwiftUI
import UniformTypeIdentifiers

struct SourcesSettings: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    @State private var expanded: Set<Int64> = []
    @State private var initializedExpansion = false
    @State private var displayedShares: Set<Int64> = []
    @State private var browser: Browser?
    @State private var showsFolderPicker = false
    @State private var pendingLocalPicker = false
    @State private var restoring: LibrarySource?
    @State private var localFolder: LocalFolder?
    @State private var content: LibrarySource.Content = .video
    @State private var removal: Removal?
    @State private var signInShare: SavedNetworkShare?
    @State private var password = ""
    @State private var message: String?

    private enum Browser: Identifiable {
        case add
        case scan(SavedNetworkShare)
        case files(LibrarySource)

        var id: String {
            switch self {
            case .add: "add"
            case .scan(let share): "share-\(share.id)"
            case .files(let source): "files-\(source.id)"
            }
        }

        var title: String {
            switch self {
            case .add: String(localized: "Add Source")
            case .scan(let share): String(localized: "Add Folder to \(share.name)")
            case .files(let source): source.name
            }
        }
    }

    private struct LocalFolder: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private enum Removal {
        case local(LibrarySource)
        case folder(ShareScanFolder)
        case share(SavedNetworkShare)

        var title: String {
            switch self {
            case .local(let source): String(localized: "Remove “\(source.name)” from Sources?")
            case .folder(let folder): String(localized: "Stop scanning “\(folder.title)”?")
            case .share(let share): String(localized: "Remove “\(share.name)” from Sources?")
            }
        }

        var message: String {
            switch self {
            case .local, .folder: String(localized: "The original folder and its files stay where they are.")
            case .share: String(localized: "The share and its folders stay on the server.")
            }
        }
    }

    private enum SourceRow: Identifiable {
        case folder(LibrarySource)
        case share(SavedNetworkShare)

        var id: String {
            switch self {
            case .folder(let source): "folder-\(source.id)"
            case .share(let share): "share-\(share.id)"
            }
        }

        var title: String {
            switch self {
            case .folder(let source): source.name
            case .share(let share): share.name
            }
        }
    }

    private var rows: [SourceRow] {
        (library.sources.filter(\.isLocal).map(SourceRow.folder) + library.savedShares.map(SourceRow.share))
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sources").font(.largeTitle.bold())
                        Text("Folders Huehuecoyotl scans for your library.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { browser = .add } label: { Label("Add Source…", systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                        .disabled(isBusy)
                }
                VStack(alignment: .leading, spacing: 9) {
                    Text("Saved Sources").font(.headline)
                    if rows.isEmpty {
                        if !library.sourceOverviewLoaded {
                            ProgressView("Loading Sources…").controlSize(.small)
                        } else {
                            Text("Add a folder from this Mac, a drive, or your network.").foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(spacing: 0) {
                            ForEach(rows) { row in
                                switch row {
                                case .folder(let source): localRow(source)
                                case .share(let share): shareRow(share)
                                }
                                if row.id != rows.last?.id { Divider() }
                            }
                        }
                        .background(.background, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary))
                    }
                }
                if let error = library.shareActionError ?? library.sourceOverviewError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                } else if let message {
                    Text(message).foregroundStyle(.secondary)
                }
            }
            .padding(22)
        }
        .onAppear {
            library.refreshSources()
            updateExpansion(library.savedShares.map(\.id))
        }
        .onChange(of: library.savedShares.map(\.id), perform: updateExpansion)
        .sheet(item: $browser, onDismiss: browserDismissed) { mode in networkSheet(mode) }
        .fileImporter(isPresented: $showsFolderPicker, allowedContentTypes: [.folder]) { result in
            defer { restoring = nil }
            switch result {
            case .success(let folder):
                if let restoring {
                    library.addFolder(folder, content: restoring.content, replacingRoot: restoring.root)
                } else {
                    content = .video
                    localFolder = LocalFolder(url: folder)
                }
            case .failure(let error):
                message = error.localizedDescription
            }
        }
        .sheet(item: $localFolder) { folder in
            VStack(alignment: .leading, spacing: 14) {
                Text("Add “\(folder.url.lastPathComponent)”").font(.title2.bold())
                Text(folder.url.path).font(.callout).foregroundStyle(.secondary)
                mediaType
                HStack {
                    Spacer()
                    Button("Cancel") { localFolder = nil }.keyboardShortcut(.cancelAction)
                    Button("Add to Library") {
                        library.addFolder(folder.url, content: content)
                        localFolder = nil
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 430)
        }
        .sheet(item: $signInShare, onDismiss: { password = "" }) { share in
            VStack(alignment: .leading, spacing: 14) {
                Text("Update Sign-In for \(share.name)").font(.title2.bold())
                CredentialField(String(localized: "Password"), prompt: String(localized: "Enter password"), text: $password, secure: true)
                HStack {
                    Spacer()
                    Button("Cancel") { signInShare = nil }.keyboardShortcut(.cancelAction)
                    Button("Connect") {
                        library.updateSharePassword(share, password: password)
                        signInShare = nil
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 430)
        }
        .confirmationDialog(removal?.title ?? "", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { pending in
            Button("Remove", role: .destructive) {
                switch pending {
                case .local(let source): library.remove(source)
                case .folder(let folder): library.remove(folder.source)
                case .share(let share): library.removeShare(share)
                }
            }
        } message: { pending in
            Text(pending.message)
        }
    }

    private var mediaType: some View {
        Picker("Media Type", selection: $content) {
            Text(LibrarySource.Content.video.title).tag(LibrarySource.Content.video)
            Text(LibrarySource.Content.music.title).tag(LibrarySource.Content.music)
            Text(LibrarySource.Content.audiobooks.title).tag(LibrarySource.Content.audiobooks)
        }
    }

    private var isBusy: Bool { library.isChangingSource || library.isSavingNetworkFolder }

    private func localRow(_ source: LibrarySource) -> some View {
        HStack(spacing: 12) {
            sourceLabel(source.name, detail: "\(source.root) · \(source.content.title)", icon: "folder")
            Spacer()
            if !library.hasAccess(to: source) {
                status("Access Needed", color: .orange)
            } else if isScanning(source) {
                ProgressView().controlSize(.small).accessibilityLabel("Scanning")
            } else {
                status("Available", color: .green)
            }
            Menu("Manage…") {
                if library.hasAccess(to: source) {
                    Button("Rescan") { library.rescan(source) }.disabled(isScanning(source))
                } else {
                    Button("Restore Access…") {
                        restoring = source
                        showsFolderPicker = true
                    }
                }
                Button("Remove…", role: .destructive) { removal = .local(source) }
            }
            .fixedSize()
            .disabled(isBusy)
        }
        .padding(.leading, 32)
        .padding(10)
    }

    private func shareRow(_ share: SavedNetworkShare) -> some View {
        let isExpanded = expanded.contains(share.id)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    if isExpanded { expanded.remove(share.id) }
                    else { expanded.insert(share.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                            .accessibilityHidden(true)
                        sourceLabel(share.name,
                                    detail: share.url + " · " + String(localized: "\(share.folders.count) folders"),
                                    icon: "network")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(isExpanded ? "Hide scan folders" : "Show scan folders")
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                Spacer()
                if !share.online {
                    status("Unavailable", color: .orange)
                } else if share.connected {
                    status("Connected", color: .green)
                } else {
                    status("Saved", color: .secondary)
                }
                Menu("Manage…") {
                    Button("Add Folder…") { showScanFolders(share) }
                    if !share.connected || !share.online {
                        Button("Use Saved Sign-In…") { library.authorizeShare(share) }
                    }
                    Button("Update Sign-In…") { signInShare = share }
                    Button("Remove Share…", role: .destructive) { removal = .share(share) }
                }
                .fixedSize()
                .disabled(isBusy)
            }
            .padding(10)
            if isExpanded {
                shareFolders(share)
            }
        }
    }

    private func shareFolders(_ share: SavedNetworkShare) -> some View {
        VStack(spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Folders to Scan").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button { showScanFolders(share) } label: { Label("Add Folder…", systemImage: "plus") }
                        .disabled(isBusy)
                }
                if share.folders.isEmpty {
                    Text("No folders selected.").foregroundStyle(.secondary)
                }
                ForEach(share.folders) { folder in
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(folder.title)
                        Text(folder.content.title).foregroundStyle(.secondary)
                        Spacer()
                        if isScanning(folder.source) {
                            ProgressView().controlSize(.small).accessibilityLabel("Scanning")
                        }
                        Menu {
                            Button("Browse Files…") { browser = .files(folder.source) }
                            Button("Rescan") { library.rescan(folder.source) }.disabled(isScanning(folder.source))
                        } label: {
                            Label("Folder Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(isBusy)
                        Button("Remove…") { removal = .folder(folder) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(folder.title) from the scan list")
                            .disabled(isBusy)
                    }
                    .padding(.vertical, 3)
                }
            }
            .padding(.leading, 42)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.24))
        }
    }

    private func sourceLabel(_ title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .frame(width: 31, height: 31)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(detail)
            }
        }
    }

    private func status(_ label: LocalizedStringKey, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(label).font(.caption)
        }
        .foregroundStyle(color)
    }

    private func isScanning(_ source: LibrarySource) -> Bool {
        library.scanStatus[source.id]?.running ?? source.scanning
    }

    private func updateExpansion(_ ids: [Int64]) {
        let current = Set(ids)
        expanded.formIntersection(current)
        if initializedExpansion {
            expanded.formUnion(current.subtracting(displayedShares))
        } else if let id = ids.first {
            initializedExpansion = true
            expanded.insert(id)
        }
        displayedShares = current
    }

    private func showScanFolders(_ share: SavedNetworkShare) {
        expanded.insert(share.id)
        browser = .scan(share)
    }

    private func networkSheet(_ mode: Browser) -> some View {
        let localPicker: (() -> Void)?
        if case .add = mode {
            localPicker = { chooseLocalFolder() }
        } else {
            localPicker = nil
        }
        return VStack(spacing: 0) {
            HStack {
                Text(mode.title).font(.title2.bold())
                Spacer()
                Button("Done") { closeBrowser() }.keyboardShortcut(.cancelAction)
                    .disabled(library.isSavingNetworkFolder)
            }
            .padding(15)
            Divider()
            NetworkBrowser(library: library, play: { library.playNetwork($0, session: session) },
                           chooseLocalFolder: localPicker,
                           didSave: {
                               message = String(localized: "Folder added to the scan list.")
                               closeBrowser()
                           })
        }
        .frame(width: 610, height: 490)
        .interactiveDismissDisabled(library.isSavingNetworkFolder)
        .onAppear {
            switch mode {
            case .add: library.disconnectNetwork()
            case .scan(let share): library.connectNetwork(share)
            case .files(let source): library.connectNetwork(source)
            }
        }
        .onChange(of: library.playerPresentation) { _ in closeBrowser() }
    }

    private func chooseLocalFolder() {
        pendingLocalPicker = true
        closeBrowser()
    }

    private func browserDismissed() {
        library.disconnectNetwork()
        if pendingLocalPicker {
            pendingLocalPicker = false
            showsFolderPicker = true
        }
    }

    private func closeBrowser() {
        browser = nil
    }
}
