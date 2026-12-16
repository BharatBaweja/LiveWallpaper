import Foundation

/// Commands another process (Terminal, Shortcuts, scripts) can send to the running app.
/// Carried as a plain string in a distributed notification; nothing leaves the Mac.
enum RemoteCommand {
    static let notification = Notification.Name("local.livewallpaper.command")

    /// "next", "speed:0.5", … from command-line arguments, or nil if there is no command.
    static func parse(_ args: [String]) -> String? {
        for (i, a) in args.enumerated() {
            let value = i + 1 < args.count ? args[i + 1] : ""
            switch a {
            case "--next": return "next"
            case "--previous": return "previous"
            case "--toggle-pause": return "toggle-pause"
            case "--open-settings": return "open-settings"
            case "--open-library": return "open-library"
            case "--open-widgets": return "open-widgets"
            case "--refresh-widgets": return "refresh-widgets"
            case "--check-for-updates": return "check-for-updates"
            case "--update": return "update"
            case "--speed": return "speed:\(value)"
            case "--transition": return "transition:\(value)"
            case "--display-mode": return "display-mode:\(value)"
            default: continue
            }
        }
        return nil
    }

    @MainActor
    static func run(_ command: String, store: WallpaperStore, app: AppDelegate) {
        let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        switch parts.first {
        case "next": store.next()
        case "previous": store.previous()
        case "toggle-pause": store.paused.toggle()
        case "open-settings": app.showSettings()
        case "open-library": app.showLibrary()
        case "open-widgets": app.showWidgets()
        case "check-for-updates": Updater.shared.check(userInitiated: true)
        case "update": Updater.shared.check(userInitiated: true, installWithoutAsking: true)
        case "refresh-widgets":
            for w in WidgetStore.shared.customWidgets where w.on { CustomWidgetRunner.shared.run(w.id) }
        case "speed": if let v = Double(value), v >= 0.1, v <= 2 { store.playbackSpeed = v }
        case "transition": if let t = Transition(rawValue: value) { store.transition = t }
        case "display-mode": if let m = DisplayMode(rawValue: value) { store.displayMode = m }
        default: break
        }
    }
}
