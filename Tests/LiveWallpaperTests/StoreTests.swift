import Testing
import Foundation
@testable import LiveWallpaper

/// Uses the app's real stores against a throwaway settings suite (see TestEnv).
@Suite("Library, rotation and widget sizes", .serialized)
@MainActor
struct StoreTests {
    init() { TestEnv.isolate() }

    /// A fresh library of files for one test.
    func library(_ names: [String]) throws -> (WallpaperStore, [URL]) {
        let s = WallpaperStore.shared
        for u in s.items { s.remove(u) }
        for p in s.playlists { s.deletePlaylist(p.id) }
        s.play(playlist: nil)
        s.shuffle = false
        s.displayMode = .same
        s.rotationMinutes = 0
        let files = try TestEnv.mediaFiles(names)
        s.add(files)
        return (s, files)
    }

    @Test func settingsAreIsolated() {
        #expect(AppDefaults.store !== UserDefaults.standard)
    }

    @Test func freshInstallDefaults() {
        // Mission Control and new desktops only match when the still is synced.
        #expect(WallpaperStore.shared.syncSystemWallpaper)
        #expect(WallpaperStore.shared.muted)
        #expect(WallpaperStore.shared.transition == .crossfade)
    }

    @Test func addingKeepsOrderAndSkipsDuplicates() throws {
        let (s, f) = try library(["1.mp4", "2.mp4", "notes.txt"])
        #expect(s.items == [f[0], f[1]])
        let again = s.add([f[1], f[0]])
        #expect(again == [f[1], f[0]])
        #expect(s.items.count == 2)
    }

    @Test func addingAFolderAddsItsMedia() throws {
        let (s, f) = try library([])
        let more = try TestEnv.mediaFiles(["b.mp4", "a.jpg", "c.txt"])
        _ = f
        s.add([more[0].deletingLastPathComponent()])
        #expect(s.items.map(\.lastPathComponent) == ["a.jpg", "b.mp4"])
    }

    @Test func nextWrapsAround() throws {
        let (s, f) = try library(["1.mp4", "2.mp4", "3.mp4"])
        s.current = f[0]
        s.next(); #expect(s.current == f[1])
        s.next(); #expect(s.current == f[2])
        s.next(); #expect(s.current == f[0])
    }

    @Test func previousGoesBack() throws {
        let (s, f) = try library(["1.mp4", "2.mp4", "3.mp4"])
        s.current = f[0]
        s.next(); s.next()
        s.previous(); #expect(s.current == f[1])
        s.previous(); #expect(s.current == f[0])
    }

    @Test func missingFilesAreSkipped() throws {
        let (s, f) = try library(["1.mp4", "2.mp4", "3.mp4"])
        try FileManager.default.removeItem(at: f[1])
        s.current = f[0]
        s.next()
        #expect(s.current == f[2])
        #expect(!s.rotationPool.contains(f[1]))
    }

    @Test func playlistLimitsRotation() throws {
        let (s, f) = try library(["1.mp4", "2.mp4", "3.mp4", "4.mp4"])
        let p = s.createPlaylist(name: "Two", urls: [f[3], f[1], f[3]])
        #expect(p.paths.count == 2) // duplicates dropped
        s.current = f[0]
        s.play(playlist: p.id)
        #expect(s.current == f[3]) // switched into the playlist
        s.next(); #expect(s.current == f[1])
        s.next(); #expect(s.current == f[3])
        s.deletePlaylist(p.id)
        #expect(s.activePlaylist == nil)
        #expect(s.rotationPool.count == 4)
    }

    @Test func shuffleNeverRepeatsTheSameWallpaper() throws {
        let (s, f) = try library(["1.mp4", "2.mp4", "3.mp4"])
        s.shuffle = true
        s.current = f[0]
        for _ in 0..<30 {
            let before = s.current
            s.next()
            #expect(s.current != before)
        }
    }

    @Test func rotatesOnlyWhenDue() throws {
        let (s, f) = try library(["1.mp4", "2.mp4"])
        s.current = f[0]
        s.rotateIfDue(now: Date().addingTimeInterval(3600))
        #expect(s.current == f[0]) // rotation off
        s.rotationMinutes = 15
        s.rotateIfDue(now: Date().addingTimeInterval(14 * 60))
        #expect(s.current == f[0])
        s.rotateIfDue(now: Date().addingTimeInterval(15 * 60 + 1))
        #expect(s.current == f[1])
    }

    @Test func displaysGetTheirOwnWallpaperOnlyWhenAsked() throws {
        let (s, f) = try library(["1.mp4", "2.mp4", "3.mp4"])
        s.current = f[1]
        #expect(s.wallpapers(forDisplays: 3) == [f[1], f[1], f[1]])
        s.displayMode = .independent
        #expect(s.wallpapers(forDisplays: 3) == [f[1], f[2], f[0]])
        #expect(s.wallpapers(forDisplays: 1) == [f[1]])
    }

    @Test func widgetScaleIsClampedRoundedAndForgottenAt100() {
        let w = WidgetStore.shared
        let id = WidgetID.builtIn(.clock)
        w.setScale(1.234, for: id); #expect(w.scale(for: id) == 1.23)
        w.setScale(9, for: id); #expect(w.scale(for: id) == WidgetStore.scaleRange.upperBound)
        w.setScale(0.1, for: id); #expect(w.scale(for: id) == WidgetStore.scaleRange.lowerBound)
        w.setScale(1.001, for: id)
        #expect(w.scale(for: id) == 1)
        #expect(w.scales[id.key] == nil)
    }

    @Test func removeWidgetTurnsItOffButKeepsIt() async {
        let w = WidgetStore.shared
        w.set(.clock, on: true)
        var custom = CustomWidget(); custom.on = true; custom.command = "date"
        w.saveCustom(custom)
        WidgetAction.remove(.builtIn(.clock))
        WidgetAction.remove(.custom(custom.id))
        await Task.yield(); try? await Task.sleep(for: .milliseconds(50))
        #expect(!w.isOn(.clock))
        #expect(w.custom(custom.id)?.on == false)
        #expect(w.custom(custom.id)?.command == "date") // still there to turn back on
        w.deleteCustom(custom.id)
    }

    @Test func widgetScalesAreSavedAsNumbers() {
        // Strings here once made every saved size get ignored.
        let w = WidgetStore.shared
        w.setScale(1.5, for: .builtIn(.stats))
        let saved = AppDefaults.store.dictionary(forKey: "widgetScales")
        #expect(saved?["stats"] as? Double == 1.5)
        w.setScale(1, for: .builtIn(.stats))
    }
}
