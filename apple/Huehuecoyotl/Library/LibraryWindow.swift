import HuehuecoyotlPlayback
import SwiftUI
import UniformTypeIdentifiers

struct LibraryWindow: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var session: MacPlaybackSession
    let openFile: () -> Void
    let openURL: () -> Void

    @State private var selection: Section? = .home
    @State private var showsFolderPicker = false
    @State private var replacingRoot: String?
    @State private var pendingRemoval: LibrarySource?

    private enum Section: Hashable {
        case home, movies, shows, sources
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Home", systemImage: "house").tag(Section.home)
                Label("Movies", systemImage: "film").tag(Section.movies)
                Label("Shows", systemImage: "tv").tag(Section.shows)
                Label("Sources", systemImage: "folder").tag(Section.sources)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 140, ideal: 180)
        } detail: {
            if session.source != nil || selection == .home || selection == nil {
                PlayerWindow(session: session, openFile: openFile, openURL: openURL)
            } else if selection == .sources {
                sources
            } else {
                collection
            }
        }
        .onChange(of: selection) { section in
            library.cancelPendingPlayback()
            switch section {
            case .movies: library.select(.movie)
            case .shows: library.select(.show)
            default: break
            }
        }
        .alert("Media Library", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    private var sources: some View {
        Group {
            if library.sources.isEmpty {
                VStack(spacing: 12) {
                    Label("No folders added", systemImage: "folder")
                        .font(.title2)
                    Text("Add a folder with movies or shows.")
                        .foregroundStyle(.secondary)
                    Button("Add Folder…") { chooseFolder() }
                        .buttonStyle(.borderedProminent)
                        .disabled(library.isChangingSource)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(library.sources) { source in
                    sourceRow(source)
                }
            }
        }
        .navigationTitle("Sources")
        .toolbar {
            if !library.sources.isEmpty {
                Button {
                    chooseFolder()
                } label: {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }
                .disabled(library.isChangingSource)
            }
        }
        .fileImporter(isPresented: $showsFolderPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder):
                library.addFolder(folder, replacingRoot: replacingRoot)
            case .failure(let error):
                library.errorMessage = error.localizedDescription
            }
            replacingRoot = nil
        }
        .confirmationDialog("Remove folder from the library?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { source in
            Button("Remove Folder", role: .destructive) { library.remove(source) }
        } message: { _ in
            Text("The folder and its files will stay on disk.")
        }
    }

    private func sourceRow(_ source: LibrarySource) -> some View {
        let scan = library.scanStatus[source.id]
        let granted = library.hasAccess(to: source)
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(source.name)
                    .font(.headline)
                Text(source.root)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if !granted {
                    Text("Folder access is needed")
                        .foregroundStyle(.secondary)
                } else if scan?.running ?? source.scanning {
                    ProgressView("Scanning…")
                        .controlSize(.small)
                } else if let message = scan?.message, !message.isEmpty {
                    Text(message)
                        .foregroundStyle(.secondary)
                } else if !source.online {
                    Text("Folder unavailable")
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(source.files) files")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if granted {
                Button("Rescan") { library.rescan(source) }
                    .disabled((scan?.running ?? source.scanning) || library.isChangingSource)
            } else {
                Button("Grant Access…") { chooseFolder(replacing: source.root) }
                    .disabled(library.isChangingSource)
            }
            Button("Remove…") { pendingRemoval = source }
                .disabled(library.isChangingSource)
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 6)
    }

    private var collection: some View {
        Group {
            if library.items.isEmpty {
                if library.isLoadingPage {
                    ProgressView("Loading library…")
                } else {
                    VStack(spacing: 12) {
                        Text(selection == .shows ? "No shows found" : "No movies found")
                            .font(.title2)
                        Button("Show Sources") { selection = .sources }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    List(library.items) { item in
                        Button {
                            library.play(item)
                        } label: {
                            HStack {
                                Label(item.title, systemImage: selection == .shows ? "tv" : "film")
                                Spacer()
                                if let year = item.year {
                                    Text(verbatim: String(year))
                                        .foregroundStyle(.secondary)
                                }
                                Image(systemName: "play.fill")
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .disabled(!item.onDisk)
                    }
                    if library.total > library.items.count {
                        Divider()
                        HStack {
                            Button("Previous") { library.requestPage(at: max(0, library.offset - 100)) }
                                .disabled(library.offset == 0 || library.isLoadingPage)
                            Spacer()
                            Text("\(library.offset + 1)–\(library.offset + library.items.count) of \(library.total)")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Next") { library.requestPage(at: library.offset + library.items.count) }
                                .disabled(library.offset + library.items.count >= library.total || library.isLoadingPage)
                        }
                        .padding(12)
                    }
                }
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .navigationTitle(selection == .shows ? "Shows" : "Movies")
    }

    private func chooseFolder(replacing root: String? = nil) {
        replacingRoot = root
        showsFolderPicker = true
    }
}
