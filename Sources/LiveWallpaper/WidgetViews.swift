import SwiftUI

// MARK: - Shared chrome

/// Frosted glass that blurs the live wallpaper behind the widget.
struct GlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = 20
        v.layer?.masksToBounds = true
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Dragging this area moves the widget's window.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            if let panel = window as? WidgetPanel { WidgetSelection.shared.select(panel.id) }
            window?.performDrag(with: event)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct WidgetCard<Content: View>: View {
    let width: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(width: width, alignment: .leading)
            .background(GlassBackground())
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .environment(\.colorScheme, .dark)
    }
}

/// Header row used by interactive widgets; it doubles as the drag handle.
struct WidgetHeader<Trailing: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Spacer()
            trailing.font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .overlay(WindowDragArea()) // the header has no controls, so it is the drag handle
        .help("Drag to move")
    }
}

struct WidgetRoot: View {
    let id: WidgetID
    /// Told the window size the widget needs (the window doesn't size itself to the content).
    var onSize: (CGSize) -> Void = { _ in }
    @ObservedObject var store: WidgetStore = .shared

    var body: some View {
        ScaledWidget(id: id, store: store, selection: .shared, onSize: onSize) {
            switch id {
            case .builtIn(let kind): BuiltInWidget(kind: kind)
            case .custom(let u): CustomWidgetView(id: u, store: .shared, runner: .shared)
            }
        }
        .contextMenu {
            if case .custom(let u) = id {
                Button("Refresh Now") { CustomWidgetRunner.shared.run(u) }
                if let link = CustomWidgetRunner.shared.results[u]?.output.link {
                    Button("Open Link") { NSWorkspace.shared.open(link) }
                }
                Divider()
            }
            Button("Resize") { WidgetSelection.shared.select(id) }
            Button("Actual Size") { store.setScale(1, for: id) }
                .disabled(store.scale(for: id) == 1)
        }
    }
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

/// Draws a widget at any size: lays it out at its normal size, then scales the drawing,
/// and gives the window the scaled size. When the widget is selected it shows a box with
/// corner handles; dragging one resizes the widget while the opposite corner stays put.
struct ScaledWidget<Content: View>: View {
    let id: WidgetID
    @ObservedObject var store: WidgetStore
    @ObservedObject var selection: WidgetSelection
    let onSize: (CGSize) -> Void
    @ViewBuilder var content: Content
    @StateObject private var model = ScaleModel()

    /// Clear space around the widget, so the handles fit inside the window.
    static var margin: CGFloat { 8 }

    private var scale: Double { store.scale(for: id) }
    private var selected: Bool { selection.selected == id }

    /// The scaled size in whole points (zero until the widget has been measured).
    private var scaledSize: CGSize {
        model.natural == .zero ? .zero
            : CGSize(width: (model.natural.width * scale).rounded(), height: (model.natural.height * scale).rounded())
    }

    var body: some View {
        content
            .fixedSize()
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { model.measured(g.size) }
                    .onChange(of: g.size) { size in model.measured(size) }
            })
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: scaledSize == .zero ? nil : scaledSize.width,
                   height: scaledSize == .zero ? nil : scaledSize.height,
                   alignment: .topLeading)
            .simultaneousGesture(TapGesture().onEnded { selection.select(id) })
            .overlay { if selected { box } }
            .padding(Self.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear { report() }
            .onChange(of: scaledSize) { _ in report() }
    }

    private func report() {
        guard scaledSize != .zero else { return }
        onSize(CGSize(width: scaledSize.width + 2 * Self.margin, height: scaledSize.height + 2 * Self.margin))
    }

    private var box: some View {
        let radius = 20 * scale
        return ZStack {
            RoundedRectangle(cornerRadius: radius)
                .stroke(Color.white.opacity(0.95), lineWidth: 1.5)
                .shadow(color: .black.opacity(0.5), radius: 2)
                .allowsHitTesting(false)
            ForEach(Corner.allCases, id: \.self) { corner in
                handle(corner)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: corner.alignment)
                    .offset(x: corner.leading ? -5 : 5, y: corner.top ? -5 : 5)
            }
            sizeLabel
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 8)
        }
    }

    private var sizeLabel: some View {
        HStack(spacing: 6) {
            Text("\(Int((scale * 100).rounded()))%").monospacedDigit()
            if scale != 1 && model.drag == nil {
                Button { store.setScale(1, for: id) } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.plain)
                    .help("Actual size")
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(Color.black.opacity(0.7)))
        .environment(\.colorScheme, .dark)
    }

    private func handle(_ corner: Corner) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
            .shadow(color: .black.opacity(0.4), radius: 1.5)
            .frame(width: 11, height: 11)
            .frame(width: 18, height: 18) // a bigger target than it looks
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { corner.cursor.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { _ in drag(corner) }
                .onEnded { _ in model.drag = nil })
    }

    /// Works in screen coordinates (the window moves under the pointer while resizing).
    private func drag(_ corner: Corner) {
        let m = Self.margin
        let natural = model.natural
        guard natural.width > 0, natural.height > 0 else { return }
        let mouse = NSEvent.mouseLocation
        if model.drag == nil {
            guard let panel = NSApp.windows.lazy.compactMap({ $0 as? WidgetPanel }).first(where: { $0.id == id }) else { return }
            let r = panel.frame.insetBy(dx: m, dy: m) // the widget itself, y up
            model.drag = CGPoint(x: corner.leading ? r.maxX : r.minX, y: corner.top ? r.minY : r.maxY)
        }
        guard let anchor = model.drag else { return }
        // How far the pointer is from the fixed corner, measured toward the dragged one.
        let dx = corner.leading ? anchor.x - mouse.x : mouse.x - anchor.x
        let dy = corner.top ? mouse.y - anchor.y : anchor.y - mouse.y
        let range = WidgetStore.scaleRange
        let wanted = max(dx / natural.width, dy / natural.height)
        let newScale = (min(max(wanted, range.lowerBound), range.upperBound) * 100).rounded() / 100
        guard newScale != scale else { return }
        let w = natural.width * newScale, h = natural.height * newScale
        let minX = corner.leading ? anchor.x - w : anchor.x
        let maxY = corner.top ? anchor.y + h : anchor.y
        store.setPosition(NSPoint(x: minX - m, y: maxY + m), for: id) // the window's new top-left
        store.setScale(newScale, for: id)
    }
}

private enum Corner: CaseIterable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    var leading: Bool { self == .topLeading || self == .bottomLeading }
    var top: Bool { self == .topLeading || self == .topTrailing }
    var alignment: Alignment {
        switch self {
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }
    var cursor: NSCursor {
        if #available(macOS 15, *) {
            let p: NSCursor.FrameResizePosition = switch self {
                case .topLeading: .topLeft
                case .topTrailing: .topRight
                case .bottomLeading: .bottomLeft
                case .bottomTrailing: .bottomRight
            }
            return .frameResize(position: p, directions: .all)
        }
        return .crosshair
    }
}

@MainActor
private final class ScaleModel: ObservableObject {
    @Published private(set) var natural: CGSize = .zero

    /// Ignores sub-point wobble, which would otherwise resize the window again and again.
    func measured(_ size: CGSize) {
        let s = CGSize(width: size.width.rounded(), height: size.height.rounded())
        if s != natural { natural = s }
    }
    /// The corner that stays put while a handle is dragged, in screen coordinates.
    @Published var drag: CGPoint?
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
    @ObservedObject var store: WidgetStore

    var body: some View {
        WidgetCard(width: 300) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.date, format: timeStyle(seconds: store.clockShowSeconds))
                        .font(.system(size: 58, weight: .thin, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    if let tz = TimeZone(identifier: store.secondTimeZone), !store.secondTimeZone.isEmpty {
                        Divider().padding(.vertical, 4)
                        HStack {
                            Image(systemName: "globe").foregroundStyle(.secondary)
                            Text(Self.cityName(tz))
                            Spacer()
                            Text(context.date, format: zoned(.dateTime.weekday(.abbreviated).hour().minute(), tz))
                                .monospacedDigit()
                        }
                        .font(.callout)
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
    @ObservedObject var store: WidgetStore

    var body: some View {
        WidgetCard(width: 290) {
            VStack(alignment: .leading, spacing: 10) {
                WidgetHeader(symbol: "checklist", title: "To-Do") {
                    let left = store.todos.filter { !$0.done }.count
                    Text(store.todos.isEmpty ? "" : "\(left) left")
                }

                TextField("Add a task and press Return", text: $store.newTodo)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)))
                    .onSubmit { store.addTodo() }

                if store.todos.isEmpty {
                    Text("All clear").foregroundStyle(.secondary).font(.callout)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(store.todos) { item in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Button { store.toggleTodo(item.id) } label: {
                                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(item.done ? Color.accentColor : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                    Text(item.text)
                                        .strikethrough(item.done)
                                        .foregroundStyle(item.done ? .secondary : .primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    Button { store.deleteTodo(item.id) } label: {
                                        Image(systemName: "xmark").font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.tertiary)
                                    .help("Delete")
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 280)
                    .fixedSize(horizontal: false, vertical: true)

                    if store.todos.contains(where: \.done) {
                        Button("Clear completed") { store.clearDoneTodos() }
                            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - Focus timer

struct FocusWidget: View {
    @ObservedObject var timer: FocusTimer
    @ObservedObject var store: WidgetStore

    var body: some View {
        WidgetCard(width: 240) {
            VStack(spacing: 12) {
                WidgetHeader(symbol: timer.phase == .focus ? "brain.head.profile" : "cup.and.saucer.fill",
                             title: timer.phase == .focus ? "Focus" : "Break") {
                    Text("\(timer.sessionsToday) today")
                }

                ZStack {
                    Circle().stroke(Color.white.opacity(0.12), lineWidth: 8)
                    Circle()
                        .trim(from: 0, to: timer.progress)
                        .stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.5), value: timer.progress)
                    VStack(spacing: 2) {
                        Text(Self.format(timer.remaining))
                            .font(.system(size: 38, weight: .light, design: .rounded))
                            .monospacedDigit()
                        Text(timer.running ? "running" : (timer.pausedRemaining != nil ? "paused" : "ready"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 150, height: 150)

                HStack(spacing: 22) {
                    Button { timer.reset() } label: { Image(systemName: "arrow.counterclockwise") }
                        .help("Reset")
                    Button { timer.toggle() } label: {
                        Image(systemName: timer.running ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 38))
                            .foregroundStyle(tint)
                    }
                    .help(timer.running ? "Pause" : "Start")
                    Button { timer.skip() } label: { Image(systemName: "forward.end.fill") }
                        .help(timer.phase == .focus ? "Skip to break" : "Skip to focus")
                }
                .buttonStyle(.plain)
                .font(.title3)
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
    @ObservedObject var stats: SystemStats

    var body: some View {
        WidgetCard(width: 260) {
            VStack(alignment: .leading, spacing: 12) {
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
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
                Text(label)
                Spacer()
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.callout)
            ProgressView(value: min(max(value, 0), 1))
                .tint(value > 0.85 ? .red : value > 0.6 ? .orange : .accentColor)
        }
    }

    private func gb(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }
}

// MARK: - Now playing

struct NowPlayingWidget: View {
    @ObservedObject var player: NowPlaying

    var body: some View {
        WidgetCard(width: 300) {
            VStack(alignment: .leading, spacing: 10) {
                WidgetHeader(symbol: "music.note", title: "Now Playing") {
                    Text(player.track?.app ?? "")
                }
                if let t = player.track {
                    HStack(spacing: 12) {
                        Image(nsImage: Self.icon(t.bundleID))
                            .resizable().frame(width: 52, height: 52)
                            .onTapGesture { player.openPlayer() }
                            .help("Open \(t.app)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.headline).lineLimit(1)
                            Text(t.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            Text(t.album).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    if t.duration > 0 {
                        VStack(spacing: 2) {
                            ProgressView(value: min(t.position / t.duration, 1))
                            HStack {
                                Text(FocusWidget.format(t.position))
                                Spacer()
                                Text(FocusWidget.format(t.duration))
                            }
                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    HStack(spacing: 28) {
                        Spacer()
                        Button { player.previousTrack() } label: { Image(systemName: "backward.fill") }
                        Button { player.playPause() } label: {
                            Image(systemName: t.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 34))
                        }
                        Button { player.nextTrack() } label: { Image(systemName: "forward.fill") }
                        Spacer()
                    }
                    .buttonStyle(.plain)
                    .font(.title3)
                } else if let blocked = player.blockedApp {
                    Text("Allow Live Wallpaper to control \(blocked) in System Settings › Privacy & Security › Automation.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack {
                        Text(player.runningPlayer == nil ? "Open Spotify or Music to see what’s playing."
                                                         : "Nothing playing in \(player.runningPlayer!).")
                            .font(.callout).foregroundStyle(.secondary)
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
    @ObservedObject var store: WidgetStore
    private let columns = Array(repeating: GridItem(.fixed(56), spacing: 12), count: 4)

    var body: some View {
        WidgetCard(width: 300) {
            VStack(alignment: .leading, spacing: 10) {
                WidgetHeader(symbol: "square.grid.2x2", title: "Apps") { EmptyView() }
                if store.launcherApps.isEmpty {
                    Text("Add apps in Library › Widgets › App Launcher.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(store.launcherApps, id: \.self) { path in
                            Button {
                                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
                            } label: {
                                VStack(spacing: 4) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                        .resizable().frame(width: 44, height: 44)
                                    Text(Self.name(path)).font(.caption2).lineLimit(1)
                                }
                                .frame(width: 56)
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
    @ObservedObject var store: WidgetStore

    var body: some View {
        WidgetCard(width: 240) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let (value, unit) = Self.remaining(to: store.countdownDate, from: context.date)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar.badge.clock").foregroundStyle(.secondary)
                        Text(store.countdownTitle.isEmpty ? "Countdown" : store.countdownTitle)
                            .font(.headline).lineLimit(1)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(value).font(.system(size: 52, weight: .thin, design: .rounded)).monospacedDigit()
                        Text(unit).font(.title3).foregroundStyle(.secondary)
                    }
                    Text(store.countdownDate, format: .dateTime.weekday(.abbreviated).day().month(.wide).year())
                        .font(.callout).foregroundStyle(.secondary)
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
