import Testing
import AppKit
@testable import LiveWallpaper

@Suite("AI replies and examples")
struct WidgetTemplateTests {
    @Test func readsAWidgetFromAFencedReply() throws {
        let reply = """
        Sure! First store your token:
        ```
        security add-generic-password -s jira -a me -w
        ```
        Here is the widget:
        ```json
        {"liveWallpaperWidget": 1, "name": "Jira", "symbol": "ticket", "command": "echo '{\\"value\\": 3}'", "interval": 290, "size": "Large"}
        ```
        """
        let w = try #require(WidgetTemplates.widget(fromAIReply: reply))
        #expect(w.name == "Jira")
        #expect(w.symbol == "ticket")
        #expect(w.command == #"echo '{"value": 3}'"#)
        #expect(w.interval == 300)          // snapped to the nearest allowed interval
        #expect(w.size == .large)
    }

    @Test func fallsBackToAnyObjectWithACommand() throws {
        let w = try #require(WidgetTemplates.widget(fromAIReply: #"{"name": "X", "command": "date"}"#))
        #expect(w.command == "date")
    }

    @Test func ignoresUnknownSymbolsAndSizes() throws {
        let w = try #require(WidgetTemplates.widget(fromAIReply:
            #"{"liveWallpaperWidget": 1, "command": "date", "symbol": "no.such.symbol", "size": "huge"}"#))
        #expect(w.symbol == CustomWidget().symbol)
        #expect(w.size == CustomWidget().size)
    }

    @Test(arguments: ["", "no json here", #"{"liveWallpaperWidget": 1, "command": "  "}"#, #"{"name": "x"}"#])
    func rejectsRepliesWithoutACommand(reply: String) {
        #expect(WidgetTemplates.widget(fromAIReply: reply) == nil)
    }

    @Test func braceInsideAStringDoesNotConfuseIt() throws {
        let w = try #require(WidgetTemplates.widget(fromAIReply:
            #"text { not json } then {"liveWallpaperWidget": 1, "command": "echo '}{'"}"#))
        #expect(w.command == "echo '}{'")
    }

    @Test func examplesAreValid() throws {
        #expect(!WidgetTemplates.examples.isEmpty)
        let allowed = Set(CustomWidget.intervals.map(\.0))
        for e in WidgetTemplates.examples {
            #expect(!e.command.isEmpty, "\(e.title)")
            #expect(allowed.contains(e.interval), "\(e.title) interval \(e.interval)")
            #expect(NSImage(systemSymbolName: e.symbol, accessibilityDescription: nil) != nil, "\(e.title) symbol \(e.symbol)")
            // Syntax check only: nothing is run.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-n", "-c", e.command]
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0, "\(e.title) has a zsh syntax error")
        }
    }

    @Test func aiPromptMentionsEveryOutputField() {
        let prompt = WidgetTemplates.aiPrompt
        for field in ["title", "value", "unit", "subtitle", "status", "progress", "items", "text", "link", "app", "liveWallpaperWidget"] {
            #expect(prompt.contains("\"\(field)\""), "prompt is missing \(field)")
        }
    }
}
