import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var store: WallpaperStore
    @ObservedObject var widgets: WidgetStore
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

            Section("Pause automatically") {
                Toggle("On battery power", isOn: $store.pauseOnBattery)
                Toggle("In Low Power Mode", isOn: $store.pauseInLowPower)
                Toggle("When an app covers the whole screen", isOn: $store.pauseWhenCovered)
                LabeledContent("Status", value: status)
            }

            Section("Widgets") {
                LabeledContent("\(widgets.enabled.count) on the desktop") {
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
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var status: String {
        if store.current == nil { return "No wallpaper set" }
        if store.paused { return "Paused by you" }
        if let reason = store.autoPauseReason { return "Paused — \(reason)" }
        return "Playing"
    }
}
