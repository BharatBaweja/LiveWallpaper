import Testing
import Foundation
@testable import LiveWallpaper

@Suite("Use as Screen Saver")
@MainActor
struct ScreenSaverTests {
    static let ours = try! PropertyListSerialization.data(
        fromPropertyList: ["module": ["relative": "file:///Users/x/Library/Screen%20Savers/Live%20Wallpaper.saver"]],
        format: .binary, options: 0)
    static let aerial = try! PropertyListSerialization.data(fromPropertyList: ["assetID": "ABC"], format: .binary, options: 0)

    static func idle(_ provider: String, _ cfg: Data) -> [String: Any] {
        ["Content": ["Choices": [["Provider": provider, "Files": [String](), "Configuration": cfg]], "Shuffle": "$null"],
         "LastSet": Date(timeIntervalSince1970: 0), "LastUse": Date(timeIntervalSince1970: 0),
         "EncodedOptionValues": Data([1, 2, 3])]
    }

    /// A wallpaper store shaped like macOS's, with an aerial screen saver everywhere.
    static func store() -> [String: Any] {
        let aerialIdle = idle("com.apple.wallpaper.choice.aerials", aerial)
        let picture: [String: Any] = ["Content": ["Choices": [["Provider": "com.apple.wallpaper.choice.image"]]]]
        let node: [String: Any] = ["Type": "individual", "Desktop": picture, "Idle": aerialIdle]
        let noIdle: [String: Any] = ["Type": "individual", "Desktop": picture]
        return [
            "AllSpacesAndDisplays": "$null",
            "SystemDefault": node,
            "Displays": ["D1": node, "D2": noIdle],
            "Spaces": [
                "": ["Default": node, "Displays": ["D1": node]],
                "S1": ["Default": noIdle],
            ],
        ]
    }

    static func provider(_ node: Any?) -> String? {
        (((node as? [String: Any])?["Idle"] as? [String: Any])?["Content"] as? [String: Any])
            .flatMap { ($0["Choices"] as? [[String: Any]])?.first?["Provider"] as? String }
    }

    @Test func detectsTheCurrentChoice() {
        var root = Self.store()
        #expect(!ScreensaverSupport.saverSelected(in: root))
        root["SystemDefault"] = ["Idle": Self.idle(ScreensaverSupport.saverProvider, Self.ours)]
        #expect(ScreensaverSupport.saverSelected(in: root))
        // Another legacy screen saver isn't ours.
        let other = try! PropertyListSerialization.data(fromPropertyList: ["module": ["relative": "file:///Other.saver"]], format: .binary, options: 0)
        root["SystemDefault"] = ["Idle": Self.idle(ScreensaverSupport.saverProvider, other)]
        #expect(!ScreensaverSupport.saverSelected(in: root))
        #expect(!ScreensaverSupport.saverSelected(in: [:]))
    }

    @Test func setsItOnEveryDisplayAndSpace() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let out = ScreensaverSupport.settingSaver(in: Self.store(), configuration: Self.ours, now: now)
        #expect(ScreensaverSupport.saverSelected(in: out))
        let p = ScreensaverSupport.saverProvider
        let displays = try #require(out["Displays"] as? [String: Any])
        let spaces = try #require(out["Spaces"] as? [String: Any])
        let main = try #require(spaces[""] as? [String: Any])
        let s1 = try #require(spaces["S1"] as? [String: Any])
        for node in [out["SystemDefault"], displays["D1"], displays["D2"], main["Default"],
                     (main["Displays"] as? [String: Any])?["D1"], s1["Default"]] {
            #expect(Self.provider(node) == p)
        }
        let idle = try #require((out["SystemDefault"] as? [String: Any])?["Idle"] as? [String: Any])
        #expect(idle["LastSet"] as? Date == now)
        #expect(idle["LastUse"] as? Date == Date(timeIntervalSince1970: 0)) // kept
        // A node that had no screen saver yet gets the same options as the rest.
        let d2 = try #require((displays["D2"] as? [String: Any])?["Idle"] as? [String: Any])
        #expect(d2["EncodedOptionValues"] as? Data == Data([1, 2, 3]))
    }

    @Test func leavesDesktopPicturesAlone() throws {
        let before = Self.store()
        let out = ScreensaverSupport.settingSaver(in: before, configuration: Self.ours)
        let a = try #require((before["SystemDefault"] as? [String: Any])?["Desktop"] as? NSDictionary)
        let b = try #require((out["SystemDefault"] as? [String: Any])?["Desktop"] as? NSDictionary)
        #expect(a == b)
        #expect(out["AllSpacesAndDisplays"] as? String == "$null")
        #expect((out["SystemDefault"] as? [String: Any])?["Type"] as? String == "individual")
    }

    @Test func resultIsAValidPropertyList() throws {
        let out = ScreensaverSupport.settingSaver(in: Self.store(), configuration: Self.ours)
        let data = try PropertyListSerialization.data(fromPropertyList: out, format: .binary, options: 0)
        let back = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(ScreensaverSupport.saverSelected(in: back))
    }
}
