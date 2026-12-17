import Foundation
@testable import LiveWallpaper

/// Points the app's settings at a throwaway suite, once, before any store is created,
/// so tests never read or change the real Live Wallpaper settings.
@MainActor
enum TestEnv {
    private static var done = false
    static func isolate() {
        guard !done else { return }
        done = true
        let name = "livewallpaper-tests-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        AppDefaults.store = suite
    }

    /// Empty files with media extensions in a fresh temporary folder.
    static func mediaFiles(_ names: [String]) throws -> [URL] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lw-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try names.map { n in
            let u = dir.appendingPathComponent(n)
            try Data().write(to: u)
            return u
        }
    }
}
