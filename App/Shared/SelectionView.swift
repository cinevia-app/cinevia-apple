import CineviaEngine
import SwiftUI
import UniformTypeIdentifiers

/// Start screen. iPhone and tvOS: one stack (selection -> library -> series -> title). Mac and iPad at full width:
/// sidebar (library: All, Movies, Series; Server; Address & Files) and the stack on the right.
/// In both forms `ui.path` is the whole path (control reads and sets it); in the split view its first
/// element determines what the sidebar shows.
///
/// The selection itself: enter a URL or choose a file/Blu-ray folder. On tvOS there is no file dialog: there the files
/// and Blu-ray folders in the app's Documents folder are listed (copied in for tests via `simctl`); a disc over HTTP
/// is opened as an address ending in "/".
struct SelectionView: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSession.self) private var session
    @Environment(AppUI.self) private var ui
    @Environment(AppSettings.self) private var settings
    @Environment(ServerConnection.self) private var server
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    #endif
    @State private var fileDialog = false
    @State private var dialogTypes: [UTType] = Self.fileTypes
    @FocusState private var focus: String?

    var body: some View {
        Group {
            #if os(macOS)
            shared
            #elseif os(iOS)
            if width == .regular { shared } else { batch }
            #else
            batch
            #endif
        }
        #if !os(tvOS)
        .fileImporter(isPresented: $fileDialog, allowedContentTypes: dialogTypes) { result in
            if case let .success(url) = result { openItem(url) }
        }
        #endif
        .onAppear { session.loadLocalFiles() }
        // File > Open File (Cmd-O)
        .onChange(of: ui.openFile, initial: true) { _, new in
            guard new else { return }
            ui.openFile = false
            guard !ui.profile.isChild else { return }
            dialogTypes = Self.fileTypes
            fileDialog = true
        }
    }

    private var batch: some View {
        #if os(tvOS)
        // The library is the root, not a page above the selection: Menu on the tab bar then leaves the app like in every
        // other tvOS app instead of showing the selection. The selection is reachable from the Settings tab.
        return NavigationStack(path: libraryRootPath) {
            Group {
                if ui.path.first == .library {
                    LibraryList()
                } else {
                    // Opened from the Settings tab: Menu goes back there. Without a server it leaves the app.
                    selection.onExitCommand(perform: server.paired && ui.path.isEmpty ? {
                        ui.path = [.library]
                        ui.isSettingsTab = true
                    } : nil)
                }
            }
            .navigationDestination(for: AppUI.Target.self) { $0.viewNode }
        }
        #else
        return NavigationStack(path: ui.stackPath) {
            selection
                .navigationDestination(for: AppUI.Target.self) { $0.viewNode }
        }
        #endif
    }

    #if os(tvOS)
    /// `path` without a leading `.library` (that one is the root)
    private var libraryRootPath: Binding<[AppUI.Target]> {
        Binding {
            ui.path.first == .library ? Array(ui.path.dropFirst()) : ui.path
        } set: { new in
            ui.setPathFromStack(ui.path.first == .library ? [.library] + new : new)
        }
    }
    #endif

    #if !os(tvOS)
    private var shared: some View {
        NavigationSplitView {
            AppSidebar()
        } detail: {
            NavigationStack(path: subpath) {
                Group {
                    switch ui.path.first {
                    case .library?: LibraryList()
                    case .server?: ServerDiscoveryView()
                    default: selection
                    }
                }
                .navigationDestination(for: AppUI.Target.self) { $0.viewNode }
            }
        }
    }

    /// The stack on the right: `path` without the first element (the sidebar chooses that one)
    private var subpath: Binding<[AppUI.Target]> {
        Binding {
            switch ui.path.first {
            case .library?, .server?: Array(ui.path.dropFirst())
            default: ui.path
            }
        } set: { new in
            switch ui.path.first {
            case .library?, .server?: ui.setPathFromStack([ui.path[0]] + new)
            default: ui.setPathFromStack(new)
            }
        }
    }
    #endif

    @ViewBuilder private var ownFiles: some View {
        @Bindable var o = ui
        Section("Address") {
            TextField("https://server/movie.mkv or …/disc/", text: $o.address)
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .onSubmit(openAddress)
                .controllable("address", focus: $focus)
            Button("Play", action: openAddress)
                .disabled(URL(string: ui.address)?.scheme == nil)
                .controllable("play", focus: $focus)
        }
        #if !os(tvOS)
        Section("File") {
            Button("Choose File …") { dialogTypes = Self.fileTypes; fileDialog = true }
            Button("Choose Blu-ray Folder …") { dialogTypes = [.folder]; fileDialog = true }
        }
        #endif
        if !session.localFiles.isEmpty {
            Section("Files on This Device") {
                ForEach(Array(session.localFiles.enumerated()), id: \.element) { i, url in
                    Button(url.lastPathComponent) { openItem(url) }
                        .controllable("file:\(i)", focus: $focus)
                }
            }
        }
        if !session.last.isEmpty {
            Section("Recent") {
                ForEach(Array(session.last.enumerated()), id: \.element) { i, url in
                    Button(url.isFileURL ? url.lastPathComponent : url.absoluteString) { openItem(url) }
                        .controllable("recent:\(i)", focus: $focus)
                }
            }
        }
    }

    private var selection: some View {
        Form {
            LibraryEntryPoint(focus: $focus)
            // A child has the library only: addresses and files know no age rating
            if !ui.profile.isChild { ownFiles }
            if case let .failed(message) = engine.state {
                Section("Error") { Text(message).foregroundStyle(Color.failure) }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(Product.name)
        .toolbar {
            Button("Settings", systemImage: "gearshape") { ui.settings = true }
                .focused($focus, equals: "settings")
                .identifier("settings")
                #if os(macOS)
                .keyboardShortcut(",", modifiers: .command)
                #endif
        }
        .focusSync($focus)
    }

    static var fileTypes: [UTType] {
        [UTType(filenameExtension: "mkv"), UTType(filenameExtension: "webm"), UTType(filenameExtension: "m2ts"),
         UTType(filenameExtension: "mpls"), .mpeg2TransportStream, .movie].compactMap { $0 }
    }

    private func openAddress() {
        guard let url = URL(string: ui.address.trimmingCharacters(in: .whitespaces)), url.scheme != nil else { return }
        openItem(url)
    }

    private func openItem(_ url: URL) {
        session.openFile(url, engine: engine, autoplay: settings.autoplay, audioLang: settings.audioTrackLanguage,
                        subtitleLanguage: settings.subtitleLanguage)
    }
}

#if !os(tvOS)
/// Sidebar for Mac and iPad. Selection = first element of `path` (and the library filter).
private struct AppSidebar: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server

    private var selection: Binding<String?> {
        Binding {
            switch ui.path.first {
            case .library?: "library:\(ui.range.rawValue)"
            case .server?: "server"
            default: "selection"
            }
        } set: { new in
            guard let new else { return }
            if new.hasPrefix("library:"), let b = AppUI.LibrarySection(rawValue: String(new.dropFirst(8))) {
                ui.range = b
                ui.path = [.library]
            } else if new == "server" {
                ui.path = [.server]
                server.startSearch()
            } else {
                ui.path = []
            }
        }
    }

    var body: some View {
        List(selection: selection) {
            if server.paired {
                Section(server.entered?.name ?? String(localized: "Library")) {
                    // Library areas (Engine 51); "Collection" keeps the identifier `leiste:all` (all titles)
                    ForEach(AppUI.LibrarySection.allCases.filter { $0 != .search }) { b in
                        Label(b.name, systemImage: b.symbol).tag("library:\(b.rawValue)")
                            .identifier(b == .library ? "bar:all" : "bar:\(b.rawValue)")
                    }
                }
            }
            if !ui.profile.isChild {
                Section("Sources") {
                    Label(server.paired ? "Server" : "Connect Server", systemImage: "server.rack").tag("server").identifier("bar:server")
                    Label("Address & Files", systemImage: "link").tag("selection").identifier("bar:selection")
                }
            }
        }
        .navigationTitle(Product.name)
        #if os(macOS)
        .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        #endif
        .toolbar {
            Button("Settings", systemImage: "gearshape") { ui.settings = true }
                .identifier("settings")
        }
    }
}
#endif
