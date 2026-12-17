import AppKit
import SwiftUI
import Combine

/// A borderless panel that sits just above the desktop icons — over the live wallpaper,
/// under every normal app window — and can take clicks and typing without activating the app.
final class WidgetPanel: NSPanel {
    let id: WidgetID

    init(id: WidgetID) {
        self.id = id
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 2) // above icons and the wallpaper
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true // only text fields take keyboard focus
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Creates, places and removes the widget windows to match WidgetStore.
@MainActor
final class WidgetManager {
    private let store: WidgetStore
    private var panels: [WidgetID: WidgetPanel] = [:]
    private var observers: [WidgetID: [NSObjectProtocol]] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var layoutGeneration: Int

    private let margin: CGFloat = 24
    private let gap: CGFloat = 16

    init(store: WidgetStore) {
        self.store = store
        layoutGeneration = store.layoutGeneration

        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.sync() }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layOut(onlyOffscreen: true) }
        }
        sync()
    }

    private func sync() {
        var created = false
        let wanted = store.hidden ? [] : store.activeIDs
        for id in wanted where panels[id] == nil {
            panels[id] = makePanel(id)
            created = true
        }
        for id in panels.keys where !wanted.contains(id) {
            observers.removeValue(forKey: id)?.forEach(NotificationCenter.default.removeObserver)
            panels.removeValue(forKey: id)?.orderOut(nil)
        }
        // Custom widgets can be hidden from screen sharing and screenshots.
        for (id, panel) in panels {
            if case .custom(let u) = id {
                panel.sharingType = (store.custom(u)?.hideFromSharing ?? true) ? .none : .readOnly
            }
        }
        SystemStats.shared.setActive(panels[.builtIn(.stats)] != nil)
        NowPlaying.shared.setActive(panels[.builtIn(.nowPlaying)] != nil)
        CustomWidgetRunner.shared.setActive(Set(panels.keys.compactMap { if case .custom(let u) = $0 { return u } else { return nil } }))

        if store.layoutGeneration != layoutGeneration {
            layoutGeneration = store.layoutGeneration
            layOut(onlyOffscreen: false)
        } else if created {
            layOut(onlyOffscreen: true)
        }
    }

    private func makePanel(_ kind: WidgetID) -> WidgetPanel {
        let panel = WidgetPanel(id: kind)
        // The window doesn't size itself to the SwiftUI content: with a scaled widget the two
        // could keep re-measuring each other until AppKit gave up and crashed. The widget
        // reports the size it needs, and the window is set to it once, top-left pinned.
        let host = NSHostingController(rootView: WidgetRoot(id: kind, onSize: { [weak self, weak panel] size in
            guard let self, let panel else { return }
            self.resize(panel, to: size)
        }))
        host.sizingOptions = []
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = .clear
        panel.contentViewController = host
        panel.setContentSize(host.view.fittingSize)

        let nc = NotificationCenter.default
        // Remember where the user drags it (top-left corner, so a growing to-do list keeps its header in place).
        var tokens: [NSObjectProtocol] = []
        tokens.append(nc.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let panel, self?.placing != true else { return }
                self?.store.setPosition(NSPoint(x: panel.frame.minX, y: panel.frame.maxY), for: kind)
            }
        })
        observers[kind] = tokens
        panel.orderFrontRegardless()
        return panel
    }

    private var placing = false

    /// Gives the panel a new size, keeping its saved top-left corner (or its current one).
    private func resize(_ panel: WidgetPanel, to size: CGSize) {
        guard panel.frame.size != size else { return }
        let topLeft = store.position(for: panel.id) ?? NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        placing = true
        panel.setFrame(NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height), display: true)
        placing = false
    }

    private func place(_ panel: NSWindow, topLeft: NSPoint) {
        placing = true
        panel.setFrameTopLeftPoint(topLeft)
        placing = false
    }

    /// Puts widgets at their saved spots; any without one (or whose spot is no longer
    /// on a screen) stack down the top-right of the main screen.
    private func layOut(onlyOffscreen: Bool) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        var cursorY = area.maxY - margin
        var columnRight = area.maxX - margin
        var columnWidth: CGFloat = 0

        for kind in store.activeIDs {
            guard let panel = panels[kind] else { continue }
            if let saved = store.position(for: kind), Self.isOnScreen(saved) {
                if !onlyOffscreen || panel.frame.maxY != saved.y || panel.frame.minX != saved.x {
                    place(panel, topLeft: saved)
                }
                continue
            }
            // Start a new column to the left when this one is full.
            if cursorY - panel.frame.height < area.minY + margin, columnWidth > 0 {
                columnRight -= columnWidth + gap
                cursorY = area.maxY - margin
                columnWidth = 0
            }
            let x = columnRight - panel.frame.width
            // Go below any widget already sitting in that top-right column.
            for (other, p) in panels where other != kind && p.frame.maxX > x && p.frame.minX < columnRight && area.intersects(p.frame) {
                if let saved = store.position(for: other), Self.isOnScreen(saved) {
                    cursorY = min(cursorY, p.frame.minY - gap)
                }
            }
            let topLeft = NSPoint(x: x, y: cursorY)
            place(panel, topLeft: topLeft)
            store.setPosition(topLeft, for: kind)
            cursorY -= panel.frame.height + gap
            columnWidth = max(columnWidth, panel.frame.width)
        }
    }

    private static func isOnScreen(_ topLeft: NSPoint) -> Bool {
        let probe = NSPoint(x: topLeft.x + 40, y: topLeft.y - 20) // a bit inside the header
        return NSScreen.screens.contains { $0.frame.contains(probe) }
    }
}
