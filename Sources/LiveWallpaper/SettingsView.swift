import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var store: WallpaperStore
    @ObservedObject var widgets: WidgetStore
    @ObservedObject private var monitor = PauseMonitor.shared
    @ObservedObject private var saver = ScreensaverSupport.shared
    @ObservedObject private var updater = Updater.shared
    let shortcuts: [HotKeys.Shortcut]
    var onOpenWidgets: () -> Void

    private let intervals: [(Int, String)] = [
        (0, "Never"), (5, "Every 5 minutes"), (15, "Every 15 minutes"), (30, "Every 30 minutes"),
        (60, "Every hour"), (180, "Every 3 hours"), (1440, "Every day"),
    ]

    var body: some View {
        Form {
            Section("Rotation") {
                Picker("Play from", selection: Binding(
                    get: { store.activePlaylistID },
                    set: { store.play(playlist: $0) })) {
                    Text("All Wallpapers").tag(UUID?.none)
                    ForEach(store.playlists) { p in Text(p.name).tag(Optional(p.id)) }
                }
                Picker("Change wallpaper", selection: $store.rotationMinutes) {
                    ForEach(intervals, id: \.0) { Text($0.1).tag($0.0) }
                }
                Toggle("Shuffle", isOn: $store.shuffle)
                Text("Rotation and Next/Previous use the chosen playlist. With no playlist, they use every wallpaper in the app. Create playlists in the Library.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Playback") {
                Picker("Speed", selection: $store.playbackSpeed) {
                    ForEach(Self.speeds, id: \.0) { Text($0.1).tag($0.0) }
                }
                Picker("Transition", selection: $store.transition) {
                    ForEach(Transition.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if store.transition != .cut {
                    LabeledContent("Transition length") {
                        HStack {
                            Slider(value: $store.transitionSeconds, in: 0.5...4, step: 0.5)
                            Text(String(format: "%.1f s", store.transitionSeconds)).monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                    }
                }
                Picker("Displays", selection: $store.displayMode) {
                    ForEach(DisplayMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text(displayNote).font(.caption).foregroundStyle(.secondary)
            }

            Section("Pause automatically") {
                Toggle("On battery power", isOn: $store.pauseOnBattery)
                Toggle("In Low Power Mode", isOn: $store.pauseInLowPower)
                Toggle("When the Mac is running hot", isOn: $store.pauseOnThermal)
                Toggle("While a camera is in use", isOn: $store.pauseWhenCameraOn)
                Toggle("When windows cover the desktop", isOn: $store.pauseWhenCovered)
                if store.pauseWhenCovered {
                    LabeledContent("Pause at") {
                        HStack {
                            Slider(value: $store.coverThreshold, in: 0.3...0.95, step: 0.05)
                            Text("\(Int((store.coverThreshold * 100).rounded()))% covered").monospacedDigit().frame(width: 90, alignment: .trailing)
                        }
                    }
                    coveringApps
                }
                LabeledContent("Status", value: status)
            }

            Section("Screensaver") {
                if saver.isSelected {
                    LabeledContent {
                        Button("Screen Saver Settings…") { saver.openScreenSaverSettings() }
                    } label: {
                        Label("Live Wallpaper is your screen saver", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                } else {
                    LabeledContent(saver.installed ? "Live Wallpaper screensaver installed" : "Screensaver not installed") {
                        Button("Use as Screen Saver") {
                            if !saver.useAsScreenSaver() { saver.openScreenSaverSettings() }
                        }
                        .disabled(!saver.installed)
                    }
                }
                Text(screensaverNote).font(.caption).foregroundStyle(.secondary)
            }

            Section("Widgets") {
                LabeledContent("\(widgets.activeCount) on the desktop") {
                    Button("Choose Widgets…") { onOpenWidgets() }
                }
            }

            Section("Startup") {
                Toggle("Launch at Login", isOn: Binding(
                    get: { SMAppService.mainApp.status == .enabled },
                    set: { on in
                        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                        store.objectWillChange.send() // re-read the status
                    }))
                Toggle("Also set still frame as macOS wallpaper", isOn: $store.syncSystemWallpaper)
            }

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $updater.automatic)
                LabeledContent("Version \(Updater.currentVersion)") {
                    HStack {
                        switch updater.state {
                        case .checking, .installing:
                            ProgressView().controlSize(.small)
                        case .available(let r):
                            Button("Install \(r.version)…") { updater.install(r) }
                        default:
                            EmptyView()
                        }
                        Button("Check Now") { updater.check(userInitiated: true) }
                            .disabled(updater.state == .checking)
                    }
                }
                Text(updateNote).font(.caption).foregroundStyle(.secondary)
            }

            Section("Keyboard shortcuts (work in any app)") {
                if shortcuts.isEmpty {
                    Text("Shortcuts are unavailable (taken by another app).").foregroundStyle(.secondary)
                }
                ForEach(shortcuts.indices, id: \.self) { i in
                    LabeledContent(shortcuts[i].title, value: HotKeys.modifierSymbols + shortcuts[i].symbol)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(minHeight: 420, idealHeight: 760, maxHeight: .infinity)
    }

    private static let speeds: [(Double, String)] = [
        (0.25, "¼× (very slow)"), (0.5, "½× (slow)"), (0.75, "¾×"), (1, "Normal"), (1.25, "1¼×"), (1.5, "1½×"),
    ]

    private var updateNote: String {
        var status: String
        switch updater.state {
        case .checking: status = "Checking…"
        case .upToDate: status = "You have the latest version."
        case .available(let r): status = "Version \(r.version) is available."
        case .installing(let step): status = step
        case .failed(let message): status = message
        case .idle: status = ""
        }
        if let last = updater.lastCheck, !status.hasPrefix("Checking") {
            status += (status.isEmpty ? "" : " ") + "Last checked \(last.formatted(.relative(presentation: .named)))."
        }
        return status + (status.isEmpty ? "" : "\n") + "Updates come from the app’s GitHub releases. This is the only time Live Wallpaper goes online; turn it off to stay fully offline."
    }

    private var screensaverNote: String {
        let source = store.activePlaylist.map { "“\($0.name)”" } ?? "all your wallpapers"
        var text = (saver.isSelected ? "It" : "Click Use as Screen Saver, or choose “Live Wallpaper” in System Settings › Screen Saver. It") + " plays \(source) (\(saver.sharedCount)), changing every minute with your transition and speed."
        if saver.skipped > 0 {
            text += " \(saver.skipped) on another drive can’t be shared with the screensaver."
        }
        return text
    }

    private var displayNote: String {
        let n = NSScreen.screens.count
        let count = n == 1 ? "One display is connected now, so this applies when you add another." : "\(n) displays are connected."
        return count + " “Different on each display” plays the next wallpapers in rotation on the other displays."
    }

    /// Which apps cover the desktop right now; ignored apps don't count towards pausing.
    @ViewBuilder
    private var coveringApps: some View {
        let cover = monitor.coverage
        LabeledContent("Covered now", value: "\(Int((cover.fraction * 100).rounded()))% (least covered display)")
        ForEach(cover.apps) { app in
            HStack {
                Text(app.name).foregroundStyle(app.ignored ? .secondary : .primary)
                Spacer()
                Text("\(Int((app.fraction * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                Toggle("Ignore", isOn: Binding(
                    get: { store.pauseIgnoredApps.contains(app.bundleID) },
                    set: { setIgnored(app.bundleID, $0) }))
                    .toggleStyle(.checkbox)
                    .help("Don’t count this app’s windows as covering the desktop")
            }
            .padding(.leading, 12)
        }
        let hidden = store.pauseIgnoredApps.filter { id in !cover.apps.contains { $0.bundleID == id } }
        if !hidden.isEmpty {
            LabeledContent("Also ignored") {
                HStack {
                    Text(hidden.map(Self.appName).joined(separator: ", ")).lineLimit(2).foregroundStyle(.secondary)
                    Button("Clear") { store.pauseIgnoredApps.removeAll { hidden.contains($0) } }
                }
            }
        }
    }

    private func setIgnored(_ id: String, _ on: Bool) {
        store.pauseIgnoredApps.removeAll { $0 == id }
        if on { store.pauseIgnoredApps.append(id) }
    }

    private static func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private var status: String {
        if store.current == nil { return "No wallpaper set" }
        if store.paused { return "Paused by you" }
        if let reason = store.autoPauseReason { return "Paused — \(reason)" }
        return "Playing"
    }
}
