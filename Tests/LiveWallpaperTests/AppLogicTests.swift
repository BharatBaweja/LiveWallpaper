import Testing
import Foundation
@testable import LiveWallpaper

@Suite("Updates")
@MainActor
struct UpdaterTests {
    @Test(arguments: [("1.4.1", "1.4", true), ("1.4", "1.4.1", false), ("1.4", "1.4.0", false),
                      ("1.10", "1.9", true), ("2.0", "1.99.9", true), ("1.3", "1.3", false), ("1.4", "1.3.9", true)])
    func versionOrder(a: String, b: String, newer: Bool) {
        #expect(Updater.isNewer(a, than: b) == newer)
    }
}

@Suite("Command line")
struct RemoteCommandTests {
    @Test(arguments: [
        (["app", "--next"], "next"),
        (["app", "--previous"], "previous"),
        (["app", "--toggle-pause"], "toggle-pause"),
        (["app", "--speed", "0.5"], "speed:0.5"),
        (["app", "--transition", "cut"], "transition:cut"),
        (["app", "--display-mode", "span"], "display-mode:span"),
        (["app", "--open-widgets"], "open-widgets"),
        (["app", "--check-for-updates"], "check-for-updates"),
    ])
    func parsesSwitches(args: [String], command: String) {
        #expect(RemoteCommand.parse(args) == command)
    }

    @Test func noSwitchMeansNoCommand() {
        #expect(RemoteCommand.parse(["app"]) == nil)
        #expect(RemoteCommand.parse(["app", "--unknown"]) == nil)
    }
}

@Suite("Profile schedules")
struct ProfileScheduleTests {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    // 2026-12-14 is a Monday.
    func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func workHoursOnWeekdays() {
        var s = ProfileSchedule(); s.enabled = true // 9:00–18:00, Mon–Fri
        #expect(s.matches(date(14, 9), calendar: cal))
        #expect(s.matches(date(14, 17, 59), calendar: cal))
        #expect(!s.matches(date(14, 18), calendar: cal))
        #expect(!s.matches(date(14, 8, 59), calendar: cal))
        #expect(!s.matches(date(19, 12), calendar: cal)) // Saturday
    }

    @Test func overnightBelongsToTheDayItStarted() {
        var s = ProfileSchedule(); s.enabled = true; s.start = 22 * 60; s.end = 2 * 60; s.weekdays = [6] // Friday night
        #expect(s.matches(date(18, 23), calendar: cal))  // Friday 23:00
        #expect(s.matches(date(19, 1), calendar: cal))   // Saturday 01:00, still Friday night
        #expect(!s.matches(date(19, 3), calendar: cal))
        #expect(!s.matches(date(18, 1), calendar: cal))  // Friday 01:00 belongs to Thursday
    }

    @Test func disabledNeverMatches() {
        #expect(!ProfileSchedule().matches(date(14, 10), calendar: cal))
    }
}

@Suite("Saved settings still load")
struct CompatibilityTests {
    @Test func customWidgetFromEarlierVersions() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Build","symbol":"hammer","command":"echo ok","interval":300,"size":"medium","hideFromSharing":true,"on":true}"#
        let w = try JSONDecoder().decode(CustomWidget.self, from: Data(json.utf8))
        #expect(w.name == "Build" && w.on && w.size == .medium)
    }

    @Test func profileRoundTrips() throws {
        var p = Profile(name: "Work")
        p.widgets = ["clock", "custom.6F9619FF-8B86-D011-B42D-00C04FC964FF"]
        p.schedule.enabled = true
        let back = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(p))
        #expect(back == p)
    }

    @Test func playlistRoundTrips() throws {
        let p = Playlist(name: "Anime", paths: ["/a.mp4", "/b.mp4"])
        #expect(try JSONDecoder().decode(Playlist.self, from: JSONEncoder().encode(p)) == p)
    }

    @Test(arguments: [("a.mp4", MediaKind.video), ("b.MOV", .video), ("c.m4v", .video),
                      ("d.jpg", .image), ("e.PNG", .image), ("f.heic", .image), ("g.gif", .image)])
    func recognisesMedia(name: String, kind: MediaKind) {
        #expect(MediaKind.of(URL(fileURLWithPath: "/x/" + name)) == kind)
    }

    @Test func ignoresOtherFiles() {
        for n in ["a.txt", "b.pdf", "c", "d.zip"] { #expect(MediaKind.of(URL(fileURLWithPath: "/x/" + n)) == nil) }
    }
}
