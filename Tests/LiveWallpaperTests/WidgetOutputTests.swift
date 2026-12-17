import Testing
import Foundation
@testable import LiveWallpaper

@Suite("Custom widget output")
struct WidgetOutputTests {
    @Test func plainTextIsShownAsText() {
        let o = WidgetOutput.parse("  hello\nworld \n")
        #expect(o.title == nil)
        #expect(o.text == "hello\nworld")
    }

    @Test func readsEveryJSONField() {
        let o = WidgetOutput.parse("""
        {"title": "Tickets", "value": 12, "unit": "open", "subtitle": "3 due", "status": "warn",
         "progress": 0.4, "text": "x", "link": "https://example.com/t",
         "items": [{"label": "P1", "value": 2, "status": "error"}, {"label": "P2"}]}
        """)
        #expect(o.title == "Tickets")
        #expect(o.value == "12")            // numbers become text
        #expect(o.unit == "open")
        #expect(o.subtitle == "3 due")
        #expect(o.status == .warn)
        #expect(o.progress == 0.4)
        #expect(o.text == "x")
        #expect(o.link?.absoluteString == "https://example.com/t")
        #expect(o.items.count == 2)
        #expect(o.items[0].label == "P1" && o.items[0].value == "2" && o.items[0].status == .error)
        #expect(o.items[1].value == nil)
    }

    @Test(arguments: [("ok", WidgetOutput.Status.ok), ("green", .ok), ("success", .ok),
                      ("warning", .warn), ("orange", .warn), ("yellow", .warn),
                      ("red", .error), ("failed", .error), ("critical", .error)])
    func statusWords(word: String, expected: WidgetOutput.Status) {
        #expect(WidgetOutput.parse(#"{"status": "\#(word)"}"#).status == expected)
    }

    @Test func unknownStatusIsIgnored() {
        #expect(WidgetOutput.parse(#"{"status": "purple"}"#).status == nil)
    }

    @Test(arguments: ["javascript:alert(1)", "file:///etc/passwd", "ftp://x.com", "not a url"])
    func onlyWebLinksAreAccepted(link: String) {
        #expect(WidgetOutput.parse(#"{"link": "\#(link)"}"#).link == nil)
    }

    @Test func itemsAreCappedAt20() {
        let items = (0..<30).map { #"{"label": "i\#($0)"}"# }.joined(separator: ",")
        #expect(WidgetOutput.parse(#"{"items": [\#(items)]}"#).items.count == 20)
    }

    @Test(arguments: ["Activity Monitor", "Activity Monitor.app", "com.apple.ActivityMonitor",
                      "/System/Applications/Utilities/Activity Monitor.app"])
    func appFieldFindsTheApp(name: String) {
        let app = WidgetOutput.parse(#"{"app": "\#(name)"}"#).app
        #expect(app?.lastPathComponent == "Activity Monitor.app")
    }

    @Test(arguments: ["No Such App 12345", "", "/tmp/nothing.app", "/bin/ls"])
    func unknownAppsAreIgnored(name: String) {
        #expect(WidgetOutput.parse(#"{"app": "\#(name)"}"#).app == nil)
    }

    @Test func linkAndAppCanBothBeSet() {
        let o = WidgetOutput.parse(#"{"link": "https://example.com", "app": "Terminal"}"#)
        #expect(o.link != nil)
        #expect(o.app?.lastPathComponent == "Terminal.app")
    }

    @Test func brokenJSONFallsBackToText() {
        let o = WidgetOutput.parse(#"{"title": "oops""#)
        #expect(o.title == nil)
        #expect(o.text != nil)
    }
}

@Suite("Custom widget commands")
struct CommandRunnerTests {
    @Test func runsACommandAndParsesItsOutput() async {
        let r = await CustomWidgetRunner.execute(#"echo '{"value": 42, "status": "ok"}'"#)
        #expect(r.error == nil)
        #expect(r.output.value == "42")
        #expect(r.output.status == .ok)
    }

    @Test func aFailingCommandReportsAnError() async {
        let r = await CustomWidgetRunner.execute("echo boom >&2; exit 3")
        #expect(r.error?.contains("boom") == true)
    }

    @Test func anEmptyCommandAsksForOne() async {
        let r = await CustomWidgetRunner.execute("   ")
        #expect(r.error != nil)
    }

    @Test func commandsKnowTheyRunInAWidget() async {
        let r = await CustomWidgetRunner.execute("echo $LIVE_WALLPAPER_WIDGET")
        #expect(r.output.text == "1")
    }
}
