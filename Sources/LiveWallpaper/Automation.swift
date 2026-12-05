import AppKit
import IOKit.ps

/// Smart pause (battery, Low Power Mode, desktop covered by an app) and timed rotation.
/// Checks every couple of seconds — reading the power state and window list is cheap.
@MainActor
final class Automation {
    private let store: WallpaperStore
    private var timer: Timer?

    init(store: WallpaperStore) {
        self.store = store
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.5

        // React immediately to the events that usually change coverage or power.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // Give window animations (e.g. entering full screen) a moment to settle.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    MainActor.assumeIsolated { self?.tick() }
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ProfileStore.shared.checkDisplays() }
        }
        ProfileStore.shared.checkDisplays() // remember the starting display setup
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    func tick() {
        ProfileStore.shared.checkSchedule()
        let reason = currentPauseReason()
        if store.autoPauseReason != reason { store.autoPauseReason = reason }
        if !store.paused { store.rotateIfDue() }
    }

    private func currentPauseReason() -> String? {
        guard store.current != nil else { return nil }
        if store.pauseInLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode" }
        if store.pauseOnBattery && Self.isOnBattery() { return "on battery" }
        if store.pauseWhenCovered && Self.desktopIsCovered() { return "desktop covered by an app" }
        return nil
    }

    static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    /// True when every screen is (almost) entirely covered by a normal app window —
    /// a full-screen app, or a maximized/zoomed window — so the wallpaper can't be seen.
    /// Uses only window bounds, so no Screen Recording permission is needed.
    static func desktopIsCovered() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        let myPID = Int(ProcessInfo.processInfo.processIdentifier)
        let windows: [CGRect] = list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int) != myPID,
                  ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b) else { return nil }
            return rect
        }
        guard !windows.isEmpty, let primary = NSScreen.screens.first else { return false }

        return NSScreen.screens.allSatisfy { screen in
            // NSScreen uses bottom-left origin; CGWindow bounds use top-left of the primary screen.
            let f = screen.frame
            let cg = CGRect(x: f.minX, y: primary.frame.maxY - f.maxY, width: f.width, height: f.height)
            let area = cg.width * cg.height
            return windows.contains { w in
                let i = w.intersection(cg)
                return !i.isNull && (i.width * i.height) >= area * 0.9
            }
        }
    }
}
