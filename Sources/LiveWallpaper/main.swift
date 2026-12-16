import AppKit
import ServiceManagement

// Command-line switches for scripting the login item without opening the menu:
//   LiveWallpaper --enable-login-item | --disable-login-item | --login-item-status
let args = CommandLine.arguments
if args.contains("--enable-login-item") || args.contains("--disable-login-item") || args.contains("--login-item-status") {
    let service = SMAppService.mainApp
    do {
        if args.contains("--enable-login-item") { try service.register() }
        if args.contains("--disable-login-item") { try service.unregister() }
    } catch {
        print("Error: \(error.localizedDescription)")
    }
    switch service.status {
    case .enabled: print("Launch at login: enabled")
    case .requiresApproval: print("Launch at login: needs approval in System Settings › General › Login Items")
    case .notRegistered: print("Launch at login: off")
    case .notFound: print("Launch at login: app not found (run it from /Applications)")
    @unknown default: print("Launch at login: unknown")
    }
    exit(0)
}

// Remote control of the running app, for scripts and Shortcuts:
//   LiveWallpaper --next | --previous | --toggle-pause | --speed 0.5
//                 | --transition crossfade | --display-mode independent
//                 | --open-library | --open-widgets | --open-settings | --refresh-widgets | --check-for-updates | --update
if let cmd = RemoteCommand.parse(args) {
    DistributedNotificationCenter.default().postNotificationName(
        RemoteCommand.notification, object: cmd, userInfo: nil, deliverImmediately: true)
    exit(0)
}

// Menu bar–only app (no Dock icon). LSUIElement in Info.plist does the same
// for the bundled .app; this also covers running the raw binary.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
