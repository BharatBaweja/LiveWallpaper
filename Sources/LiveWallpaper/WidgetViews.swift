import SwiftUI

// MARK: - Shared chrome

/// Frosted glass that blurs the live wallpaper behind the widget.
struct GlassBackground: NSViewRepresentable {
    var cornerRadius: CGFloat = 20

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.masksToBounds = true
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.layer?.cornerRadius = cornerRadius
    }
}

/// Dragging this area moves the widget's window.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        /// Drag moves the widget; a click opens it; a double-click shows the resize box.
        override func mouseDown(with event: NSEvent) {
            guard let panel = window as? WidgetPanel else { return }
            if event.clickCount >= 2 {
                WidgetClick.clicked(panel.id, count: 2)
                return
            }
            let start = NSEvent.mouseLocation
            let origin = panel.frame.origin
            var dragging = false
            while let e = panel.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), e.type != .leftMouseUp {
                let p = NSEvent.mouseLocation
                if !dragging, hypot(p.x - start.x, p.y - start.y) > 3 { dragging = true }
                if dragging { panel.setFrameOrigin(NSPoint(x: origin.x + p.x - start.x, y: origin.y + p.y - start.y)) }
            }
            // Wait out a possible second click before opening.
            if !dragging { WidgetClick.clicked(panel.id, count: 1, delayed: true) }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct WidgetCard<Content: View>: View {
    @Environment(\.widgetScale) private var s
    let width: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16 * s)
            .frame(width: width * s, alignment: .leading)
            .background(GlassBackground(cornerRadius: 20 * s))
            .font(.w(.body, s)) // the default size for text and symbols inside
            .overlay(RoundedRectangle(cornerRadius: 20 * s).stroke(Color.white.opacity(0.12), lineWidth: 1 * s))
            .environment(\.colorScheme, .dark)
    }
}

/// Header row used by interactive widgets; it doubles as the drag handle.
struct WidgetHeader<Trailing: View>: View {
    @Environment(\.widgetScale) private var s
    let symbol: String
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6 * s) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(title).font(.w(.headline, s))
            Spacer()
            trailing.font(.w(.caption, s)).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .overlay(WindowDragArea()) // the header has no controls, so it is the drag handle
        .help("Drag to move")
    }
}

/// A widget, drawn at its zoom (fonts, spacing and sizes are multiplied, so text stays
/// sharp). The window is told the widget's size whenever it changes.
struct WidgetRoot: View {
    let id: WidgetID
    var onNaturalSize: (CGSize) -> Void = { _ in }
    @ObservedObject var store: WidgetStore = .shared

    var body: some View {
        Group {
            switch id {
            case .builtIn(let kind): BuiltInWidget(kind: kind)
            case .custom(let u): CustomWidgetView(id: u, store: .shared, runner: .shared)
            }
        }
        .environment(\.widgetScale, store.scale(for: id))
        .fixedSize()
        .background(GeometryReader { g in
            Color.clear
                .onAppear { onNaturalSize(g.size) }
                .onChange(of: g.size) { size in onNaturalSize(size) }
        })
        // Controls inside the widget take their own clicks first.
        .gesture(TapGesture(count: 2).onEnded { WidgetClick.clicked(id, count: 2) }
            .exclusively(before: TapGesture().onEnded { WidgetClick.clicked(id, count: 1) }))
        .contextMenu {
            if let title = WidgetAction.title(for: id) {
                Button(title) { WidgetAction.open(id) }
            }
            if case .custom(let u) = id {
                Button("Refresh Now") { CustomWidgetRunner.shared.run(u) }
            }
            Divider()
            Button("Resize") { WidgetSelection.shared.select(id) }
            Button("Actual Size") { store.setScale(1, for: id) }
                .disabled(store.scale(for: id) == 1)
            Divider()
            Button("Remove Widget") { WidgetAction.remove(id) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A click on a widget opens what it shows; a double-click shows its resize box.
@MainActor
enum WidgetClick {
    private static var pending: DispatchWorkItem?

    /// `delayed`: the caller can't tell a single click from the start of a double-click,
    /// so wait for the double-click interval before opening.
    static func clicked(_ id: WidgetID, count: Int, delayed: Bool = false) {
        pending?.cancel()
        pending = nil
        if count >= 2 {
            WidgetSelection.shared.select(id)
            return
        }
        // While its resize box is showing, a click doesn't open the widget.
        guard WidgetSelection.shared.selected != id, WidgetAction.title(for: id) != nil else { return }
        guard delayed else { WidgetAction.open(id); return }
        let work = DispatchWorkItem { MainActor.assumeIsolated { WidgetAction.open(id) } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }
}

/// What clicking a widget opens.
@MainActor
enum WidgetAction {
    /// The menu title for the widget's action, or nil if clicking it opens nothing.
    static func title(for id: WidgetID) -> String? {
        switch id {
        case .builtIn(.clock): return clockApp == nil ? "Open Date & Time Settings" : "Open Clock"
        case .builtIn(.stats): return "Open Activity Monitor"
        case .builtIn(.nowPlaying): return "Open \(NowPlaying.shared.track?.app ?? "Player")"
        case .builtIn(.countdown): return "Edit Countdown…"
        case .builtIn: return nil
        case .custom(let u):
            guard let out = CustomWidgetRunner.shared.results[u]?.output else { return nil }
            if let app = out.app { return "Open \(FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""))" }
            if let link = out.link { return "Open \(link.host ?? "Link")" }
            return nil
        }
    }

    static func open(_ id: WidgetID) {
        let ws = NSWorkspace.shared
        switch id {
        case .builtIn(.clock):
            if let url = clockApp { ws.openApplication(at: url, configuration: .init()) }
            else if let url = URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension") { ws.open(url) }
        case .builtIn(.stats):
            if let url = ws.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                ws.openApplication(at: url, configuration: .init())
            }
        case .builtIn(.nowPlaying): NowPlaying.shared.openPlayer()
        case .builtIn(.countdown): (NSApp.delegate as? AppDelegate)?.showWidgets()
        case .builtIn: break
        case .custom(let u):
            guard let out = CustomWidgetRunner.shared.results[u]?.output else { return }
            if let app = out.app { ws.openApplication(at: app, configuration: .init()) }
            else if let link = out.link { ws.open(link) }
        }
    }

    /// Takes the widget off the desktop. It stays in the Widgets window (a custom widget
    /// keeps its command), so it can be turned back on there.
    static func remove(_ id: WidgetID) {
        if WidgetSelection.shared.selected == id { WidgetSelection.shared.select(nil) }
        // After the menu closes: its window is about to go away.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                switch id {
                case .builtIn(let kind): WidgetStore.shared.set(kind, on: false)
                case .custom(let u): WidgetStore.shared.setCustom(u, on: false)
                }
            }
        }
    }

    private static var clockApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.clock") }
}

/// Which widget on the desktop shows its resize box. Clicking anywhere else, or Esc, clears it.
@MainActor
final class WidgetSelection: ObservableObject {
    static let shared = WidgetSelection()
    @Published private(set) var selected: WidgetID?
    private var monitors: [Any] = []

    func select(_ id: WidgetID?) {
        guard selected != id else { return }
        selected = id
        if id == nil {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
        } else if monitors.isEmpty {
            // A click in another app or on the desktop.
            if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { _ in
                MainActor.assumeIsolated { WidgetSelection.shared.select(nil) }
            }) { monitors.append(m) }
            // A click in one of this app's other windows, or Esc.
            if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: { event in
                MainActor.assumeIsolated {
                    let sel = WidgetSelection.shared
                    guard let current = sel.selected else { return event }
                    if event.type == .keyDown {
                        if event.keyCode == 53 { sel.select(nil); return nil } // Esc
                        return event
                    }
                    if (event.window as? WidgetPanel)?.id != current { sel.select(nil) }
                    return event
                }
            }) { monitors.append(m) }
        }
    }
}

private struct BuiltInWidget: View {
    let kind: WidgetKind

    var body: some View {
        switch kind {
        case .clock: ClockWidget(store: .shared)
        case .todo: TodoWidget(store: .shared)
        case .focus: FocusWidget(timer: .shared, store: .shared)
        case .stats: StatsWidget(stats: .shared)
        case .nowPlaying: NowPlayingWidget(player: .shared)
        case .launcher: LauncherWidget(store: .shared)
        case .countdown: CountdownWidget(store: .shared)
        }
    }
}

// MARK: - Clock

struct ClockWidget: View {
    @Environment(\.widgetScale) private var s
    @ObservedObject var store: WidgetStore

    var body: some View {
        WidgetCard(width: 300) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 4 * s) {
                    Text(context.date, format: timeStyle(seconds: store.clockShowSeconds))
                        .font(.system(size: 58 * s, weight: .thin, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide))
                        .font(.w(.title3, s))
                        .foregroundStyle(.secondary)
                    if let tz = TimeZone(identifier: store.secondTimeZone), !store.secondTimeZone.isEmpty {
                        Divider().padding(.vertical, 4 * s)
                        HStack {
                            Image(systemName: "globe").foregroundStyle(.secondary)
                            Text(Self.cityName(tz))
                            Spacer()
                            Text(context.date, format: zoned(.dateTime.weekday(.abbreviated).hour().minute(), tz))
                                .monospacedDigit()
                        }
                        .font(.w(.callout, s))
                    }
                }
            }
        }
        .overlay(WindowDragArea()) // the clock has no controls, so drag it from anywhere
    }

    private func timeStyle(seconds: Bool) -> Date.FormatStyle {
        seconds ? .dateTime.hour().minute().second() : .dateTime.hour().minute()
    }

    private func zoned(_ style: Date.FormatStyle, _ tz: TimeZone) -> Date.FormatStyle {
        var s = style
        s.timeZone = tz
        return s
    }

    static func cityName(_ tz: TimeZone) -> String {
        (tz.identifier.split(separator: "/").last.map(String.init) ?? tz.identifier)
            .replacingOccurrences(of: "_", with: " ")
    }
}

// MARK: - To-do

struct TodoWidget: View {
    @Environment(\.widgetScale) private var s
    @ObservedObject var store: WidgetStore

    var body: some View {
        WidgetCard(width: 290) {
            VStack(alignment: .leading, spacing: 10 * s) {
                WidgetHeader(symbol: "checklist", title: "To-Do") {
                    let left = store.todos.filter { !$0.done }.count
                    Text(store.todos.isEmpty ? "" : "\(left) left")
                }

                TextField("Add a task and press Return", text: $store.newTodo)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8 * s).padding(.vertical, 6 * s)
                    .background(RoundedRectangle(cornerRadius: 8 * s).fill(Color.white.opacity(0.08)))
                    .onSubmit { store.addTodo() }

                if store.todos.isEmpty {
                    Text("All clear").foregroundStyle(.secondary).font(.w(.callout, s))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6 * s) {
                            ForEach(store.todos) { item in
                                HStack(alignment: .firstTextBaseline, spacing: 8 * s) {
                                    Button { store.toggleTodo(item.id) } label: {
                                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(item.done ? Color.accentColor : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                    Text(item.text)
                                        .strikethrough(item.done)
                                        .foregroundStyle(item.done ? .secondary : .primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4 * s)
                                    Button { store.deleteTodo(item.id) } label: {
                                        Image(systemName: "xmark").font(.w(.caption2, s))
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.tertiary)
                                    .help("Delete")
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 280 * s)
                    .fixedSize(horizontal: false, vertical: true)

                    if store.todos.contains(where: \.done) {
                        Button("Clear completed") { store.clearDoneTodos() }
                            .buttonStyle(.plain).font(.w(.caption, s)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - Focus timer

struct FocusWidget: View {
    @Environment(\.widgetScale) private var s
    @ObservedObject var timer: FocusTimer
    @ObservedObject var store: WidgetStore

    var body: some View {
        WidgetCard(width: 240) {
            VStack(spacing: 12 * s) {
                WidgetHeader(symbol: timer.phase == .focus ? "brain.head.profile" : "cup.and.saucer.fill",
                             title: timer.phase == .focus ? "Focus" : "Break") {
                    Text("\(timer.sessionsToday) today")
                }

                ZStack {
                    Circle().stroke(Color.white.opacity(0.12), lineWidth: 8 * s)
                    Circle()
                        .trim(from: 0, to: timer.progress)
                        .stroke(tint, style: StrokeStyle(lineWidth: 8 * s, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.5), value: timer.progress)
                    VStack(spacing: 2 * s) {
                        Text(Self.format(timer.remaining))
                            .font(.system(size: 38 * s, weight: .light, design: .rounded))
                            .monospacedDigit()
                        Text(timer.running ? "running" : (timer.pausedRemaining != nil ? "paused" : "ready"))
                            .font(.w(.caption, s)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 150 * s, height: 150 * s)

                HStack(spacing: 22 * s) {
                    Button { timer.reset() } label: { Image(systemName: "arrow.counterclockwise") }
                        .help("Reset")
                    Button { timer.toggle() } label: {
                        Image(systemName: timer.running ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 38 * s))
                            .foregroundStyle(tint)
                    }
                    .help(timer.running ? "Pause" : "Start")
                    Button { timer.skip() } label: { Image(systemName: "forward.end.fill") }
                        .help(timer.phase == .focus ? "Skip to break" : "Skip to focus")
                }
                .buttonStyle(.plain)
                .font(.w(.title3, s))
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var tint: Color { timer.phase == .focus ? .orange : .green }

    static func format(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - System stats

struct StatsWidget: View {
    @Environment(\.widgetScale) private var s
    @ObservedObject var stats: SystemStats

    var body: some View {
        WidgetCard(width: 260) {
            VStack(alignment: .leading, spacing: 12 * s) {
                WidgetHeader(symbol: "gauge.with.dots.needle.33percent", title: "System") { EmptyView() }
                row("CPU", symbol: "cpu", value: stats.cpu, detail: "\(Int(stats.cpu * 100))%")
                row("Memory", symbol: "memorychip",
                    value: Double(stats.memoryUsed) / Double(max(stats.memoryTotal, 1)),
                    detail: "\(gb(Int64(stats.memoryUsed))) of \(gb(Int64(stats.memoryTotal)))")
                if stats.diskTotal > 0 {
                    row("Disk", symbol: "internaldrive",
                        value: 1 - Double(stats.diskFree) / Double(stats.diskTotal),
                        detail: "\(gb(stats.diskFree)) free")
                }
                if let battery = stats.battery {
                    row("Battery", symbol: stats.charging ? "battery.100.bolt" : "battery.75",
                        value: Double(battery) / 100,
                        detail: "\(battery)%\(stats.charging ? " · charging" : "")")
                }
            }
        }
        .overlay(WindowDragArea()) // no controls: drag from anywhere
    }

    private func row(_ label: String, symbol: String, value: Double, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4 * s) {
            HStack {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18 * s)
                Text(label)
                Spacer()
                Text(detail).font(.w(.caption, s)).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.w(.callout, s))
            WidgetBar(value: value, tint: value > 0.85 ? .red : value > 0.6 ? .orange : .accentColor)
        }
    }

    private func gb(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }
}

// MARK: - Now playing

struct NowPlayingWidget: View {
    @Environment(\.widgetScale) private var s
    @ObservedObject var player: NowPlaying

    var body: some View {
        WidgetCard(width: 300) {
            VStack(alignment: .leading, spacing: 10 * s) {
                WidgetHeader(symbol: "music.note", title: "Now Playing") {
                    Text(player.track?.app ?? "")
                }
                if let t = player.track {
                    HStack(spacing: 12 * s) {
                        Image(nsImage: Self.icon(t.bundleID))
                            .resizable().frame(width: 52 * s, height: 52 * s)
                            .onTapGesture { player.openPlayer() }
                            .help("Open \(t.app)")
                        VStack(alignment: .leading, spacing: 2 * s) {
                            Text(t.title).font(.w(.headline, s)).lineLimit(1)
                            Text(t.artist).font(.w(.callout, s)).foregroundStyle(.secondary).lineLimit(1)
                            Text(t.album).font(.w(.caption, s)).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    if t.duration > 0 {
                        VStack(spacing: 2 * s) {
                            WidgetBar(value: min(t.position / t.duration, 1), tint: .white.opacity(0.75))
                            HStack {
                                Text(FocusWidget.format(t.position))
                                Spacer()
                                Text(FocusWidget.format(t.duration))
                            }
                            .font(.w(.caption2, s)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    HStack(spacing: 28 * s) {
                        Spacer()
                        Button { player.previousTrack() } label: { Image(systemName: "backward.fill") }
                        Button { player.playPause() } label: {
                            Image(systemName: t.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 34 * s))
                        }
                        Button { player.nextTrack() } label: { Image(systemName: "forward.fill") }
                        Spacer()
                    }
                    .buttonStyle(.plain)
                    .font(.w(.title3, s))
                } else if let blocked = player.blockedApp {
                    Text("Allow Live Wallpaper to control \(blocked) in System Settings › Privacy & Security › Automation.")
                        .font(.w(.callout, s)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack {
                        Text(player.runningPlayer == nil ? "Open Spotify or Music to see what’s playing."
                                                         : "Nothing playing in \(player.runningPlayer!).")
                            .font(.w(.callout, s)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Open") { player.openPlayer() }
                    }
                }
            }
        }
    }

    static func icon(_ bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "music.note", accessibilityDescription: nil) ?? NSImage()
    }
}

// MARK: - App launcher

struct LauncherWidget: View {
    @Environment(\.widgetScale) private var s
    @ObservedObject var store: WidgetStore
    private var columns: [GridItem] { Array(repeating: GridItem(.fixed(56 * s), spacing: 12 * s), count: 4) }

    var body: some View {
        WidgetCard(width: 300) {
            VStack(alignment: .leading, spacing: 10 * s) {
                WidgetHeader(symbol: "square.grid.2x2", title: "Apps") { EmptyView() }
                if store.launcherApps.isEmpty {
                    Text("Add apps in Library › Widgets › App Launcher.")
                        .font(.w(.callout, s)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    LazyVGrid(columns: columns, spacing: 12 * s) {
                        ForEach(store.launcherApps, id: \.self) { path in
                            Button {
                                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
                            } label: {
                                VStack(spacing: 4 * s) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                        .resizable().frame(width: 44 * s, height: 44 * s)
                                    Text(Self.name(path)).font(.w(.caption2, s)).lineLimit(1)
                                }
                                .frame(width: 56 * s)
                            }
                            .buttonStyle(.plain)
                            .help("Open \(Self.name(path))")
                        }
                    }
                }
            }
        }
    }

    static func name(_ path: String) -> String {
        FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
    }
}

// MARK: - Countdown

struct CountdownWidget: View {
    @Environment(\.widgetScale) private var s
    @ObservedObject var store: WidgetStore

    var body: some View {
        WidgetCard(width: 240) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let (value, unit) = Self.remaining(to: store.countdownDate, from: context.date)
                VStack(alignment: .leading, spacing: 4 * s) {
                    HStack(spacing: 6 * s) {
                        Image(systemName: "calendar.badge.clock").foregroundStyle(.secondary)
                        Text(store.countdownTitle.isEmpty ? "Countdown" : store.countdownTitle)
                            .font(.w(.headline, s)).lineLimit(1)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6 * s) {
                        Text(value).font(.system(size: 52 * s, weight: .thin, design: .rounded)).monospacedDigit()
                        Text(unit).font(.w(.title3, s)).foregroundStyle(.secondary)
                    }
                    Text(store.countdownDate, format: .dateTime.weekday(.abbreviated).day().month(.wide).year())
                        .font(.w(.callout, s)).foregroundStyle(.secondary)
                }
            }
        }
        .overlay(WindowDragArea()) // no controls: drag from anywhere
    }

    static func remaining(to target: Date, from now: Date) -> (String, String) {
        let seconds = target.timeIntervalSince(now)
        if seconds <= 0 { return ("Today", "") }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now),
                                                   to: Calendar.current.startOfDay(for: target)).day ?? 0
        if days >= 1 { return ("\(days)", days == 1 ? "day" : "days") }
        let hours = Int(seconds / 3600)
        if hours >= 1 { return ("\(hours)", hours == 1 ? "hour" : "hours") }
        let minutes = max(1, Int(seconds / 60))
        return ("\(minutes)", minutes == 1 ? "minute" : "minutes")
    }
}

// MARK: - Scaling

private struct WidgetScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    /// How big the widget is drawn (1 = normal). Widgets lay themselves out at that size,
    /// so text is drawn sharp at the size it appears rather than magnified.
    var widgetScale: CGFloat {
        get { self[WidgetScaleKey.self] }
        set { self[WidgetScaleKey.self] = newValue }
    }
}

extension Font {
    /// A macOS text style at a scale (the sizes macOS uses for those styles).
    static func w(_ style: Font.TextStyle, _ scale: CGFloat, design: Font.Design = .default) -> Font {
        let (size, weight): (CGFloat, Font.Weight) = switch style {
            case .largeTitle: (26, .regular)
            case .title: (22, .regular)
            case .title2: (17, .regular)
            case .title3: (15, .regular)
            case .headline: (13, .bold)
            case .subheadline: (11, .regular)
            case .callout: (12, .regular)
            case .footnote, .caption, .caption2: (10, .regular)
            default: (13, .regular)
        }
        return .system(size: size * scale, weight: weight, design: design)
    }
}

/// A progress bar that grows with the widget (the system one keeps a fixed height).
struct WidgetBar: View {
    let value: Double
    var tint: Color = .accentColor
    @Environment(\.widgetScale) private var s

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(tint).frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 5 * s)
    }
}
