import Foundation
import UniformTypeIdentifiers

enum Scaling: String, CaseIterable {
    case fill, fit, stretch

    var title: String {
        switch self {
        case .fill: return "Fill Screen"
        case .fit: return "Fit to Screen"
        case .stretch: return "Stretch"
        }
    }
}

/// How one wallpaper hands over to the next.
enum Transition: String, CaseIterable {
    case cut, crossfade, fadeThroughBlack, zoom

    var title: String {
        switch self {
        case .cut: return "Cut"
        case .crossfade: return "Crossfade"
        case .fadeThroughBlack: return "Fade through black"
        case .zoom: return "Crossfade with slow zoom"
        }
    }
}

/// What plays on each display when more than one is connected.
enum DisplayMode: String, CaseIterable {
    case same, independent, mirrored, span

    var title: String {
        switch self {
        case .same: return "Same on every display"
        case .independent: return "Different on each display"
        case .mirrored: return "Mirrored (every other display flipped)"
        case .span: return "One wallpaper spanning all displays"
        }
    }
}

enum MediaKind {
    case video, image

    static func of(_ url: URL) -> MediaKind? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .audiovisualContent) || type.conforms(to: .movie) { return .video }
        if type.conforms(to: .image) { return .image }
        return nil
    }
}

/// A named, ordered set of wallpapers to rotate through.
struct Playlist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var paths: [String]
    var urls: [URL] { paths.map { URL(fileURLWithPath: $0) } }
    func contains(_ url: URL) -> Bool { paths.contains(url.path) }
}

/// Where the app keeps its settings. Tests point this at a throwaway suite before
/// touching any store, so they never read or change the real settings.
enum AppDefaults {
    static var store = UserDefaults.standard
}

/// The user's wallpaper library and settings, persisted in UserDefaults.
@MainActor
final class WallpaperStore: ObservableObject {
    static let shared = WallpaperStore()

    private let defaults = AppDefaults.store
    private enum Key {
        static let items = "libraryItems"
        static let current = "currentWallpaper"
        static let muted = "muted"
        static let scaling = "scaling"
        static let syncSystem = "syncSystemWallpaper"
        static let rotationMinutes = "rotationMinutes"
        static let shuffle = "shuffle"
        static let playlists = "playlists"
        static let activePlaylist = "activePlaylist"
        static let lastChanged = "lastChanged"
        static let pauseOnBattery = "pauseOnBattery"
        static let pauseInLowPower = "pauseInLowPower"
        static let pauseWhenCovered = "pauseWhenCovered"
        static let coverThreshold = "coverThreshold"
        static let pauseIgnoredApps = "pauseIgnoredApps"
        static let pauseOnThermal = "pauseOnThermal"
        static let pauseWhenCameraOn = "pauseWhenCameraOn"
        static let transition = "transition"
        static let transitionSeconds = "transitionSeconds"
        static let playbackSpeed = "playbackSpeed"
        static let displayMode = "displayMode"
    }

    // MARK: Library

    @Published private(set) var items: [URL] {
        didSet { defaults.set(items.map(\.path), forKey: Key.items) }
    }
    @Published var current: URL? {
        didSet {
            defaults.set(current?.path, forKey: Key.current)
            guard current != oldValue else { return }
            if !navigatingBack, let oldValue { history.append(oldValue); history = Array(history.suffix(50)) }
            lastChanged = Date()
        }
    }
    /// When the wallpaper last changed; drives timed rotation (kept across relaunches).
    private(set) var lastChanged: Date {
        didSet { defaults.set(lastChanged, forKey: Key.lastChanged) }
    }
    private var history: [URL] = []
    private var navigatingBack = false

    // MARK: Playback

    @Published var muted: Bool { didSet { defaults.set(muted, forKey: Key.muted) } }
    @Published var scaling: Scaling { didSet { defaults.set(scaling.rawValue, forKey: Key.scaling) } }
    /// Also set a still frame as the macOS desktop picture (shows in Mission Control / Spaces bar / at login).
    @Published var syncSystemWallpaper: Bool { didSet { defaults.set(syncSystemWallpaper, forKey: Key.syncSystem) } }
    /// Cover the desktop icons with the wallpaper (handy for presenting). Finder is not touched.
    @Published var hideDesktopIcons: Bool { didSet { defaults.set(hideDesktopIcons, forKey: "hideDesktopIcons") } }
    /// User pause; not persisted so the wallpaper always plays after relaunch.
    @Published var paused = false

    /// Playback rate for videos and GIFs (1 = normal, 0.5 = half speed).
    @Published var playbackSpeed: Double { didSet { defaults.set(playbackSpeed, forKey: Key.playbackSpeed) } }
    @Published var transition: Transition { didSet { defaults.set(transition.rawValue, forKey: Key.transition) } }
    @Published var transitionSeconds: Double { didSet { defaults.set(transitionSeconds, forKey: Key.transitionSeconds) } }
    @Published var displayMode: DisplayMode { didSet { defaults.set(displayMode.rawValue, forKey: Key.displayMode) } }

    // MARK: Rotation

    /// Minutes between automatic wallpaper changes; 0 = off.
    @Published var rotationMinutes: Int { didSet { defaults.set(rotationMinutes, forKey: Key.rotationMinutes) } }
    @Published var shuffle: Bool { didSet { defaults.set(shuffle, forKey: Key.shuffle) } }

    // MARK: Playlists

    @Published private(set) var playlists: [Playlist] {
        didSet { defaults.set(try? JSONEncoder().encode(playlists), forKey: Key.playlists) }
    }
    /// The playlist rotation plays from; nil = all wallpapers in the library.
    @Published private(set) var activePlaylistID: UUID? {
        didSet { defaults.set(activePlaylistID?.uuidString, forKey: Key.activePlaylist) }
    }
    var activePlaylist: Playlist? { playlists.first { $0.id == activePlaylistID } }

    // MARK: Smart pause

    @Published var pauseOnBattery: Bool { didSet { defaults.set(pauseOnBattery, forKey: Key.pauseOnBattery) } }
    @Published var pauseInLowPower: Bool { didSet { defaults.set(pauseInLowPower, forKey: Key.pauseInLowPower) } }
    @Published var pauseWhenCovered: Bool { didSet { defaults.set(pauseWhenCovered, forKey: Key.pauseWhenCovered) } }
    /// Pause once this share of every display is hidden behind windows (0.3–1.0).
    @Published var coverThreshold: Double { didSet { defaults.set(coverThreshold, forKey: Key.coverThreshold) } }
    /// Bundle IDs whose windows never count as covering the desktop.
    @Published var pauseIgnoredApps: [String] { didSet { defaults.set(pauseIgnoredApps, forKey: Key.pauseIgnoredApps) } }
    @Published var pauseOnThermal: Bool { didSet { defaults.set(pauseOnThermal, forKey: Key.pauseOnThermal) } }
    @Published var pauseWhenCameraOn: Bool { didSet { defaults.set(pauseWhenCameraOn, forKey: Key.pauseWhenCameraOn) } }
    /// Why playback is paused automatically right now (nil = not auto-paused). Set by Automation.
    @Published var autoPauseReason: String?

    private init() {
        items = (defaults.stringArray(forKey: Key.items) ?? []).map { URL(fileURLWithPath: $0) }
        current = defaults.string(forKey: Key.current).map { URL(fileURLWithPath: $0) }
        lastChanged = defaults.object(forKey: Key.lastChanged) as? Date ?? Date()
        muted = defaults.object(forKey: Key.muted) as? Bool ?? true
        scaling = Scaling(rawValue: defaults.string(forKey: Key.scaling) ?? "") ?? .fill
        syncSystemWallpaper = defaults.object(forKey: Key.syncSystem) as? Bool ?? true // on unless turned off
        hideDesktopIcons = defaults.bool(forKey: "hideDesktopIcons")
        rotationMinutes = defaults.integer(forKey: Key.rotationMinutes)
        shuffle = defaults.bool(forKey: Key.shuffle)
        playlists = defaults.data(forKey: Key.playlists)
            .flatMap { try? JSONDecoder().decode([Playlist].self, from: $0) } ?? []
        activePlaylistID = defaults.string(forKey: Key.activePlaylist).flatMap(UUID.init(uuidString:))
        pauseOnBattery = defaults.object(forKey: Key.pauseOnBattery) as? Bool ?? true
        pauseInLowPower = defaults.object(forKey: Key.pauseInLowPower) as? Bool ?? true
        pauseWhenCovered = defaults.object(forKey: Key.pauseWhenCovered) as? Bool ?? true
        coverThreshold = defaults.object(forKey: Key.coverThreshold) as? Double ?? 0.75
        pauseIgnoredApps = defaults.stringArray(forKey: Key.pauseIgnoredApps) ?? []
        pauseOnThermal = defaults.object(forKey: Key.pauseOnThermal) as? Bool ?? true
        pauseWhenCameraOn = defaults.object(forKey: Key.pauseWhenCameraOn) as? Bool ?? true
        playbackSpeed = defaults.object(forKey: Key.playbackSpeed) as? Double ?? 1
        transition = Transition(rawValue: defaults.string(forKey: Key.transition) ?? "") ?? .crossfade
        transitionSeconds = defaults.object(forKey: Key.transitionSeconds) as? Double ?? 1.5
        displayMode = DisplayMode(rawValue: defaults.string(forKey: Key.displayMode) ?? "") ?? .same
    }

    /// Adds files (and the media files inside any folders) to the library.
    /// Returns every media file that was picked, whether new or already in the library.
    @discardableResult
    func add(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let contents = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                            options: [.skipsHiddenFiles])) ?? []
                found += contents.sorted { $0.lastPathComponent < $1.lastPathComponent }
                    .filter { MediaKind.of($0) != nil }
            } else if MediaKind.of(url) != nil {
                found.append(url)
            }
        }
        var byPath = Dictionary(items.map { ($0.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
        var result: [URL] = []
        var new: [URL] = []
        for url in found {
            let key = url.standardizedFileURL.path
            if let existing = byPath[key] {
                result.append(existing)
            } else {
                byPath[key] = url
                new.append(url)
                result.append(url)
            }
        }
        items += new
        return result
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        for i in playlists.indices { playlists[i].paths.removeAll { $0 == url.path } }
        if current == url { current = nil }
    }

    func isMissing(_ url: URL) -> Bool {
        !FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: Playlist editing

    @discardableResult
    func createPlaylist(name: String, urls: [URL]) -> Playlist {
        let p = Playlist(name: name, paths: unique(urls.map(\.path)))
        playlists.append(p)
        return p
    }

    func updatePlaylist(_ id: UUID, name: String, urls: [URL]) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].name = name
        playlists[i].paths = unique(urls.map(\.path))
    }

    func addToPlaylist(_ id: UUID, _ urls: [URL]) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].paths = unique(playlists[i].paths + urls.map(\.path))
    }

    func removeFromPlaylist(_ id: UUID, _ url: URL) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].paths.removeAll { $0 == url.path }
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        if activePlaylistID == id { activePlaylistID = nil }
    }

    /// Makes a playlist (nil = all wallpapers) the one rotation plays from, and
    /// switches to it unless the current wallpaper already belongs to it.
    func play(playlist id: UUID?, startingAt url: URL? = nil) {
        activePlaylistID = id
        if let url, !isMissing(url) { current = url; return }
        let pool = rotationPool
        if let current, pool.contains(current) { return }
        current = shuffle ? pool.randomElement() : pool.first
    }

    private func unique(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    // MARK: Navigation

    /// What rotation and Next/Previous pick from: the active playlist's wallpapers,
    /// or every wallpaper in the library when no playlist is active (or it has none available).
    var rotationPool: [URL] {
        let available = items.filter { !isMissing($0) }
        if let playlist = activePlaylist {
            let lib = Set(available.map(\.path))
            let pool = playlist.urls.filter { lib.contains($0.path) }
            if !pool.isEmpty { return pool }
        }
        return available
    }

    /// What each display shows, primary display first. Only "Different on each display"
    /// gives the other displays their own wallpapers: the ones after the current one in rotation.
    func wallpapers(forDisplays count: Int) -> [URL?] {
        let primary = current.flatMap { isMissing($0) ? nil : $0 }
        guard count > 1, displayMode == .independent, let primary else {
            return Array(repeating: primary, count: max(count, 1))
        }
        let pool = rotationPool
        let others = pool.filter { $0 != primary }
        guard !others.isEmpty else { return Array(repeating: primary, count: count) }
        let start = pool.firstIndex(of: primary) ?? 0
        return [primary] + (1..<count).map { others[(start + $0 - 1) % others.count] }
    }

    /// Next wallpaper from the rotation pool.
    func next() {
        let pool = rotationPool
        guard !pool.isEmpty else { return }
        if shuffle {
            let others = pool.filter { $0 != current }
            current = others.randomElement() ?? pool[0]
        } else if let current, let i = pool.firstIndex(of: current) {
            self.current = pool[(i + 1) % pool.count]
        } else if let current, let i = items.firstIndex(of: current),
                  let after = items[(i + 1)...].first(where: pool.contains) {
            self.current = after // current isn't in rotation: continue from its library position
        } else {
            current = pool[0]
        }
    }

    /// Goes back to the previously shown wallpaper.
    func previous() {
        while let last = history.popLast() {
            guard items.contains(last), !isMissing(last) else { continue }
            navigatingBack = true
            current = last
            navigatingBack = false
            return
        }
    }

    /// Called by Automation: advances when the rotation interval has elapsed.
    func rotateIfDue(now: Date = Date()) {
        guard rotationMinutes > 0, current != nil else { return }
        if now.timeIntervalSince(lastChanged) >= Double(rotationMinutes) * 60 { next() }
    }
}
