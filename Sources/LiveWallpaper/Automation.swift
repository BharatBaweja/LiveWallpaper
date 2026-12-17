import AppKit
import os
import IOKit.ps
import CoreMediaIO

/// Smart pause (battery, Low Power Mode, desktop covered by an app) and timed rotation.
/// Checks every couple of seconds — reading the power state and window list is cheap.
@MainActor
final class Automation {
    private let store: WallpaperStore
    private var timer: Timer?
    /// The current automatic pause is because windows cover the desktop.
    private var coveragePaused = false

    init(store: WallpaperStore) {
        self.store = store
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.5

        // React immediately to the events that usually change coverage or power.
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Arriving on a Space: resume at once rather than sit frozen while the
                // window list settles. If this Space is covered too, the re-check pauses again.
                guard let self else { return }
                if self.store.autoPauseReason != nil, self.coveragePaused {
                    self.coveragePaused = false
                    self.store.autoPauseReason = nil
                }
            }
            for delay in [0.35, 1.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    MainActor.assumeIsolated { self?.tick() }
                }
            }
        }
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            // Give window animations (e.g. entering full screen) a moment to settle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { self?.tick() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ProfileStore.shared.checkDisplays() }
        }
        ProfileStore.shared.checkDisplays() // remember the starting display setup
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.tick() } }
            }
        }
        tick()
    }

    func tick() {
        ProfileStore.shared.checkSchedule()
        let reason = currentPauseReason()
        coveragePaused = reason?.hasPrefix("desktop") ?? false
        if store.autoPauseReason != reason { store.autoPauseReason = reason }
        // Not while a fullscreen app hides the desktop: macOS lets the app set the desktop
        // picture only for the Space you're on, so a change there would leave the desktop's
        // picture behind, and Mission Control would show the old wallpaper. It rotates as
        // soon as you're back on a desktop (arriving on a Space re-checks right away).
        let hidden = WallpaperWindow.desktopHidden
        if hidden != desktopWasHidden {
            desktopWasHidden = hidden
            Self.log.info("fullscreen space active: \(hidden, privacy: .public)")
        }
        if !store.paused && !hidden { store.rotateIfDue() }
    }
    private var desktopWasHidden = false
    private static let log = Logger(subsystem: "local.livewallpaper.app", category: "automation")

    private func currentPauseReason() -> String? {
        // Coverage is measured even when that pause is off, so Settings can show it live.
        let cover = Coverage.measure(ignoring: Set(store.pauseIgnoredApps))
        PauseMonitor.shared.update(cover)

        guard store.current != nil else { return nil }
        if store.pauseInLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode" }
        if store.pauseOnBattery && Self.isOnBattery() { return "on battery" }
        if store.pauseOnThermal && ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            return "Mac is running hot"
        }
        if store.pauseWhenCameraOn && Self.cameraInUse() { return "camera in use" }
        if store.pauseWhenCovered && cover.fraction >= store.coverThreshold {
            return "desktop \(Int((cover.fraction * 100).rounded()))% covered"
        }
        return nil
    }

    static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    /// True while any app is using a camera. Asks macOS only whether a camera is running;
    /// it never opens the camera, so no camera permission is needed.
    static func cameraInUse() -> Bool {
        var addr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &addr, 0, nil, size, &used, &devices) == noErr else { return false }

        addr.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for device in devices {
            var running: UInt32 = 0
            if CMIOObjectGetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &running) == noErr,
               running != 0 { return true }
        }
        return false
    }
}

/// How much of the desktop app windows hide, and which apps are doing the hiding.
/// Uses only window bounds, so no Screen Recording permission is needed.
struct Coverage: Equatable {
    struct App: Equatable, Identifiable {
        var id: String { bundleID }
        let bundleID: String
        let name: String
        /// Share of the whole desktop (all displays) this app's windows cover.
        let fraction: Double
        let ignored: Bool
    }
    /// The least-covered display's covered share, so one visible display keeps playing.
    var fraction: Double = 0
    var apps: [App] = []

    @MainActor
    static func measure(ignoring ignored: Set<String>) -> Coverage {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]],
              let primary = NSScreen.screens.first else { return Coverage() }
        let myPID = Int(ProcessInfo.processInfo.processIdentifier)

        struct Win { let rect: CGRect; let bundleID: String; let name: String }
        var names: [Int: (String, String)] = [:]
        let windows: [Win] = list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? Int, pid != myPID,
                  ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b),
                  rect.width > 40, rect.height > 40 else { return nil }
            if names[pid] == nil {
                let app = NSRunningApplication(processIdentifier: pid_t(pid))
                let owner = w[kCGWindowOwnerName as String] as? String ?? "App"
                names[pid] = (app?.bundleIdentifier ?? owner, app?.localizedName ?? owner)
            }
            return Win(rect: rect, bundleID: names[pid]!.0, name: names[pid]!.1)
        }

        // Sample each display on a grid: simple, and right even when windows overlap.
        let cols = 48, rows = 30
        var minFraction = 1.0
        var hits: [String: Int] = [:]
        var samples = 0
        for screen in NSScreen.screens {
            // NSScreen uses bottom-left origin; window bounds use top-left of the primary screen.
            let f = screen.frame
            let cg = CGRect(x: f.minX, y: primary.frame.maxY - f.maxY, width: f.width, height: f.height)
            var covered = 0
            for r in 0..<rows {
                for c in 0..<cols {
                    let pt = CGPoint(x: cg.minX + (Double(c) + 0.5) * cg.width / Double(cols),
                                     y: cg.minY + (Double(r) + 0.5) * cg.height / Double(rows))
                    // Front-most window at this point (the list is ordered front to back).
                    guard let top = windows.first(where: { $0.rect.contains(pt) }) else { continue }
                    hits[top.bundleID, default: 0] += 1
                    if !ignored.contains(top.bundleID) { covered += 1 }
                }
            }
            samples += cols * rows
            minFraction = min(minFraction, Double(covered) / Double(cols * rows))
        }

        let nameFor = Dictionary(windows.map { ($0.bundleID, $0.name) }, uniquingKeysWith: { a, _ in a })
        let apps = hits.map { App(bundleID: $0.key, name: nameFor[$0.key] ?? $0.key,
                                  fraction: Double($0.value) / Double(max(samples, 1)),
                                  ignored: ignored.contains($0.key)) }
            .filter { $0.fraction >= 0.01 }
            .sorted { $0.fraction > $1.fraction }
        return Coverage(fraction: NSScreen.screens.isEmpty ? 0 : minFraction, apps: apps)
    }
}

/// Live coverage for the Settings window, kept apart from the store so the
/// wallpaper isn't refreshed every time a window moves.
@MainActor
final class PauseMonitor: ObservableObject {
    static let shared = PauseMonitor()
    @Published private(set) var coverage = Coverage()

    func update(_ c: Coverage) {
        // Round so tiny changes don't redraw Settings every tick.
        var r = c
        r.fraction = (c.fraction * 100).rounded() / 100
        if r != coverage { coverage = r }
    }
}
