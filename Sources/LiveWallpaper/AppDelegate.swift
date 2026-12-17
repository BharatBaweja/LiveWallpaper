import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = WallpaperStore.shared
    private var engine: WallpaperEngine!
    private var automation: Automation!
    private let hotKeys = HotKeys()
    private var settingsWindow: NSWindow?
    private let widgets = WidgetStore.shared
    private var widgetManager: WidgetManager!
    private var statusItem: NSStatusItem!
    private var libraryWindow: NSWindow?

    /// A menu-bar-only app shows no main menu, but text fields still need one for
    /// ⌘C, ⌘V, ⌘X, ⌘A and ⌘Z to work.
    private static func editingMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        engine = WallpaperEngine(store: store)
        automation = Automation(store: store)
        widgetManager = WidgetManager(store: widgets)
        NSApp.mainMenu = Self.editingMenu()
        registerShortcuts()
        ScreensaverSupport.shared.start(store: store)
        Updater.shared.start()
        LoginItem.enableByDefault()
        DistributedNotificationCenter.default().addObserver(
            forName: RemoteCommand.notification, object: nil, queue: .main) { [weak self] note in
            guard let cmd = note.object as? String else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                RemoteCommand.run(cmd, store: self.store, app: self)
            }
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "play.rectangle.on.rectangle",
                                           accessibilityDescription: "Live Wallpaper")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        if store.items.isEmpty { showLibrary() }
    }

    private func registerShortcuts() {
        let store = self.store
        hotKeys.register(.init(keyCode: KeyCode.right, symbol: "→", title: "Next wallpaper") { store.next() })
        hotKeys.register(.init(keyCode: KeyCode.left, symbol: "←", title: "Previous wallpaper") { store.previous() })
        hotKeys.register(.init(keyCode: KeyCode.p, symbol: "P", title: "Pause / resume") { store.paused.toggle() })
        hotKeys.register(.init(keyCode: KeyCode.m, symbol: "M", title: "Mute / unmute") { store.muted.toggle() })
        hotKeys.register(.init(keyCode: KeyCode.l, symbol: "L", title: "Open Library") { [weak self] in self?.showLibrary() })
        let widgets = self.widgets
        hotKeys.register(.init(keyCode: KeyCode.w, symbol: "W", title: "Show / hide widgets") { widgets.hidden.toggle() })
        for (i, key) in KeyCode.digits.enumerated() {
            hotKeys.register(.init(keyCode: key, symbol: "\(i + 1)", title: "Profile \(i + 1)") {
                ProfileStore.shared.apply(number: i + 1)
            })
        }
    }

    /// Opening the app again (Finder, Launchpad, Spotlight, Dock) while it's
    /// already running shows the Library, since a menu bar app has no window otherwise.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLibrary()
        return true
    }

    // MARK: Menu (rebuilt each time it opens so it always reflects current state)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let title = store.current.map { "Now: \($0.lastPathComponent)" } ?? "No live wallpaper"
        let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if store.current != nil, !store.paused, let reason = store.autoPauseReason {
            let note = NSMenuItem(title: "Paused automatically — \(reason)", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
        }
        menu.addItem(.separator())

        menu.addItem(item("Open Library…", #selector(showLibrary), key: "l"))
        menu.addItem(item("Add Wallpapers…", #selector(addWallpapers), key: "o"))

        let choose = NSMenuItem(title: "Choose Wallpaper", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if store.items.isEmpty {
            let empty = NSMenuItem(title: "Library is empty", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sub.addItem(empty)
        }
        for url in store.items {
            let i = item(url.lastPathComponent, #selector(chooseWallpaper(_:)))
            i.representedObject = url
            i.state = store.current == url ? .on : .off
            i.isEnabled = !store.isMissing(url)
            sub.addItem(i)
        }
        choose.submenu = sub
        menu.addItem(choose)
        let playlistItem = NSMenuItem(title: "Playlist", action: nil, keyEquivalent: "")
        let playlistMenu = NSMenu()
        let all = item("All Wallpapers", #selector(choosePlaylist(_:)))
        all.state = store.activePlaylistID == nil ? .on : .off
        playlistMenu.addItem(all)
        if !store.playlists.isEmpty { playlistMenu.addItem(.separator()) }
        for p in store.playlists {
            let i = item("\(p.name) (\(p.paths.count))", #selector(choosePlaylist(_:)))
            i.representedObject = p.id
            i.state = store.activePlaylistID == p.id ? .on : .off
            i.isEnabled = !p.paths.isEmpty
            playlistMenu.addItem(i)
        }
        playlistItem.submenu = playlistMenu
        menu.addItem(playlistItem)
        menu.addItem(item("Next Wallpaper", #selector(nextWallpaper), key: "n"))
        menu.addItem(item("Previous Wallpaper", #selector(previousWallpaper), key: "b"))
        menu.addItem(.separator())

        let pause = item(store.paused ? "Resume" : "Pause", #selector(togglePause), key: "p")
        pause.isEnabled = store.current != nil
        menu.addItem(pause)
        let mute = item("Mute Sound", #selector(toggleMute), key: "m")
        mute.state = store.muted ? .on : .off
        menu.addItem(mute)

        let scaling = NSMenuItem(title: "Scaling", action: nil, keyEquivalent: "")
        let scaleMenu = NSMenu()
        for s in Scaling.allCases {
            let i = item(s.title, #selector(setScaling(_:)))
            i.representedObject = s.rawValue
            i.state = store.scaling == s ? .on : .off
            scaleMenu.addItem(i)
        }
        scaling.submenu = scaleMenu
        menu.addItem(scaling)

        let speed = NSMenuItem(title: "Speed", action: nil, keyEquivalent: "")
        let speedMenu = NSMenu()
        for (value, title) in [(0.25, "¼×"), (0.5, "½×"), (0.75, "¾×"), (1.0, "Normal"), (1.25, "1¼×"), (1.5, "1½×")] {
            let i = item(title, #selector(setSpeed(_:)))
            i.representedObject = value
            i.state = abs(store.playbackSpeed - value) < 0.01 ? .on : .off
            speedMenu.addItem(i)
        }
        speed.submenu = speedMenu
        menu.addItem(speed)

        let transition = NSMenuItem(title: "Transition", action: nil, keyEquivalent: "")
        let transitionMenu = NSMenu()
        for t in Transition.allCases {
            let i = item(t.title, #selector(setTransition(_:)))
            i.representedObject = t.rawValue
            i.state = store.transition == t ? .on : .off
            transitionMenu.addItem(i)
        }
        transition.submenu = transitionMenu
        menu.addItem(transition)

        if NSScreen.screens.count > 1 {
            let displays = NSMenuItem(title: "Displays", action: nil, keyEquivalent: "")
            let displayMenu = NSMenu()
            for m in DisplayMode.allCases {
                let i = item(m.title, #selector(setDisplayMode(_:)))
                i.representedObject = m.rawValue
                i.state = store.displayMode == m ? .on : .off
                displayMenu.addItem(i)
            }
            displays.submenu = displayMenu
            menu.addItem(displays)
        }

        let off = item("Turn Off Live Wallpaper", #selector(turnOff))
        off.isEnabled = store.current != nil
        menu.addItem(off)
        menu.addItem(.separator())

        let profiles = ProfileStore.shared
        let profileItem = NSMenuItem(title: profiles.active.map { "Profile: \($0.name)" } ?? "Profile", action: nil, keyEquivalent: "")
        let profileMenu = NSMenu()
        for (i, p) in profiles.profiles.enumerated() {
            let pi = item(p.name, #selector(applyProfile(_:)))
            pi.representedObject = p.id
            pi.state = profiles.activeID == p.id ? .on : .off
            pi.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)
            if i < 5 {
                pi.keyEquivalent = "\(i + 1)"
                pi.keyEquivalentModifierMask = [.control, .option, .command]
            }
            profileMenu.addItem(pi)
        }
        if !profiles.profiles.isEmpty { profileMenu.addItem(.separator()) }
        profileMenu.addItem(item("Save Current Setup as Profile", #selector(saveProfile)))
        profileMenu.addItem(item("Manage Profiles…", #selector(showProfiles)))
        profileItem.submenu = profileMenu
        menu.addItem(profileItem)

        let icons = item("Hide Desktop Icons", #selector(toggleHideIcons))
        icons.state = store.hideDesktopIcons ? .on : .off
        menu.addItem(icons)

        let widgetItem = NSMenuItem(title: "Widgets", action: nil, keyEquivalent: "")
        let widgetMenu = NSMenu()
        widgetMenu.addItem(item("Choose Widgets…", #selector(showWidgets)))
        widgetMenu.addItem(.separator())
        for kind in WidgetKind.allCases {
            let i = item(kind.title, #selector(toggleWidget(_:)))
            i.representedObject = kind.rawValue
            i.state = widgets.isOn(kind) ? .on : .off
            widgetMenu.addItem(i)
        }
        if !widgets.customWidgets.isEmpty {
            widgetMenu.addItem(.separator())
            for w in widgets.customWidgets {
                let i = item(w.name, #selector(toggleCustomWidget(_:)))
                i.representedObject = w.id
                i.state = w.on ? .on : .off
                widgetMenu.addItem(i)
            }
        }
        widgetMenu.addItem(.separator())
        let hide = item(widgets.hidden ? "Show Widgets" : "Hide Widgets", #selector(toggleWidgetsHidden))
        hide.isEnabled = widgets.activeCount > 0
        widgetMenu.addItem(hide)
        widgetMenu.addItem(item("Reset Widget Positions", #selector(resetWidgetPositions)))
        widgetItem.submenu = widgetMenu
        menu.addItem(widgetItem)
        if let r = Updater.shared.available {
            menu.addItem(item("Install Update \(r.version)…", #selector(installUpdate)))
        }
        menu.addItem(item("Check for Updates…", #selector(checkForUpdates)))
        if !ScreensaverSupport.shared.isSelected {
            menu.addItem(item("Use as Screen Saver", #selector(useAsScreenSaver)))
        }
        menu.addItem(item("Settings…", #selector(showSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("About Live Wallpaper \(Updater.currentVersion)", #selector(showAbout)))
        menu.addItem(item("Quit Live Wallpaper", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    // MARK: Actions

    @objc func showLibrary() {
        if libraryWindow == nil {
            let view = LibraryView(store: store,
                                   onAdd: { [weak self] in self?.addWallpapers() },
                                   onSettings: { [weak self] in self?.showSettings() })
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Live Wallpaper Library"
            w.setContentSize(NSSize(width: 1000, height: 620))
            w.isReleasedWhenClosed = false
            w.center()
            libraryWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        libraryWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(store: store, widgets: widgets, shortcuts: hotKeys.shortcuts,
                                    onOpenWidgets: { [weak self] in self?.showWidgets() })
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Live Wallpaper Settings"
            w.setContentSize(NSSize(width: 520, height: min(760, (NSScreen.main?.visibleFrame.height ?? 800) - 80)))
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func addWallpapers() {
        let added = store.add(MediaPicker.pick())
        // Start playing right away if nothing is set yet.
        if store.current == nil, let first = added.first { store.current = first }
    }

    @objc func chooseWallpaper(_ sender: NSMenuItem) {
        store.current = sender.representedObject as? URL
    }

    @objc func choosePlaylist(_ sender: NSMenuItem) { store.play(playlist: sender.representedObject as? UUID) }
    @objc func nextWallpaper() { store.next() }
    @objc func toggleWidget(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = WidgetKind(rawValue: raw) else { return }
        widgets.set(kind, on: !widgets.isOn(kind))
        if widgets.isOn(kind) { widgets.hidden = false }
    }
    @objc func checkForUpdates() { Updater.shared.check(userInitiated: true) }
    @objc func installUpdate() { if let r = Updater.shared.available { Updater.shared.install(r) } }

    @objc func toggleCustomWidget(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let w = widgets.custom(id) else { return }
        widgets.setCustom(id, on: !w.on)
        if !w.on { widgets.hidden = false }
    }
    @objc func applyProfile(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { ProfileStore.shared.apply(id) }
    }
    @objc func saveProfile() {
        LibraryUI.shared.expandedProfile = ProfileStore.shared.createFromCurrent().id
        showProfiles()
    }
    @objc func showProfiles() {
        LibraryUI.shared.selection = .profiles
        showLibrary()
    }
    @objc func toggleHideIcons() { store.hideDesktopIcons.toggle() }
    @objc func showWidgets() {
        LibraryUI.shared.selection = .widgets
        showLibrary()
    }
    @objc func toggleWidgetsHidden() { widgets.hidden.toggle() }
    @objc func resetWidgetPositions() { widgets.resetPositions() }
    @objc func previousWallpaper() { store.previous() }
    @objc func togglePause() { store.paused.toggle() }
    @objc func toggleMute() { store.muted.toggle() }
    @objc func turnOff() { store.current = nil }
    @objc func toggleSync() { store.syncSystemWallpaper.toggle() }

    @objc func setScaling(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let s = Scaling(rawValue: raw) {
            store.scaling = s
        }
    }

    @objc func setSpeed(_ sender: NSMenuItem) {
        if let v = sender.representedObject as? Double { store.playbackSpeed = v }
    }

    @objc func setTransition(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let t = Transition(rawValue: raw) { store.transition = t }
    }

    @objc func setDisplayMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let m = DisplayMode(rawValue: raw) { store.displayMode = m }
    }

    @objc func toggleLogin() {
        AppDefaults.store.set(true, forKey: LoginItem.chosenKey)
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = "\(error.localizedDescription)\n\nMove Live Wallpaper.app to your Applications folder and try again, or add it in System Settings › General › Login Items."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc func quit() { NSApp.terminate(nil) }

    @objc func useAsScreenSaver() {
        if !ScreensaverSupport.shared.useAsScreenSaver() {
            ScreensaverSupport.shared.openScreenSaverSettings()
        }
    }

    @objc func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let credits = NSAttributedString(
            string: "Live video wallpapers, widgets and a screensaver for macOS.\ngithub.com/BharatBaweja/LiveWallpaper",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}

/// Launch at Login is on unless you turn it off.
@MainActor
enum LoginItem {
    static let chosenKey = "launchAtLoginChosen"

    /// The first time the installed app runs, adds it to the login items.
    static func enableByDefault() {
        let d = AppDefaults.store
        guard !d.bool(forKey: chosenKey),
              Bundle.main.bundlePath.hasPrefix("/Applications/") else { return } // not a copy run from elsewhere
        d.set(true, forKey: chosenKey)
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }

    static func set(_ on: Bool) {
        AppDefaults.store.set(true, forKey: chosenKey)
        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
    }
}
