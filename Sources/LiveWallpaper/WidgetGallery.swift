import SwiftUI
import UniformTypeIdentifiers

/// Library › Widgets: pick which widgets appear on the desktop and customise each one.
struct WidgetGallery: View {
    @ObservedObject var widgets: WidgetStore
    @ObservedObject private var ui = LibraryUI.shared
    private let columns = [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Widgets").font(.title2.bold())
                    Text("\(widgets.activeCount) on the desktop · drag them on the desktop to move them")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(widgets.hidden ? "Show All" : "Hide All") { widgets.hidden.toggle() }
                    .disabled(widgets.activeCount == 0)
                    .help("⌃⌥⌘W")
                Button("Reset Positions") { widgets.resetPositions() }
                    .disabled(widgets.activeCount == 0)
            }
            .padding(12)
            Divider()
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(WidgetKind.allCases) { kind in
                        WidgetGalleryCard(kind: kind, widgets: widgets)
                    }
                }
                .padding(16)
                Divider().padding(.horizontal, 16)
                CustomWidgetsSection(widgets: widgets, runner: .shared, ui: ui)
                    .padding(16)
            }
        }
        .sheet(item: $ui.customEditor) { draft in
            CustomWidgetEditor(draft: draft) { saved in
                if let saved {
                    widgets.saveCustom(saved)
                    if saved.on { widgets.hidden = false }
                    CustomWidgetRunner.shared.run(saved.id)
                }
                ui.customEditor = nil
            }
        }
    }
}

/// "Size" slider for a widget that's on the desktop.
struct WidgetSizeRow: View {
    let id: WidgetID
    @ObservedObject var widgets: WidgetStore

    var body: some View {
        HStack {
            Text("Size")
            Slider(value: Binding(get: { widgets.scale(for: id) }, set: { widgets.setScale($0, for: id) }),
                   in: WidgetStore.scaleRange, step: 0.05)
            Text("\(Int((widgets.scale(for: id) * 100).rounded()))%").monospacedDigit().frame(width: 42, alignment: .trailing)
            Button { widgets.setScale(1, for: id) } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless)
                .disabled(widgets.scale(for: id) == 1)
                .help("Actual size")
        }
    }
}

private struct WidgetGalleryCard: View {
    let kind: WidgetKind
    @ObservedObject var widgets: WidgetStore

    private var on: Bool { widgets.isOn(kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 11).fill(
                        LinearGradient(colors: Self.colors(kind), startPoint: .topLeading, endPoint: .bottomTrailing)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title).font(.headline)
                    Text(kind.summary).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { on },
                    set: { widgets.set(kind, on: $0); if $0 { widgets.hidden = false } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help(on ? "Remove from desktop" : "Add to desktop")
            }
            if on {
                Divider()
                if hasOptions { options }
                WidgetSizeRow(id: .builtIn(kind), widgets: widgets)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(on ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.2), lineWidth: on ? 2 : 1))
    }

    private var hasOptions: Bool { kind != .stats }

    @ViewBuilder
    private var options: some View {
        switch kind {
        case .clock:
            Toggle("Show seconds", isOn: $widgets.clockShowSeconds)
            Picker("Second time zone", selection: $widgets.secondTimeZone) {
                Text("None").tag("")
                ForEach(Self.timeZones, id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ")).tag($0) }
            }
        case .todo:
            HStack {
                Text("\(widgets.todos.count) task\(widgets.todos.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                Spacer()
                Button("Clear Completed") { widgets.clearDoneTodos() }
                    .disabled(!widgets.todos.contains(where: \.done))
            }
        case .focus:
            Stepper("Focus: \(widgets.focusMinutes) min", value: $widgets.focusMinutes, in: 5...120, step: 5)
            Stepper("Break: \(widgets.breakMinutes) min", value: $widgets.breakMinutes, in: 1...60)
        case .nowPlaying:
            Text("Works with Spotify and Apple Music while they’re open. The first time, macOS asks to let Live Wallpaper control them. Nothing goes over the internet.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .launcher:
            launcherOptions
        case .countdown:
            TextField("Event name", text: $widgets.countdownTitle)
            DatePicker("Date", selection: $widgets.countdownDate, displayedComponents: [.date, .hourAndMinute])
        case .stats:
            EmptyView()
        }
    }

    @ViewBuilder
    private var launcherOptions: some View {
        ForEach(widgets.launcherApps, id: \.self) { path in
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 22, height: 22)
                Text(LauncherWidget.name(path))
                Spacer()
                Button { widgets.moveLauncherApp(path, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(widgets.launcherApps.first == path)
                Button { widgets.moveLauncherApp(path, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(widgets.launcherApps.last == path)
                Button { widgets.removeLauncherApp(path) } label: { Image(systemName: "minus.circle") }
                    .help("Remove")
            }
            .buttonStyle(.borderless)
        }
        Button { addApps() } label: { Label("Add Apps…", systemImage: "plus") }
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.title = "Choose Apps for the Launcher"
        panel.prompt = "Add"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { widgets.addLauncherApps(panel.urls) }
    }

    private static let timeZones = TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") }.sorted()

    static func colors(_ kind: WidgetKind) -> [Color] {
        switch kind {
        case .clock: return [.blue, .indigo]
        case .todo: return [.green, .teal]
        case .focus: return [.orange, .red]
        case .stats: return [.gray, .black]
        case .nowPlaying: return [.pink, .purple]
        case .launcher: return [.cyan, .blue]
        case .countdown: return [.yellow, .orange]
        }
    }
}
