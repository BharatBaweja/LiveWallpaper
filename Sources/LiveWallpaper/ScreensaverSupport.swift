import AppKit
import Combine

/// Installs the bundled "Live Wallpaper" screensaver and shares the current playlist with it.
///
/// The screensaver runs in macOS's sandboxed screensaver host, which can't read the
/// privacy-protected folders (Downloads, Desktop, Documents). So the app mirrors the
/// wallpapers it should play into its own support folder, as hard links where possible
/// (no extra disk space), and writes a small manifest describing how to play them.
@MainActor
final class ScreensaverSupport: ObservableObject {
    static let shared = ScreensaverSupport()

    @Published private(set) var installed = false
    @Published private(set) var sharedCount = 0
    @Published private(set) var skipped = 0

    private var cancellables = Set<AnyCancellable>()

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LiveWallpaper/Screensaver", isDirectory: true)
    private static let installURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Screen Savers/Live Wallpaper.saver", isDirectory: true)
    private static var bundledURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Live Wallpaper.saver", isDirectory: true)
    }

    /// Installs or updates the screensaver, then keeps its playlist in step with the app.
    func start(store: WallpaperStore) {
        installIfNeeded()
        sync(store)
        store.objectWillChange
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] in self?.sync(store) }
            .store(in: &cancellables)
    }

    func installIfNeeded() {
        let fm = FileManager.default
        guard let bundled = Self.bundledURL, fm.fileExists(atPath: bundled.path) else {
            installed = fm.fileExists(atPath: Self.installURL.path) // running the raw binary
            return
        }
        if Self.version(of: bundled) != Self.version(of: Self.installURL) {
            try? fm.createDirectory(at: Self.installURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: Self.installURL)
            try? fm.copyItem(at: bundled, to: Self.installURL)
        }
        installed = fm.fileExists(atPath: Self.installURL.path)
    }

    func openScreenSaverSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func version(of bundle: URL) -> String? {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let d = NSDictionary(contentsOf: plist) else { return nil }
        return "\(d["CFBundleShortVersionString"] ?? "")-\(d["CFBundleVersion"] ?? "")"
    }

    /// Mirrors the rotation pool into the shared folder and rewrites the manifest.
    func sync(_ store: WallpaperStore) {
        let fm = FileManager.default
        let media = Self.folder.appendingPathComponent("media", isDirectory: true)
        try? fm.createDirectory(at: media, withIntermediateDirectories: true)

        var names: [String] = []
        var missed = 0
        for url in store.rotationPool {
            let name = Self.stableName(for: url)
            let dest = media.appendingPathComponent(name)
            if !fm.fileExists(atPath: dest.path) {
                do {
                    try fm.linkItem(at: url, to: dest) // same volume: no extra space
                } catch {
                    missed += 1 // e.g. on another drive; copying could use a lot of space
                    continue
                }
            }
            names.append("media/" + name)
        }
        // Remove wallpapers no longer in the playlist.
        let keep = Set(names.map { String($0.dropFirst("media/".count)) })
        for f in (try? fm.contentsOfDirectory(atPath: media.path)) ?? [] where !keep.contains(f) {
            try? fm.removeItem(at: media.appendingPathComponent(f))
        }

        let manifest: [String: Any] = [
            "files": names,
            "shuffle": store.shuffle,
            "scaling": store.scaling.rawValue,
            "speed": store.playbackSpeed,
            "transitionSeconds": store.transition == .cut ? 0.3 : store.transitionSeconds,
            "clipSeconds": 60,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Self.folder.appendingPathComponent("manifest.json"), options: .atomic)
        }
        if sharedCount != names.count { sharedCount = names.count }
        if skipped != missed { skipped = missed }
    }

    /// A file name that stays the same for the same source path (FNV-1a hash + extension).
    private static func stableName(for url: URL) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in url.standardizedFileURL.path.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16) + "." + url.pathExtension.lowercased()
    }
}
