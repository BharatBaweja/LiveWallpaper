import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

// Note: SwiftUI's @State needs a macro plugin that only ships with full Xcode,
// so view state lives in small ObservableObjects held by @StateObject instead.

enum SidebarItem: Hashable {
    case all
    case playlist(UUID)
    case widgets
    case profiles
}

@MainActor
final class LibraryUI: ObservableObject {
    static let shared = LibraryUI()
    /// Profile whose editor is open on the Profiles page.
    @Published var expandedProfile: UUID?
    @Published var selection: SidebarItem? = .all
    /// Non-nil while the playlist editor sheet is open.
    @Published var editor: PlaylistDraft?
    /// Non-nil while the custom widget editor sheet is open.
    @Published var customEditor: CustomWidgetDraft?
}

@MainActor
final class PlaylistDraft: ObservableObject, Identifiable {
    let id = UUID()
    let playlistID: UUID?           // nil = creating a new playlist
    @Published var name: String
    @Published var selected: [URL]  // in play order

    init(playlistID: UUID?, name: String, selected: [URL]) {
        self.playlistID = playlistID
        self.name = name
        self.selected = selected
    }

    func toggle(_ url: URL) {
        if let i = selected.firstIndex(of: url) { selected.remove(at: i) } else { selected.append(url) }
    }
}

/// Shows an Open panel for videos, images and folders.
@MainActor
enum MediaPicker {
    static func pick(title: String = "Choose Wallpapers", prompt: String = "Add") -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.movie, .audiovisualContent, .image, .folder]
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.urls : []
    }
}

// MARK: - Library window

struct LibraryView: View {
    @ObservedObject var store: WallpaperStore
    var onAdd: () -> Void
    var onSettings: () -> Void
    @ObservedObject private var ui = LibraryUI.shared
    @ObservedObject private var widgets = WidgetStore.shared
    @ObservedObject private var profiles = ProfileStore.shared

    private let columns = [GridItem(.adaptive(minimum: 190), spacing: 14)]

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if ui.selection == .widgets {
                WidgetGallery(widgets: .shared)
            } else if ui.selection == .profiles {
                ProfilesPage(profiles: profiles, ui: ui)
            } else {
                VStack(spacing: 0) {
                    header.padding(12)
                    Divider()
                    grid
                    Divider()
                    footer.padding(10)
                }
            }
        }
        .frame(minWidth: 900, minHeight: 500)
        .sheet(item: $ui.editor) { draft in
            PlaylistEditor(store: store, draft: draft) { savedID in
                ui.editor = nil
                if let savedID { ui.selection = .playlist(savedID) }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            let target = selectedPlaylist?.id
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        let added = store.add([url])
                        if let target { store.addToPlaylist(target, added) }
                    }
                }
            }
            return true
        }
        .onChange(of: store.playlists) { lists in
            // A deleted playlist can't stay selected.
            if case .playlist(let id) = ui.selection, !lists.contains(where: { $0.id == id }) {
                ui.selection = .all
            }
        }
    }

    private var selectedPlaylist: Playlist? {
        guard case .playlist(let id) = ui.selection else { return nil }
        return store.playlists.first { $0.id == id }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $ui.selection) {
            HStack {
                Label("All Wallpapers", systemImage: "photo.on.rectangle.angled")
                Spacer()
                if store.activePlaylistID == nil { playingBadge }
                Text("\(store.items.count)").foregroundStyle(.secondary).font(.caption)
            }
            .tag(SidebarItem.all)
            .contextMenu {
                Button("Play All Wallpapers") { store.play(playlist: nil) }
            }

            Section("Playlists") {
                ForEach(store.playlists) { p in
                    HStack {
                        Label(p.name, systemImage: "music.note.list")
                        Spacer()
                        if store.activePlaylistID == p.id { playingBadge }
                        Text("\(p.paths.count)").foregroundStyle(.secondary).font(.caption)
                    }
                    .tag(SidebarItem.playlist(p.id))
                    .contextMenu {
                        Button("Play") { store.play(playlist: p.id) }.disabled(p.paths.isEmpty)
                        Button("Edit…") { edit(p) }
                        Divider()
                        Button("Delete Playlist") { store.deletePlaylist(p.id) }
                    }
                }
                if store.playlists.isEmpty {
                    Text("No playlists yet").foregroundStyle(.secondary).font(.callout)
                }
            }

            Section("Desktop") {
                HStack {
                    Label("Widgets", systemImage: "square.grid.2x2")
                    Spacer()
                    Text("\(widgets.activeCount)").foregroundStyle(.secondary).font(.caption)
                }
                .tag(SidebarItem.widgets)
                HStack {
                    Label("Profiles", systemImage: "rectangle.stack.badge.person.crop")
                    Spacer()
                    Text(profiles.active?.name ?? "\(profiles.profiles.count)")
                        .foregroundStyle(.secondary).font(.caption).lineLimit(1)
                }
                .tag(SidebarItem.profiles)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Button { newPlaylist() } label: { Label("New Playlist", systemImage: "plus") }
                Button { onSettings() } label: { Label("Settings", systemImage: "gearshape") }
            }
            .buttonStyle(.borderless)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 220)
    }

    private var playingBadge: some View {
        Image(systemName: "speaker.wave.2.fill")
            .font(.caption).foregroundStyle(Color.accentColor)
            .help("Rotation plays from here")
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        if let p = selectedPlaylist {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).font(.title2.bold())
                    Text("\(p.paths.count) wallpaper\(p.paths.count == 1 ? "" : "s")")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if store.activePlaylistID == p.id {
                    Label("Now Playing", systemImage: "speaker.wave.2.fill").foregroundStyle(Color.accentColor)
                } else {
                    Button { store.play(playlist: p.id) } label: { Label("Play Playlist", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                        .disabled(p.paths.isEmpty)
                }
                Menu {
                    Button("From Library…") { edit(p) }
                    Button("From Mac…") {
                        let added = store.add(MediaPicker.pick())
                        store.addToPlaylist(p.id, added)
                    }
                } label: { Label("Add Wallpapers", systemImage: "plus") }
                    .fixedSize()
                Button("Edit…") { edit(p) }
            }
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All Wallpapers").font(.title2.bold())
                    Text("\(store.items.count) wallpaper\(store.items.count == 1 ? "" : "s")")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if store.activePlaylistID != nil {
                    Button { store.play(playlist: nil) } label: { Label("Play All", systemImage: "play.fill") }
                }
                Button { onAdd() } label: { Label("Add Wallpapers…", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: Grid

    @ViewBuilder
    private var grid: some View {
        let playlist = selectedPlaylist
        let urls = playlist?.urls ?? store.items
        if urls.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: playlist == nil ? "photo.on.rectangle.angled" : "music.note.list")
                    .font(.system(size: 44)).foregroundStyle(.secondary)
                if let playlist {
                    Text("This playlist is empty").font(.title3)
                    HStack {
                        Button("Add from Library…") { edit(playlist) }.disabled(store.items.isEmpty)
                        Button("Add from Mac…") {
                            store.addToPlaylist(playlist.id, store.add(MediaPicker.pick()))
                        }
                    }
                    .controlSize(.large)
                } else {
                    Text("No wallpapers yet").font(.title3)
                    Text("Add videos (MP4, MOV, M4V), animated GIFs or images from your Mac,\nor drop them here.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("Add Wallpapers…") { onAdd() }.controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(urls, id: \.self) { url in
                        Tile(url: url, highlighted: store.current == url, missing: store.isMissing(url))
                            .onTapGesture {
                                guard !store.isMissing(url) else { return }
                                if let playlist {
                                    store.play(playlist: playlist.id, startingAt: url)
                                } else {
                                    store.current = url
                                }
                            }
                            .contextMenu { tileMenu(url, in: playlist) }
                    }
                }
                .padding(14)
            }
        }
    }

    @ViewBuilder
    private func tileMenu(_ url: URL, in playlist: Playlist?) -> some View {
        Button("Set as Wallpaper") { store.current = url }.disabled(store.isMissing(url))
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Divider()
        Menu("Add to Playlist") {
            ForEach(store.playlists) { p in
                Button(p.name) { store.addToPlaylist(p.id, [url]) }.disabled(p.contains(url))
            }
            if !store.playlists.isEmpty { Divider() }
            Button("New Playlist…") { newPlaylist(with: [url]) }
        }
        if let playlist {
            Button("Remove from Playlist") { store.removeFromPlaylist(playlist.id, url) }
        }
        Divider()
        Button("Remove from Library") { store.remove(url) }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Picker("", selection: $store.scaling) {
                ForEach(Scaling.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize()
            .help("Scaling")
            Toggle("Mute", isOn: $store.muted).toggleStyle(.checkbox)
            Toggle("Pause", isOn: $store.paused).toggleStyle(.checkbox)
            Button { store.previous() } label: { Image(systemName: "backward.fill") }.help("Previous wallpaper")
            Button { store.next() } label: { Image(systemName: "forward.fill") }
                .help("Next wallpaper").disabled(store.items.isEmpty)
        }
    }

    private var status: String {
        guard store.current != nil else { return "Live wallpaper is off" }
        var parts: [String] = []
        if store.paused { parts.append("Paused") }
        else if let r = store.autoPauseReason { parts.append("Paused — \(r)") }
        else { parts.append("Playing") }
        let source = store.activePlaylist.map { "“\($0.name)”" } ?? "All Wallpapers"
        parts.append("from \(source) (\(store.rotationPool.count))")
        if store.rotationMinutes > 0 { parts.append(store.shuffle ? "shuffle on" : "in order") }
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    private func newPlaylist(with urls: [URL] = []) {
        ui.editor = PlaylistDraft(playlistID: nil, name: "Playlist \(store.playlists.count + 1)", selected: urls)
    }

    private func edit(_ p: Playlist) {
        ui.editor = PlaylistDraft(playlistID: p.id, name: p.name, selected: p.urls)
    }
}

// MARK: - Playlist editor

/// Create or edit a playlist: pick from wallpapers already in the app, or add new files from the Mac.
struct PlaylistEditor: View {
    @ObservedObject var store: WallpaperStore
    @ObservedObject var draft: PlaylistDraft
    /// Called with the saved playlist's id, or nil when cancelled.
    var onClose: (UUID?) -> Void

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.playlistID == nil ? "New Playlist" : "Edit Playlist").font(.title2.bold())

            TextField("Playlist name", text: $draft.name)
                .textFieldStyle(.roundedBorder)
                .font(.title3)

            HStack {
                Text("Choose wallpapers").font(.headline)
                Text("\(draft.selected.count) selected").foregroundStyle(.secondary)
                Spacer()
                Button("Select All") { draft.selected = store.items.filter { !store.isMissing($0) } }
                    .disabled(store.items.isEmpty)
                Button("Clear") { draft.selected = [] }.disabled(draft.selected.isEmpty)
                Button { addFromMac() } label: { Label("Add from Mac…", systemImage: "folder.badge.plus") }
            }

            if store.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text("No wallpapers in the app yet.").foregroundStyle(.secondary)
                    Button("Add from Mac…") { addFromMac() }.controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(store.items, id: \.self) { url in
                            Tile(url: url,
                                 highlighted: draft.selected.contains(url),
                                 missing: store.isMissing(url),
                                 order: draft.selected.firstIndex(of: url).map { $0 + 1 },
                                 height: 90)
                                .onTapGesture { draft.toggle(url) }
                        }
                    }
                    .padding(4)
                }
                Text("Click wallpapers to add or remove them. The numbers show the play order.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") { onClose(nil) }.keyboardShortcut(.cancelAction)
                Button(draft.playlistID == nil ? "Create Playlist" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty || draft.selected.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 760, height: 600)
    }

    private var trimmedName: String { draft.name.trimmingCharacters(in: .whitespaces) }

    /// New files join the app's library and are selected for this playlist.
    private func addFromMac() {
        for url in store.add(MediaPicker.pick()) where !draft.selected.contains(url) {
            draft.selected.append(url)
        }
    }

    private func save() {
        if let id = draft.playlistID {
            store.updatePlaylist(id, name: trimmedName, urls: draft.selected)
            onClose(id)
        } else {
            onClose(store.createPlaylist(name: trimmedName, urls: draft.selected).id)
        }
    }
}

// MARK: - Tiles & thumbnails

struct Tile: View {
    let url: URL
    let highlighted: Bool
    let missing: Bool
    var order: Int? = nil        // selection number shown in the editor
    var height: CGFloat = 110
    @StateObject private var loader = ThumbnailLoader()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Rectangle().fill(Color.black.opacity(0.85))
                if let thumb = loader.image {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                } else if missing {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.yellow)
                } else {
                    ProgressView().controlSize(.small)
                }
                if MediaKind.of(url) == .video {
                    Image(systemName: "play.circle.fill")
                        .font(.title2).foregroundStyle(.white.opacity(0.85))
                        .shadow(radius: 3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(6)
                }
                if let order {
                    Text("\(order)")
                        .font(.caption.bold()).foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.accentColor))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(6)
                }
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(highlighted ? Color.accentColor : Color.secondary.opacity(0.25),
                            lineWidth: highlighted ? 3 : 1)
            )
            .opacity(missing ? 0.5 : 1)

            HStack(spacing: 4) {
                if highlighted && order == nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                }
                Text(missing ? "\(url.lastPathComponent) (missing)" : url.lastPathComponent)
                    .lineLimit(1).truncationMode(.middle).font(.caption)
            }
        }
        .contentShape(Rectangle())
        .task(id: url) { await loader.load(url) }
    }
}

@MainActor
final class ThumbnailLoader: ObservableObject {
    @Published var image: NSImage?
    func load(_ url: URL) async { image = await Thumbnail.make(for: url) }
}

@MainActor
enum Thumbnail {
    private static let cache = NSCache<NSURL, NSImage>()

    static func make(for url: URL) async -> NSImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        let image = await render(url)
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }

    private static func render(_ url: URL) async -> NSImage? {
        switch MediaKind.of(url) {
        case .image:
            return NSImage(contentsOf: url)
        case .video:
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 480)
            if let cg = try? await gen.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image {
                return NSImage(cgImage: cg, size: .zero)
            }
            if let cg = try? await gen.image(at: .zero).image {
                return NSImage(cgImage: cg, size: .zero)
            }
            return nil
        case nil:
            return nil
        }
    }
}
