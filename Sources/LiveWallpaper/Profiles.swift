import AppKit

/// When a profile switches on by itself.
struct ProfileSchedule: Codable, Hashable {
    var enabled = false
    var start = 9 * 60          // minutes after midnight
    var end = 18 * 60
    var weekdays: Set<Int> = [2, 3, 4, 5, 6] // Calendar weekdays: 1 = Sunday … 7 = Saturday

    func matches(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled, start != end else { return false }
        let c = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        let minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if start < end {
            return weekdays.contains(c.weekday ?? 0) && minute >= start && minute < end
        }
        // Overnight (e.g. 22:00–02:00): the part after midnight belongs to the previous day.
        if minute >= start { return weekdays.contains(c.weekday ?? 0) }
        if minute < end {
            let yesterday = ((c.weekday ?? 1) + 5) % 7 + 1
            return weekdays.contains(yesterday)
        }
        return false
    }
}

/// A saved desktop setup: what plays, how, which widgets show, and when to switch to it.
struct Profile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var symbol: String = "briefcase"

    // Wallpaper
    var playlistID: UUID?       // nil = all wallpapers
    var wallpaper: String?      // optional wallpaper to start on
    var rotationMinutes = 0
    var shuffle = false
    var muted = true
    var paused = false
    var scaling = Scaling.fill.rawValue
    var hideIcons = false

    // Widgets
    var widgets: [String] = []

    // Automatic switching
    var schedule = ProfileSchedule()
    var onExternalDisplay = false

    /// The parts that change the desktop (not name, icon or triggers).
    var setup: [String] {
        [playlistID?.uuidString ?? "", wallpaper ?? "", "\(rotationMinutes)", "\(shuffle)", "\(muted)",
         "\(paused)", scaling, "\(hideIcons)", widgets.sorted().joined(separator: ",")]
    }

    static let symbols = ["briefcase", "laptopcomputer", "book", "paintbrush", "gamecontroller",
                          "music.note", "moon.stars", "sun.max", "cup.and.saucer", "person.2", "film", "leaf"]
}

@MainActor
final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()

    private let defaults = UserDefaults.standard
    private let wallpapers = WallpaperStore.shared
    private let widgetStore = WidgetStore.shared

    @Published private(set) var profiles: [Profile] {
        didSet { defaults.set(try? JSONEncoder().encode(profiles), forKey: "profiles") }
    }
    @Published private(set) var activeID: UUID? {
        didSet { defaults.set(activeID?.uuidString, forKey: "activeProfile") }
    }
    var active: Profile? { profiles.first { $0.id == activeID } }

    private init() {
        profiles = defaults.data(forKey: "profiles")
            .flatMap { try? JSONDecoder().decode([Profile].self, from: $0) } ?? []
        activeID = defaults.string(forKey: "activeProfile").flatMap(UUID.init(uuidString:))
    }

    func profile(_ id: UUID) -> Profile? { profiles.first { $0.id == id } }

    // MARK: Create / edit

    /// A new profile holding the desktop exactly as it is now.
    @discardableResult
    func createFromCurrent(name: String? = nil) -> Profile {
        var p = Profile(name: name ?? "Profile \(profiles.count + 1)")
        fill(&p)
        profiles.append(p)
        activeID = p.id
        return p
    }

    /// Replaces a profile's setup with the current desktop, keeping its name, icon and triggers.
    func updateFromCurrent(_ id: UUID) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        fill(&profiles[i])
    }

    func update(_ p: Profile) {
        guard let i = profiles.firstIndex(where: { $0.id == p.id }) else { return }
        let setupChanged = profiles[i].setup != p.setup
        profiles[i] = p
        if setupChanged && p.id == activeID { apply(p.id) } // edits to the active profile show right away
    }

    func delete(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        if activeID == id { activeID = nil }
    }

    func move(_ id: UUID, by offset: Int) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles.swapAt(i, min(max(i + offset, 0), profiles.count - 1))
    }

    private func fill(_ p: inout Profile) {
        p.playlistID = wallpapers.activePlaylistID
        p.wallpaper = wallpapers.current?.path
        p.rotationMinutes = wallpapers.rotationMinutes
        p.shuffle = wallpapers.shuffle
        p.muted = wallpapers.muted
        p.paused = wallpapers.paused
        p.scaling = wallpapers.scaling.rawValue
        p.hideIcons = wallpapers.hideDesktopIcons
        p.widgets = WidgetKind.allCases.filter(widgetStore.isOn).map(\.rawValue)
    }

    /// Ready-made Work / Chill / Presenting profiles built from the current library.
    func createStarters() {
        var work = Profile(name: "Work", symbol: "briefcase")
        work.widgets = [WidgetKind.clock, .todo, .focus, .stats].map(\.rawValue)
        work.rotationMinutes = 60
        work.schedule = ProfileSchedule(enabled: false, start: 9 * 60, end: 18 * 60, weekdays: [2, 3, 4, 5, 6])

        var chill = Profile(name: "Chill", symbol: "moon.stars")
        chill.widgets = [WidgetKind.clock, .nowPlaying].map(\.rawValue)
        chill.rotationMinutes = 30
        chill.shuffle = true

        var presenting = Profile(name: "Presenting", symbol: "person.2")
        presenting.paused = true
        presenting.hideIcons = true
        presenting.wallpaper = wallpapers.current?.path

        for var p in [work, chill, presenting] {
            p.playlistID = nil
            p.scaling = wallpapers.scaling.rawValue
            profiles.append(p)
        }
    }

    // MARK: Apply

    func apply(_ id: UUID) {
        guard let p = profile(id) else { return }
        wallpapers.rotationMinutes = p.rotationMinutes
        wallpapers.shuffle = p.shuffle
        wallpapers.muted = p.muted
        wallpapers.paused = p.paused
        wallpapers.scaling = Scaling(rawValue: p.scaling) ?? .fill
        wallpapers.hideDesktopIcons = p.hideIcons

        let playlist = p.playlistID.flatMap { pid in wallpapers.playlists.contains { $0.id == pid } ? pid : nil }
        let start = p.wallpaper.map { URL(fileURLWithPath: $0) }
            .flatMap { wallpapers.items.contains($0) && !wallpapers.isMissing($0) ? $0 : nil }
        wallpapers.play(playlist: playlist, startingAt: start)

        widgetStore.enabled = Set(p.widgets.compactMap(WidgetKind.init(rawValue:)))
        widgetStore.hidden = false
        activeID = p.id
    }

    /// Profile for ⌃⌥⌘1…5.
    func apply(number n: Int) {
        guard n >= 1, n <= profiles.count else { return }
        apply(profiles[n - 1].id)
    }

    // MARK: Automatic switching (called by Automation)

    private var lastScheduledID: UUID?
    private var lastHadExternal: Bool?
    private var beforeDisplayID: UUID?

    /// Switches when a schedule starts. Only acts on a change, so a profile you
    /// pick by hand stays until the next scheduled one begins.
    func checkSchedule(now: Date = Date()) {
        let scheduled = profiles.first { $0.schedule.matches(now) }?.id
        defer { lastScheduledID = scheduled }
        guard scheduled != lastScheduledID, let scheduled, scheduled != activeID else { return }
        apply(scheduled)
    }

    /// Switches when an external display is plugged in, and back when it's unplugged.
    func checkDisplays() {
        let external = NSScreen.screens.contains { screen in
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(n.uint32Value) == 0
        }
        defer { lastHadExternal = external }
        guard let before = lastHadExternal, before != external else { return }
        if external, let target = profiles.first(where: \.onExternalDisplay), target.id != activeID {
            beforeDisplayID = activeID
            apply(target.id)
        } else if !external, let previous = beforeDisplayID {
            beforeDisplayID = nil
            if profile(previous) != nil { apply(previous) }
        }
    }
}
