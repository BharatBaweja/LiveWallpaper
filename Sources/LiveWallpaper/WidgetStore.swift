import AppKit
import IOKit.ps

enum WidgetKind: String, CaseIterable, Identifiable {
    case clock, todo, focus, stats, nowPlaying, launcher, countdown
    var id: String { rawValue }

    var title: String {
        switch self {
        case .clock: return "Clock & Date"
        case .todo: return "To-Do"
        case .focus: return "Focus Timer"
        case .stats: return "System Stats"
        case .nowPlaying: return "Now Playing"
        case .launcher: return "App Launcher"
        case .countdown: return "Countdown"
        }
    }

    var symbol: String {
        switch self {
        case .clock: return "clock"
        case .todo: return "checklist"
        case .focus: return "timer"
        case .stats: return "gauge.with.dots.needle.33percent"
        case .nowPlaying: return "music.note"
        case .launcher: return "square.grid.2x2"
        case .countdown: return "calendar.badge.clock"
        }
    }

    var summary: String {
        switch self {
        case .clock: return "Large time and date, with an optional second time zone."
        case .todo: return "Quick tasks typed right on the desktop. Saved on this Mac."
        case .focus: return "Pomodoro timer with focus and break phases."
        case .stats: return "CPU, memory, disk and battery at a glance."
        case .nowPlaying: return "Track info and controls for Spotify or Apple Music."
        case .launcher: return "Your favourite apps, one click to open."
        case .countdown: return "Days left until a date that matters."
        }
    }
}

struct TodoItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    var done = false
}

/// Which widgets are on, where they sit, and their saved content. Everything is local.
@MainActor
final class WidgetStore: ObservableObject {
    static let shared = WidgetStore()
    private let defaults = UserDefaults.standard

    @Published var enabled: Set<WidgetKind> {
        didSet { defaults.set(enabled.map(\.rawValue), forKey: "widgetsEnabled") }
    }
    /// Temporarily hide all widgets (⌃⌥⌘W). Not persisted.
    @Published var hidden = false

    // Clock
    @Published var clockShowSeconds: Bool { didSet { defaults.set(clockShowSeconds, forKey: "clockShowSeconds") } }
    /// TimeZone identifier for a second clock line; "" = none.
    @Published var secondTimeZone: String { didSet { defaults.set(secondTimeZone, forKey: "secondTimeZone") } }

    // To-do
    @Published private(set) var todos: [TodoItem] {
        didSet { defaults.set(try? JSONEncoder().encode(todos), forKey: "todos") }
    }
    @Published var newTodo = ""

    // Focus timer
    @Published var focusMinutes: Int { didSet { defaults.set(focusMinutes, forKey: "focusMinutes") } }
    @Published var breakMinutes: Int { didSet { defaults.set(breakMinutes, forKey: "breakMinutes") } }

    // App launcher: paths of .app bundles, in order
    @Published private(set) var launcherApps: [String] {
        didSet { defaults.set(launcherApps, forKey: "launcherApps") }
    }

    // Countdown
    @Published var countdownTitle: String { didSet { defaults.set(countdownTitle, forKey: "countdownTitle") } }
    @Published var countdownDate: Date { didSet { defaults.set(countdownDate, forKey: "countdownDate") } }

    /// Bumped to make the widget windows go back to their default spots.
    @Published private(set) var layoutGeneration = 0

    private init() {
        enabled = Set((defaults.stringArray(forKey: "widgetsEnabled") ?? []).compactMap(WidgetKind.init(rawValue:)))
        clockShowSeconds = defaults.bool(forKey: "clockShowSeconds")
        secondTimeZone = defaults.string(forKey: "secondTimeZone") ?? ""
        todos = defaults.data(forKey: "todos").flatMap { try? JSONDecoder().decode([TodoItem].self, from: $0) } ?? []
        focusMinutes = defaults.object(forKey: "focusMinutes") as? Int ?? 25
        breakMinutes = defaults.object(forKey: "breakMinutes") as? Int ?? 5
        launcherApps = defaults.stringArray(forKey: "launcherApps") ?? []
        countdownTitle = defaults.string(forKey: "countdownTitle") ?? "New Year"
        countdownDate = defaults.object(forKey: "countdownDate") as? Date ?? Self.nextNewYear()
    }

    func isOn(_ kind: WidgetKind) -> Bool { enabled.contains(kind) }
    func set(_ kind: WidgetKind, on: Bool) { if on { enabled.insert(kind) } else { enabled.remove(kind) } }

    // MARK: Positions (top-left corner in screen coordinates, so growing widgets keep their header in place)

    func position(for kind: WidgetKind) -> NSPoint? {
        guard let a = defaults.array(forKey: "widgetPos.\(kind.rawValue)") as? [Double], a.count == 2 else { return nil }
        return NSPoint(x: a[0], y: a[1])
    }

    func setPosition(_ p: NSPoint, for kind: WidgetKind) {
        defaults.set([Double(p.x), Double(p.y)], forKey: "widgetPos.\(kind.rawValue)")
    }

    func resetPositions() {
        for kind in WidgetKind.allCases { defaults.removeObject(forKey: "widgetPos.\(kind.rawValue)") }
        layoutGeneration += 1
    }

    // MARK: App launcher

    func addLauncherApps(_ urls: [URL]) {
        for url in urls where url.pathExtension == "app" && !launcherApps.contains(url.path) {
            launcherApps.append(url.path)
        }
    }

    func removeLauncherApp(_ path: String) { launcherApps.removeAll { $0 == path } }

    func moveLauncherApp(_ path: String, by offset: Int) {
        guard let i = launcherApps.firstIndex(of: path) else { return }
        let j = min(max(i + offset, 0), launcherApps.count - 1)
        launcherApps.swapAt(i, j)
    }

    private static func nextNewYear() -> Date {
        let cal = Calendar.current
        let year = cal.component(.year, from: Date()) + 1
        return cal.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date()
    }

    // MARK: To-do

    func addTodo() {
        let text = newTodo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        todos.append(TodoItem(text: text))
        newTodo = ""
    }

    func toggleTodo(_ id: UUID) {
        if let i = todos.firstIndex(where: { $0.id == id }) { todos[i].done.toggle() }
    }

    func deleteTodo(_ id: UUID) { todos.removeAll { $0.id == id } }
    func clearDoneTodos() { todos.removeAll(where: \.done) }
}

// MARK: - Focus timer

@MainActor
final class FocusTimer: ObservableObject {
    static let shared = FocusTimer()
    enum Phase { case focus, rest }

    private let widgets = WidgetStore.shared
    private let defaults = UserDefaults.standard

    @Published private(set) var phase: Phase = .focus
    @Published private(set) var endDate: Date?             // non-nil = running
    @Published private(set) var pausedRemaining: TimeInterval? // nil (and not running) = fresh
    @Published private(set) var sessionsToday: Int
    @Published private var tick = 0
    private var timer: Timer?

    private init() {
        let day = defaults.string(forKey: "focusSessionsDay")
        sessionsToday = day == Self.today ? defaults.integer(forKey: "focusSessions") : 0
    }

    var running: Bool { endDate != nil }
    var total: TimeInterval { Double(phase == .focus ? widgets.focusMinutes : widgets.breakMinutes) * 60 }
    var remaining: TimeInterval {
        if let endDate { return max(0, endDate.timeIntervalSinceNow) }
        return pausedRemaining ?? total
    }
    var progress: Double { total > 0 ? 1 - remaining / total : 0 }

    func toggle() {
        if let endDate {
            pausedRemaining = max(0, endDate.timeIntervalSinceNow)
            self.endDate = nil
            stopTimer()
        } else {
            endDate = Date().addingTimeInterval(remaining)
            pausedRemaining = nil
            startTimer()
        }
    }

    func reset() {
        endDate = nil
        pausedRemaining = nil
        stopTimer()
    }

    /// Ends the current phase early and moves to the next one (not counted as a finished session).
    func skip() {
        reset()
        phase = phase == .focus ? .rest : .focus
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTick() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func onTick() {
        tick &+= 1
        guard remaining <= 0 else { return }
        NSSound(named: phase == .focus ? "Glass" : "Hero")?.play()
        if phase == .focus {
            if defaults.string(forKey: "focusSessionsDay") != Self.today { sessionsToday = 0 }
            sessionsToday += 1
            defaults.set(sessionsToday, forKey: "focusSessions")
            defaults.set(Self.today, forKey: "focusSessionsDay")
        }
        skip()
    }

    private static var today: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}

// MARK: - System stats

@MainActor
final class SystemStats: ObservableObject {
    static let shared = SystemStats()

    @Published private(set) var cpu: Double = 0           // 0...1
    @Published private(set) var memoryUsed: UInt64 = 0
    let memoryTotal = ProcessInfo.processInfo.physicalMemory
    @Published private(set) var battery: Int?             // percent; nil on Macs without a battery
    @Published private(set) var charging = false
    @Published private(set) var diskFree: Int64 = 0
    @Published private(set) var diskTotal: Int64 = 0

    private var timer: Timer?
    private var lastTicks: (busy: UInt64, total: UInt64)?
    /// Free space barely changes and asking for it is costly (it consults purgeable space).
    private var lastDiskSample = Date.distantPast

    /// Sampling only runs while the stats widget is visible.
    func setActive(_ active: Bool) {
        if active, timer == nil {
            sample()
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sample() }
            }
        } else if !active {
            timer?.invalidate()
            timer = nil
            lastTicks = nil
            lastDiskSample = .distantPast
        }
    }

    private func sample() {
        sampleCPU()
        sampleMemory()
        sampleBattery()
        if Date().timeIntervalSince(lastDiskSample) >= 60 {
            lastDiskSample = Date()
            sampleDisk()
        }
    }

    private func sampleCPU() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice, total = busy + idle
        if let last = lastTicks, total > last.total {
            cpu = Double(busy - last.busy) / Double(total - last.total)
        }
        lastTicks = (busy, total)
    }

    private func sampleMemory() {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let page = UInt64(vm_kernel_page_size)
        // Matches Activity Monitor's "Memory Used": app memory + wired + compressed.
        let app = UInt64(vm.internal_page_count) &- UInt64(vm.purgeable_count)
        memoryUsed = (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * page
    }

    private func sampleBattery() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { battery = nil; return }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            battery = cur * 100 / max
            charging = d[kIOPSIsChargingKey] as? Bool ?? false
            return
        }
        battery = nil
    }

    private func sampleDisk() {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys) else { return }
        diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
        diskTotal = Int64(v.volumeTotalCapacity ?? 0)
    }
}

// MARK: - Now playing (Spotify / Apple Music via AppleScript — all local, no internet)

@MainActor
final class NowPlaying: ObservableObject {
    static let shared = NowPlaying()

    struct Track: Equatable {
        var app: String          // "Spotify" or "Music"
        var bundleID: String
        var title: String
        var artist: String
        var album: String
        var playing: Bool
        var position: Double     // seconds
        var duration: Double     // seconds
    }

    static let players: [(name: String, bundleID: String)] = [
        ("Spotify", "com.spotify.client"),
        ("Music", "com.apple.Music"),
    ]

    @Published private(set) var track: Track?
    /// Set when macOS refused permission to talk to a player.
    @Published private(set) var blockedApp: String?
    @Published private(set) var runningPlayer: String?
    private var timer: Timer?

    func setActive(_ active: Bool) {
        if active, timer == nil {
            refresh()
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        } else if !active {
            timer?.invalidate()
            timer = nil
        }
    }

    func refresh() {
        var found: [Track] = []
        blockedApp = nil
        runningPlayer = nil
        for p in Self.players where Self.isRunning(p.bundleID) {
            runningPlayer = runningPlayer ?? p.name
            // Only talk to apps that are already open: "tell application" would launch them.
            let script = """
            tell application id "\(p.bundleID)"
                if player state is stopped then return "stopped"
                set t to current track
                return {name of t, artist of t, album of t, player state as string, player position, duration of t}
            end tell
            """
            var error: NSDictionary?
            guard let result = NSAppleScript(source: script)?.executeAndReturnError(&error) else {
                if let code = error?[NSAppleScript.errorNumber] as? Int, code == -1743 { blockedApp = p.name }
                continue
            }
            guard result.numberOfItems >= 6 else { continue }
            var duration = result.atIndex(6)?.doubleValue ?? 0
            if p.name == "Spotify" { duration /= 1000 } // Spotify reports milliseconds
            found.append(Track(app: p.name, bundleID: p.bundleID,
                               title: result.atIndex(1)?.stringValue ?? "",
                               artist: result.atIndex(2)?.stringValue ?? "",
                               album: result.atIndex(3)?.stringValue ?? "",
                               playing: result.atIndex(4)?.stringValue == "playing",
                               position: result.atIndex(5)?.doubleValue ?? 0,
                               duration: duration))
        }
        let best = found.first(where: \.playing) ?? found.first
        if best != track { track = best }
    }

    func send(_ command: String) {
        guard let t = track else { return }
        var error: NSDictionary?
        NSAppleScript(source: "tell application id \"\(t.bundleID)\" to \(command)")?.executeAndReturnError(&error)
        refresh()
    }

    func playPause() { send("playpause") }
    func nextTrack() { send("next track") }
    func previousTrack() { send("previous track") }

    func openPlayer() {
        let id = track?.bundleID ?? Self.players.first { Self.isRunning($0.bundleID) }?.bundleID ?? Self.players[0].bundleID
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }
}
