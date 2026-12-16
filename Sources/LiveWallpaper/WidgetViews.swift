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
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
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
    @ObservedObject var store: WidgetStore = .shared

    var body: some View {
        ScaledWidget(scale: store.scale(for: id), setScale: { store.setScale($0, for: id) }) {
            switch id {
            case .builtIn(let kind): BuiltInWidget(kind: kind)
            case .custom(let u): CustomWidgetView(id: u, store: .shared, runner: .shared)
            }
        }
        .contextMenu {
            let scale = store.scale(for: id)
            if case .custom(let u) = id {
                Button("Refresh Now") { CustomWidgetRunner.shared.run(u) }
                if let link = CustomWidgetRunner.shared.results[u]?.output.link {
                    Button("Open Link") { NSWorkspace.shared.open(link) }
                }
                Divider()
            }
            Button("Bigger") { store.setScale(scale + 0.1, for: id) }
                .disabled(scale >= WidgetStore.scaleRange.upperBound)
            Button("Smaller") { store.setScale(scale - 0.1, for: id) }
                .disabled(scale <= WidgetStore.scaleRange.lowerBound)
            Button("Actual Size") { store.setScale(1, for: id) }
                .disabled(scale == 1)
        }
    }
}

/// Draws a widget at any size: lays it out at its normal size, then scales the drawing,
/// and gives the window the scaled size. The grip in the corner resizes it by dragging.
struct ScaledWidget<Content: View>: View {
    let scale: Double
    let setScale: (Double) -> Void
    @ViewBuilder var content: Content
    @StateObject private var model = ScaleModel()

    var body: some View {
        content
            .fixedSize()
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { model.natural = g.size }
                    .onChange(of: g.size) { size in model.natural = size }
            })
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: model.natural == .zero ? nil : model.natural.width * scale,
                   height: model.natural == .zero ? nil : model.natural.height * scale,
                   alignment: .topLeading)
            .overlay(alignment: .bottomTrailing) { grip }
    }

    private var grip: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(.white.opacity(model.hovering || model.dragStart != nil ? 0.9 : 0.35))
            .frame(width: 14, height: 14)
            .contentShape(Rectangle())
            .padding(3) // sits in the rounded corner, clear of the widget's own buttons
            .onHover { model.hovering = $0 }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    guard model.natural.width > 0 else { return }
                    let start = model.dragStart ?? scale
                    model.dragStart = start
                    // Follow the pointer along the diagonal, keeping the widget's proportions.
                    let w = model.natural.width, h = model.natural.height
                    let dx = value.translation.width / w, dy = value.translation.height / h
                    setScale(start + (dx + dy) / 2)
                }
                .onEnded { _ in model.dragStart = nil })
            .help("Drag to resize · right-click for sizes")
    }
}

@MainActor
private final class ScaleModel: ObservableObject {
    @Published var natural: CGSize = .zero
    @Published var hovering = false
    @Published var dragStart: Double?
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
