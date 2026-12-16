import SwiftUI

/// Library › Profiles: saved desktop setups you can switch between by hand, by shortcut,
/// on a schedule, or when an external display is connected.
struct ProfilesPage: View {
    @ObservedObject var profiles: ProfileStore
    @ObservedObject var ui: LibraryUI

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Profiles").font(.title2.bold())
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if profiles.profiles.isEmpty {
                    Button("Create Starter Profiles") { profiles.createStarters() }
                }
                Button {
                    let p = profiles.createFromCurrent()
                    ui.expandedProfile = p.id
                } label: { Label("New Profile from Current Setup", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
            Divider()

            if profiles.profiles.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "rectangle.stack.badge.person.crop").font(.system(size: 44)).foregroundStyle(.secondary)
                    Text("No profiles yet").font(.title3)
                    Text("A profile saves your whole desktop — playlist, rotation, sound, widgets and desktop icons —\nso you can switch between setups like Work, Chill or Presenting in one click.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    HStack {
                        Button("Create Starter Profiles") { profiles.createStarters() }
                        Button("Save Current Setup as a Profile") { ui.expandedProfile = profiles.createFromCurrent().id }
                    }
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(Array(profiles.profiles.enumerated()), id: \.element.id) { index, p in
                            ProfileCard(profile: p, number: index + 1, profiles: profiles, ui: ui)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private var subtitle: String {
        if let a = profiles.active { return "Active: \(a.name) · ⌃⌥⌘1–5 switch between the first five" }
        return "Switch with a click, ⌃⌥⌘1–5, a schedule, or an external display"
    }
}

private struct ProfileCard: View {
    let profile: Profile
    let number: Int
    @ObservedObject var profiles: ProfileStore
    @ObservedObject var ui: LibraryUI
    @ObservedObject private var wallpapers = WallpaperStore.shared

    private var isActive: Bool { profiles.activeID == profile.id }
    private var expanded: Bool { ui.expandedProfile == profile.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: profile.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 11).fill(
                        LinearGradient(colors: isActive ? [.accentColor, .purple] : [.gray, .secondary],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(profile.name).font(.headline)
                        if number <= 5 {
                            Text("⌃⌥⌘\(number)").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if isActive {
                    Label("Active", systemImage: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                } else {
                    Button("Apply") { profiles.apply(profile.id) }.buttonStyle(.borderedProminent)
                }
                Button(expanded ? "Done" : "Edit") {
                    ui.expandedProfile = expanded ? nil : profile.id
                }
            }
            if expanded {
                Divider()
                editor
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(isActive ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.2), lineWidth: isActive ? 2 : 1))
    }

    private var summary: String {
        var parts: [String] = []
        let playlist = profile.playlistID.flatMap { id in wallpapers.playlists.first { $0.id == id }?.name }
        parts.append(playlist.map { "“\($0)”" } ?? "All wallpapers")
        if profile.rotationMinutes > 0 { parts.append("changes every \(Self.interval(profile.rotationMinutes))") }
        if profile.paused { parts.append("paused") }
        parts.append(profile.widgets.isEmpty ? "no widgets" : "\(profile.widgets.count) widget\(profile.widgets.count == 1 ? "" : "s")")
        if profile.hideIcons { parts.append("icons hidden") }
        if profile.schedule.enabled {
            parts.append("auto \(Self.time(profile.schedule.start))–\(Self.time(profile.schedule.end))")
        }
        if profile.onExternalDisplay { parts.append("on external display") }
        return parts.joined(separator: " · ")
    }

    // MARK: Editor

    private func bind<T>(_ kp: WritableKeyPath<Profile, T>) -> Binding<T> {
        Binding(get: { profile[keyPath: kp] },
                set: { var p = profile; p[keyPath: kp] = $0; profiles.update(p) })
    }

    @ViewBuilder
    private var editor: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                Text("Name").foregroundStyle(.secondary)
                HStack {
                    TextField("Profile name", text: bind(\.name)).frame(maxWidth: 260)
                    Picker("", selection: bind(\.symbol)) {
                        ForEach(Profile.symbols, id: \.self) { Image(systemName: $0).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            GridRow {
                Text("Wallpapers").foregroundStyle(.secondary)
                HStack {
                    Picker("", selection: bind(\.playlistID)) {
                        Text("All Wallpapers").tag(UUID?.none)
                        ForEach(wallpapers.playlists) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden().fixedSize()
                    Picker("", selection: bind(\.rotationMinutes)) {
                        ForEach([0, 5, 15, 30, 60, 180, 1440], id: \.self) {
                            Text($0 == 0 ? "Don’t rotate" : "Change every \(Self.interval($0))").tag($0)
                        }
                    }
                    .labelsHidden().fixedSize()
                    Toggle("Shuffle", isOn: bind(\.shuffle))
                }
            }
            GridRow {
                Text("Start on").foregroundStyle(.secondary)
                Picker("", selection: bind(\.wallpaper)) {
                    Text("Keep the current wallpaper").tag(String?.none)
                    ForEach(wallpapers.items, id: \.self) { Text($0.lastPathComponent).tag(Optional($0.path)) }
                }
                .labelsHidden().frame(maxWidth: 360)
            }
            GridRow {
                Text("Playback").foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Toggle("Muted", isOn: bind(\.muted))
                    Toggle("Paused (still image)", isOn: bind(\.paused))
                    Toggle("Hide desktop icons", isOn: bind(\.hideIcons))
                    Picker("", selection: bind(\.scaling)) {
                        ForEach(Scaling.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            GridRow {
                Text("Widgets").foregroundStyle(.secondary)
                widgetChips
            }
            GridRow {
                Text("Switch").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Toggle("On a schedule", isOn: bind(\.schedule.enabled))
                        if profile.schedule.enabled {
                            DatePicker("", selection: minutes(\.schedule.start), displayedComponents: .hourAndMinute)
                                .labelsHidden()
                            Text("to")
                            DatePicker("", selection: minutes(\.schedule.end), displayedComponents: .hourAndMinute)
                                .labelsHidden()
                            weekdayChips
                        }
                    }
                    Toggle("When an external display is connected (switches back when it’s unplugged)",
                           isOn: bind(\.onExternalDisplay))
                }
            }
        }
        .toggleStyle(.checkbox)

        HStack {
            Button("Update from Current Setup") { profiles.updateFromCurrent(profile.id) }
                .help("Save the desktop as it is now into this profile")
            Button { profiles.move(profile.id, by: -1) } label: { Image(systemName: "arrow.up") }
                .disabled(number == 1).help("Move up")
            Button { profiles.move(profile.id, by: 1) } label: { Image(systemName: "arrow.down") }
                .disabled(number == profiles.profiles.count).help("Move down")
            Spacer()
            Button("Delete Profile", role: .destructive) { profiles.delete(profile.id) }
        }
    }

    private var widgetChips: some View {
        HStack(spacing: 6) {
            ForEach(WidgetKind.allCases) { kind in
                let on = profile.widgets.contains(kind.rawValue)
                Button {
                    var p = profile
                    if on { p.widgets.removeAll { $0 == kind.rawValue } } else { p.widgets.append(kind.rawValue) }
                    profiles.update(p)
                } label: {
                    Image(systemName: kind.symbol)
                        .frame(width: 30, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor : Color.secondary.opacity(0.15)))
                        .foregroundStyle(on ? .white : .primary)
                }
                .buttonStyle(.plain)
                .help(kind.title)
            }
            ForEach(WidgetStore.shared.customWidgets) { w in
                let key = WidgetID.custom(w.id).key
                let on = profile.widgets.contains(key)
                Button {
                    var p = profile
                    if on { p.widgets.removeAll { $0 == key } } else { p.widgets.append(key) }
                    profiles.update(p)
                } label: {
                    Image(systemName: w.symbol)
                        .frame(width: 30, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor : Color.secondary.opacity(0.15)))
                        .foregroundStyle(on ? .white : .primary)
                }
                .buttonStyle(.plain)
                .help(w.name)
            }
        }
    }

    private var weekdayChips: some View {
        HStack(spacing: 3) {
            ForEach(Array(["S", "M", "T", "W", "T", "F", "S"].enumerated()), id: \.offset) { i, letter in
                let day = i + 1
                let on = profile.schedule.weekdays.contains(day)
                Button {
                    var p = profile
                    if on { p.schedule.weekdays.remove(day) } else { p.schedule.weekdays.insert(day) }
                    profiles.update(p)
                } label: {
                    Text(letter).font(.caption.bold())
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(on ? Color.accentColor : Color.secondary.opacity(0.15)))
                        .foregroundStyle(on ? .white : .primary)
                }
                .buttonStyle(.plain)
                .help(Calendar.current.weekdaySymbols[i])
            }
        }
    }

    /// Edits "minutes after midnight" with a time picker.
    private func minutes(_ kp: WritableKeyPath<Profile, Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(profile[keyPath: kp]) * 60) },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                var p = profile
                p[keyPath: kp] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                profiles.update(p)
            })
    }

    static func interval(_ m: Int) -> String {
        switch m {
        case 1440: return "day"
        case 60: return "hour"
        case let m where m % 60 == 0: return "\(m / 60) hours"
        default: return "\(m) min"
        }
    }

    static func time(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}
