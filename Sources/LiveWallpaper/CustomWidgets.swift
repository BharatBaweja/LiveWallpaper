import SwiftUI
import AppKit

// MARK: - Model

/// A widget the user makes: it runs a shell command on a schedule and shows what it prints.
/// The app itself never goes online; only the user's own command does, with the user's own access.
struct CustomWidget: Codable, Identifiable, Hashable {
    enum Size: String, Codable, CaseIterable, Identifiable {
        case small, medium, large
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var width: CGFloat {
            switch self {
            case .small: return 240
            case .medium: return 300
            case .large: return 380
            }
        }
    }

    var id = UUID()
    var name = "My Widget"
    var symbol = "terminal"
    var command = ""
    /// Seconds between runs.
    var interval = 300
    var size = Size.medium
    /// Keep the widget out of screen sharing, recordings and screenshots.
    var hideFromSharing = true
    var on = false

    static let intervals: [(Int, String)] = [
        (30, "30 seconds"), (60, "1 minute"), (300, "5 minutes"), (900, "15 minutes"),
        (1800, "30 minutes"), (3600, "1 hour"),
    ]
}

/// What a command printed, understood either as JSON (see the editor's help) or as plain text.
struct WidgetOutput: Equatable {
    enum Status: String { case ok, warn, error }

    struct Item: Equatable, Identifiable {
        let id: Int
        var label: String
        var value: String?
        var status: Status?
    }

    var title: String?
    var value: String?
    var unit: String?
    var subtitle: String?
    var status: Status?
    var progress: Double?
    var items: [Item] = []
    var text: String?
    var link: URL?
    var app: URL?

    /// An app by name ("Activity Monitor"), bundle id ("com.apple.ActivityMonitor") or path.
    static func appURL(_ name: String) -> URL? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let fm = FileManager.default
        if name.hasPrefix("/") || name.hasPrefix("~") {
            let path = (name as NSString).expandingTildeInPath
            return path.hasSuffix(".app") && fm.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        if name.contains("."), !name.contains(" "), !name.hasSuffix(".app"),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return url }
        let file = name.hasSuffix(".app") ? name : name + ".app"
        let dirs = ["/Applications", "/Applications/Utilities", "/System/Applications",
                    "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        return dirs.lazy.map { URL(fileURLWithPath: $0).appendingPathComponent(file) }
            .first { fm.fileExists(atPath: $0.path) }
    }

    static func parse(_ raw: String) -> WidgetOutput {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            var o = WidgetOutput()
            o.title = string(obj["title"])
            o.value = string(obj["value"])
            o.unit = string(obj["unit"])
            o.subtitle = string(obj["subtitle"])
            o.status = string(obj["status"]).flatMap(status)
            o.progress = (obj["progress"] as? NSNumber)?.doubleValue
            o.text = string(obj["text"])
            if let link = string(obj["link"]), let url = URL(string: link),
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") { o.link = url }
            o.app = string(obj["app"]).flatMap(appURL)
            if let items = obj["items"] as? [[String: Any]] {
                o.items = items.prefix(20).enumerated().compactMap { i, d in
                    guard let label = string(d["label"]) else { return nil }
                    return Item(id: i, label: label, value: string(d["value"]), status: string(d["status"]).flatMap(status))
                }
            }
            return o
        }
        var o = WidgetOutput()
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false).prefix(25)
        o.text = String(lines.joined(separator: "\n").prefix(3000))
        return o
    }

    private static func string(_ v: Any?) -> String? {
        switch v {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    private static func status(_ s: String) -> Status? {
        switch s.lowercased() {
        case "ok", "good", "green", "success": return .ok
        case "warn", "warning", "yellow", "orange": return .warn
        case "error", "bad", "red", "fail", "failed", "critical": return .error
        default: return nil
        }
    }

    static func color(_ s: Status?) -> Color {
        switch s {
        case .ok: return .green
        case .warn: return .orange
        case .error: return .red
        case nil: return .secondary
        }
    }
}

struct RunResult: Equatable {
    var date: Date
    var output: WidgetOutput
    /// nil when the command succeeded.
    var error: String?
}

// MARK: - Runner

/// Runs each visible custom widget's command on its schedule. Nothing runs for hidden widgets.
@MainActor
final class CustomWidgetRunner: ObservableObject {
    static let shared = CustomWidgetRunner()

    @Published private(set) var results: [UUID: RunResult] = [:]
    @Published private(set) var running: Set<UUID> = []
    private var timers: [UUID: (interval: Int, timer: Timer)] = [:]
    private let store = WidgetStore.shared

    /// Starts or stops schedules so only these widgets run.
    func setActive(_ ids: Set<UUID>) {
        for (id, t) in timers where !ids.contains(id) || store.custom(id)?.interval != t.interval {
            t.timer.invalidate()
            timers[id] = nil
        }
        for id in ids where timers[id] == nil {
            guard let w = store.custom(id) else { continue }
            let t = Timer(timeInterval: TimeInterval(max(w.interval, 10)), repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.run(id) }
            }
            t.tolerance = TimeInterval(w.interval) * 0.1
            RunLoop.main.add(t, forMode: .common)
            timers[id] = (w.interval, t)
            if results[id] == nil || w.command != lastCommand[id] { run(id) }
        }
    }

    private var lastCommand: [UUID: String] = [:]

    /// Runs a widget's command now and shows the result.
    func run(_ id: UUID) {
        guard let w = store.custom(id), !running.contains(id) else { return }
        running.insert(id)
        lastCommand[id] = w.command
        Task {
            let result = await Self.execute(w.command)
            running.remove(id)
            results[id] = result
        }
    }

    /// Runs a command once in the background: a login zsh, from the home folder, stopped after 30 seconds.
    nonisolated static func execute(_ command: String) async -> RunResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: executeSync(command))
            }
        }
    }

    private nonisolated static func executeSync(_ command: String) -> RunResult {
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return RunResult(date: Date(), output: WidgetOutput(), error: "No command yet. Edit the widget to add one.")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-c", command]
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var env = ProcessInfo.processInfo.environment
        env["LIVE_WALLPAPER_WIDGET"] = "1"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        // Collect output as it arrives: a stuck child can hold the pipes open forever,
        // so never block on reading them.
        let outBuf = Buffer(), errBuf = Buffer()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { outBuf.append(d, limit: 256 * 1024) }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { errBuf.append(d, limit: 4096) }
        }
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch {
            return RunResult(date: Date(), output: WidgetOutput(), error: error.localizedDescription)
        }
        var timedOut = false
        if exited.wait(timeout: .now() + 30) == .timedOut {
            timedOut = true
            killTree(p.processIdentifier)
            _ = exited.wait(timeout: .now() + 2)
        }
        Thread.sleep(forTimeInterval: 0.05) // let the last output drain
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        let outData = outBuf.data, errData = errBuf.data

        let stdout = String(decoding: outData, as: UTF8.self)
        let stderr = String(decoding: errData.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if timedOut {
            return RunResult(date: Date(), output: .parse(stdout),
                             error: "Stopped after 30 seconds. If it reads Desktop, Documents or Downloads, macOS may be waiting for you to allow access.")
        }
        if p.terminationStatus != 0 {
            let detail = stderr.isEmpty ? "" : "\n" + String(stderr.prefix(300))
            return RunResult(date: Date(), output: .parse(stdout), error: "Exited with code \(p.terminationStatus).\(detail)")
        }
        return RunResult(date: Date(), output: .parse(stdout), error: nil)
    }
}

/// Stops a process and everything it started.
private func killTree(_ pid: pid_t) {
    var children = [pid_t](repeating: 0, count: 256)
    let n = proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.size))
    if n > 0 { for c in children.prefix(Int(n)) where c > 0 { killTree(c) } }
    kill(pid, SIGKILL)
}

/// Output collected from a pipe on a background queue.
private final class Buffer: @unchecked Sendable {
    private var storage = Data()
    private let lock = NSLock()
    func append(_ d: Data, limit: Int) {
        lock.lock(); defer { lock.unlock() }
        if storage.count < limit { storage.append(d.prefix(limit - storage.count)) }
    }
    var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
}

// MARK: - Desktop widget

struct CustomWidgetView: View {
    @Environment(\.widgetScale) private var s
    let id: UUID
    @ObservedObject var store: WidgetStore
    @ObservedObject var runner: CustomWidgetRunner

    var body: some View {
        if let w = store.custom(id) {
            WidgetCard(width: w.size.width) {
                VStack(alignment: .leading, spacing: 10 * s) {
                    let result = runner.results[id]
                    WidgetHeader(symbol: w.symbol, title: result?.output.title ?? w.name) {
                        if let status = result?.output.status {
                            Circle().fill(WidgetOutput.color(status)).frame(width: 8 * s, height: 8 * s)
                        }
                    }
                    if let result {
                        CustomWidgetContent(result: result)
                    } else {
                        Text("Running…").font(.w(.callout, s)).foregroundStyle(.secondary)
                    }
                    footer(result)
                }
            }
        }
    }

    private func footer(_ result: RunResult?) -> some View {
        HStack(spacing: 6 * s) {
            if let result {
                Text("Updated \(result.date, style: .relative) ago")
                    .font(.w(.caption2, s)).foregroundStyle(.tertiary)
            }
            Spacer()
            if let out = result?.output, out.app != nil || out.link != nil {
                Button { WidgetAction.open(.custom(id)) } label: { Image(systemName: "arrow.up.right.square") }
                    .help(out.app.map { FileManager.default.displayName(atPath: $0.path) } ?? out.link?.absoluteString ?? "")
            }
            if runner.running.contains(id) {
                ProgressView().controlSize(.mini)
            } else {
                Button { runner.run(id) } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh now")
            }
        }
        .buttonStyle(.borderless)
        .font(.w(.caption, s))
        .foregroundStyle(.secondary)
    }
}

/// The body of a custom widget: a big value, a list, plain text and any error.
struct CustomWidgetContent: View {
    @Environment(\.widgetScale) private var s
    let result: RunResult

    var body: some View {
        let o = result.output
        VStack(alignment: .leading, spacing: 8 * s) {
            if let value = o.value {
                HStack(alignment: .firstTextBaseline, spacing: 6 * s) {
                    Text(value)
                        .font(.system(size: 44 * s, weight: .thin, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .foregroundStyle(o.status == nil ? Color.primary : WidgetOutput.color(o.status))
                    if let unit = o.unit { Text(unit).font(.w(.title3, s)).foregroundStyle(.secondary) }
                }
            }
            if let subtitle = o.subtitle {
                Text(subtitle).font(.w(.callout, s)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let progress = o.progress {
                WidgetBar(value: progress, tint: o.status == nil ? .accentColor : WidgetOutput.color(o.status))
            }
            if !o.items.isEmpty {
                VStack(alignment: .leading, spacing: 6 * s) {
                    ForEach(o.items) { item in
                        HStack(spacing: 8 * s) {
                            if let status = item.status {
                                Circle().fill(WidgetOutput.color(status)).frame(width: 7 * s, height: 7 * s)
                            }
                            Text(item.label).lineLimit(1)
                            Spacer(minLength: 8 * s)
                            if let v = item.value {
                                Text(v).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                            }
                        }
                        .font(.w(.callout, s))
                    }
                }
            }
            if let text = o.text, !text.isEmpty {
                Text(text)
                    .font(.w(.callout, s, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let error = result.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.w(.caption, s))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if o == WidgetOutput() || (o.text?.isEmpty == true && o.value == nil && o.items.isEmpty) {
                Text("The command printed nothing.").font(.w(.callout, s)).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Editor

@MainActor
final class CustomWidgetDraft: ObservableObject, Identifiable {
    let id = UUID()
    let isNew: Bool
    @Published var widget: CustomWidget
    @Published var test: RunResult?
    @Published var testing = false
    @Published var showHelp = false
    /// Feedback for the AI buttons.
    @Published var aiMessage: String?
    @Published var aiFailed = false

    init(_ widget: CustomWidget, isNew: Bool) {
        self.widget = widget
        self.isNew = isNew
        showHelp = isNew
    }

    func copyAIPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(WidgetTemplates.aiPrompt, forType: .string)
        aiFailed = false
        aiMessage = "Copied. Paste it into ChatGPT, Claude or any assistant and answer the questions at the end. Then copy its whole reply and paste it into Command below."
    }

    /// Pastes the clipboard into the command box.
    func pasteCommand() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            aiFailed = true
            aiMessage = "The clipboard is empty."
            return
        }
        widget.command = text
    }

    /// Called whenever the command text changes. A pasted AI reply (with its widget JSON)
    /// fills in the whole widget; anything else is left as the command.
    func commandChanged() {
        guard widget.command.contains("liveWallpaperWidget") else { return }
        guard var w = WidgetTemplates.widget(fromAIReply: widget.command) else {
            aiFailed = true
            aiMessage = "That looks like an AI reply, but its widget JSON is incomplete. Copy the whole reply again, including the json block."
            return
        }
        w.id = widget.id
        w.on = widget.on
        w.hideFromSharing = widget.hideFromSharing
        widget = w
        aiFailed = false
        aiMessage = "Filled in from the AI’s reply: name, icon, command, refresh and width. Testing it now."
        test = nil
        runTest()
    }

    func apply(_ ex: WidgetTemplates.Example) {
        widget.command = ex.command
        widget.interval = ex.interval
        if isNew || widget.name == "My Widget" {
            widget.name = ex.name
            widget.symbol = ex.symbol
        }
        test = nil
    }

    func runTest() {
        testing = true
        let command = widget.command
        Task {
            let r = await CustomWidgetRunner.execute(command)
            test = r
            testing = false
        }
    }
}

struct CustomWidgetEditor: View {
    @ObservedObject var draft: CustomWidgetDraft
    let onDone: (CustomWidget?) -> Void

    private static let symbols = ["terminal", "chart.bar", "chart.line.uptrend.xyaxis", "server.rack", "ticket",
                                  "person.2", "bell", "cloud", "building.2", "checkmark.seal", "exclamationmark.triangle",
                                  "calendar", "envelope", "dollarsign.circle", "cpu", "network"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.isNew ? "New Custom Widget" : "Edit Custom Widget").font(.title2.bold()).padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    aiRow
                    form
                    testArea
                    help
                }
                .padding(16)
            }
            Divider()
            HStack {
                Menu("Start from Example") {
                    ForEach(WidgetTemplates.examples, id: \.title) { ex in
                        Button(ex.title) { draft.apply(ex) }
                    }
                }
                .fixedSize()
                Spacer()
                Button("Cancel") { onDone(nil) }.keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Add to Desktop" : "Save") {
                    var w = draft.widget
                    w.name = w.name.trimmingCharacters(in: .whitespaces).isEmpty ? "My Widget" : w.name
                    if draft.isNew { w.on = true }
                    onDone(w)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.widget.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(12)
        }
        .frame(width: 600, height: 640)
    }

    private var aiRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.purple)
                Text("Let an AI assistant write it").font(.headline)
                Spacer()
                Button { draft.copyAIPrompt() } label: { Label("Copy AI Prompt", systemImage: "doc.on.doc") }
            }
            Text(draft.aiMessage ?? "Copy the prompt into ChatGPT, Claude or any assistant and answer its few questions. Paste its whole reply into Command below and everything is filled in.")
                .font(.caption)
                .foregroundStyle(draft.aiFailed ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.purple.opacity(0.08)))
    }

    private var form: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                Text("Name").gridColumnAlignment(.trailing)
                TextField("Open tickets", text: $draft.widget.name)
            }
            GridRow {
                Text("Icon")
                HStack(spacing: 4) {
                    ForEach(Self.symbols, id: \.self) { s in
                        Button { draft.widget.symbol = s } label: {
                            Image(systemName: s).frame(width: 24, height: 22)
                                .background(RoundedRectangle(cornerRadius: 5)
                                    .fill(draft.widget.symbol == s ? Color.accentColor.opacity(0.3) : .clear))
                        }
                        .buttonStyle(.plain)
                        .help(s)
                    }
                }
            }
            GridRow(alignment: .top) {
                Text("Command")
                VStack(alignment: .leading, spacing: 4) {
                    TextEditor(text: $draft.widget.command)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 110)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
                        .onChange(of: draft.widget.command) { _ in draft.commandChanged() }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Button { draft.pasteCommand() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                            .controlSize(.small)
                            .help("Paste a command, or an AI assistant’s whole reply (⌘V works too)")
                        Text("A command, or the AI’s whole reply. Runs in zsh from your home folder, as you.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            GridRow {
                Text("Refresh")
                Picker("", selection: $draft.widget.interval) {
                    ForEach(CustomWidget.intervals, id: \.0) { Text("Every \($0.1)").tag($0.0) }
                }
                .labelsHidden().fixedSize()
            }
            GridRow {
                Text("Width")
                Picker("", selection: $draft.widget.size) {
                    ForEach(CustomWidget.Size.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            }
            GridRow {
                Text("")
                Toggle("Hide from screen sharing, recordings and screenshots", isOn: $draft.widget.hideFromSharing)
            }
        }
    }

    private var testArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { draft.runTest() } label: { Label("Run Test", systemImage: "play.fill") }
                    .disabled(draft.testing || draft.widget.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if draft.testing { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let test = draft.test {
                WidgetCard(width: draft.widget.size.width) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: draft.widget.symbol).foregroundStyle(.secondary)
                            Text(test.output.title ?? draft.widget.name).font(.headline)
                            Spacer()
                        }
                        CustomWidgetContent(result: test)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 20).fill(Color.black.opacity(0.55)))
            }
        }
    }

    private var help: some View {
        DisclosureGroup("What the command can print", isExpanded: $draft.showHelp) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Plain text is shown as it is. For a richer widget, print one JSON object; every field is optional:")
                    .fixedSize(horizontal: false, vertical: true)
                Text(Self.formatHelp)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
                Text("status can be ok, warn or error (green, orange, red). Keep passwords and tokens out of the command: read them from the Keychain, for example `security find-generic-password -s my-service -w`. The examples use jq, built into macOS 15 and later. Commands that read Desktop, Documents or Downloads make macOS ask you to allow Live Wallpaper first.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.top, 6)
        }
    }

    private static let formatHelp = """
    {
      "title": "Open tickets",        // replaces the widget name
      "value": 12, "unit": "open",    // a big number
      "subtitle": "3 due today",
      "status": "warn",
      "progress": 0.4,                // 0 to 1
      "items": [ {"label": "P1", "value": 2, "status": "error"} ],
      "text": "any extra lines",
      "link": "https://…",            // opened when you click the widget
      "app": "Activity Monitor"       // or open an app (name or bundle id)
    }
    """
}

// MARK: - Gallery section

struct CustomWidgetsSection: View {
    @ObservedObject var widgets: WidgetStore
    @ObservedObject var runner: CustomWidgetRunner
    @ObservedObject var ui: LibraryUI

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Custom Widgets").font(.title3.bold())
                    Text("Show anything a command or script can print: internal dashboards, build status, tickets.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { ui.customEditor = CustomWidgetDraft(CustomWidget(), isNew: true) } label: {
                    Label("New Widget…", systemImage: "plus")
                }
            }
            if widgets.customWidgets.isEmpty {
                Text("No custom widgets yet.").foregroundStyle(.secondary).padding(.vertical, 4)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                ForEach(widgets.customWidgets) { w in card(w) }
            }
        }
    }

    private func card(_ w: CustomWidget) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: w.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 11).fill(
                        LinearGradient(colors: [.purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(w.name).font(.headline)
                    Text(w.command.split(separator: "\n").first.map(String.init) ?? "")
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                    Text("Every \(CustomWidget.intervals.first { $0.0 == w.interval }?.1 ?? "\(w.interval) s")\(w.hideFromSharing ? " · hidden when sharing" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { w.on },
                    set: { widgets.setCustom(w.id, on: $0); if $0 { widgets.hidden = false } }))
                    .toggleStyle(.switch).labelsHidden()
                    .help(w.on ? "Remove from desktop" : "Add to desktop")
            }
            if w.on, let error = runner.results[w.id]?.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
            if w.on { WidgetSizeRow(id: .custom(w.id), widgets: widgets) }
            Divider()
            HStack {
                Button("Edit…") { ui.customEditor = CustomWidgetDraft(w, isNew: false) }
                Button("Duplicate") {
                    var copy = w
                    copy.id = UUID()
                    copy.name += " copy"
                    copy.on = false
                    widgets.saveCustom(copy)
                }
                if w.on { Button("Refresh") { runner.run(w.id) } }
                Spacer()
                Button("Delete", role: .destructive) { confirmDelete(w) }
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(w.on ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.2), lineWidth: w.on ? 2 : 1))
    }

    private func confirmDelete(_ w: CustomWidget) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(w.name)”?"
        alert.informativeText = "The widget and its command are removed. This can’t be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { widgets.deleteCustom(w.id) }
    }
}
