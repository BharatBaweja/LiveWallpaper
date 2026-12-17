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
        refreshSelected()
        // Notice a change made in System Settings.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: Timer.publish(every: 30, on: .main, in: .common).autoconnect().map { _ in Notification(name: .init("tick")) })
            .sink { [weak self] _ in self?.refreshSelected() }
            .store(in: &cancellables)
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

    /// Whether macOS's screen saver is set to Live Wallpaper.
    @Published private(set) var isSelected = false

    private static let wallpaperIndex = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    static let saverProvider = "com.apple.wallpaper.choice.screen-saver"
    private static var saverRef: String { // how System Settings records the module
        var s = installURL.absoluteString
        if s.hasSuffix("/") { s.removeLast() }
        return s
    }

    func refreshSelected() {
        let now = Self.readSelected()
        if isSelected != now { isSelected = now }
    }

    private static func readSelected() -> Bool {
        if let data = try? Data(contentsOf: wallpaperIndex),
           let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            return saverSelected(in: root) // macOS 14 and later: stored with the wallpapers
        }
        // macOS 13.
        let dict = CFPreferencesCopyValue("moduleDict" as CFString, "com.apple.screensaver" as CFString,
                                          kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? [String: Any]
        return (dict?["path"] as? String)?.hasSuffix("Live Wallpaper.saver") == true
    }

    /// Makes Live Wallpaper the screen saver on every display and Space, as choosing it in
    /// System Settings would. Returns false if it couldn't, so the caller can open Settings.
    @discardableResult
    func useAsScreenSaver() -> Bool {
        installIfNeeded()
        guard installed else { return false }
        let fm = FileManager.default
        if !fm.fileExists(atPath: Self.wallpaperIndex.path) {
            // macOS 13 reads the screen saver from preferences.
            let dict: [String: Any] = ["moduleName": "Live Wallpaper", "path": Self.installURL.path, "type": 0]
            CFPreferencesSetValue("moduleDict" as CFString, dict as CFDictionary, "com.apple.screensaver" as CFString,
                                  kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            CFPreferencesSynchronize("com.apple.screensaver" as CFString, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            refreshSelected()
            return isSelected
        }
        for attempt in 0..<2 {
            guard let data = try? Data(contentsOf: Self.wallpaperIndex),
                  var root = try? PropertyListSerialization.propertyList(from: data, options: .mutableContainersAndLeaves, format: nil) as? [String: Any],
                  let cfg = try? PropertyListSerialization.data(fromPropertyList: ["module": ["relative": Self.saverRef]], format: .binary, options: 0)
            else { return false }
            // Keep a copy of the original once, in case anything ever needs undoing.
            let backup = Self.wallpaperIndex.appendingPathExtension("livewallpaper-backup")
            if !fm.fileExists(atPath: backup.path) { try? data.write(to: backup) }

            root = Self.settingSaver(in: root, configuration: cfg)
            guard let out = try? PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0),
                  (try? out.write(to: Self.wallpaperIndex, options: .atomic)) != nil else { return false }
            // The wallpaper agent reads the file when it starts; launchd restarts it right away.
            let kill = Process()
            kill.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            kill.arguments = ["WallpaperAgent"]
            try? kill.run()
            kill.waitUntilExit()
            Thread.sleep(forTimeInterval: 0.8)
            refreshSelected()
            if isSelected { return true }
            _ = attempt // the agent may have saved over it just before it quit: try once more
        }
        return false
    }

    /// Whether the wallpaper store's default screen saver is Live Wallpaper.
    static func saverSelected(in root: [String: Any]) -> Bool {
        let idle = (root["SystemDefault"] as? [String: Any])?["Idle"] as? [String: Any]
        let choice = ((idle?["Content"] as? [String: Any])?["Choices"] as? [[String: Any]])?.first
        guard choice?["Provider"] as? String == saverProvider,
              let cfg = choice?["Configuration"] as? Data else { return false }
        return String(decoding: cfg, as: UTF8.self).contains("Live%20Wallpaper.saver")
    }

    /// The wallpaper store with Live Wallpaper as the screen saver for the system default,
    /// every display and every Space. Desktop pictures and everything else are left alone.
    static func settingSaver(in root: [String: Any], configuration cfg: Data, now: Date = Date()) -> [String: Any] {
        var root = root
        let sampleOptions = ((root["SystemDefault"] as? [String: Any])?["Idle"] as? [String: Any])?["EncodedOptionValues"]
        func withSaver(_ node: Any?) -> Any? {
            guard var n = node as? [String: Any] else { return node }
            var idle = n["Idle"] as? [String: Any] ?? [:]
            idle["Content"] = ["Choices": [["Provider": saverProvider, "Files": [String](), "Configuration": cfg]],
                               "Shuffle": "$null"] as [String: Any]
            idle["LastSet"] = now
            if idle["LastUse"] == nil { idle["LastUse"] = now }
            if idle["EncodedOptionValues"] == nil, let o = sampleOptions { idle["EncodedOptionValues"] = o }
            n["Idle"] = idle
            return n
        }
        func eachValue(_ dict: Any?, _ f: (Any?) -> Any?) -> Any? {
            guard var d = dict as? [String: Any] else { return dict }
            for k in d.keys { d[k] = f(d[k]) }
            return d
        }
        root["SystemDefault"] = withSaver(root["SystemDefault"])
        if root["AllSpacesAndDisplays"] is [String: Any] { root["AllSpacesAndDisplays"] = withSaver(root["AllSpacesAndDisplays"]) }
        root["Displays"] = eachValue(root["Displays"], withSaver)
        root["Spaces"] = eachValue(root["Spaces"]) { space in
            guard var sp = space as? [String: Any] else { return space }
            sp["Default"] = withSaver(sp["Default"])
            sp["Displays"] = eachValue(sp["Displays"], withSaver)
            return sp
        }
        return root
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
