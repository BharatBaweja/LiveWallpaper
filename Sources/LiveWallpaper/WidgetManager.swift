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

        for panel in panels.values { scheduleLayout(panel) }

        if store.layoutGeneration != layoutGeneration {
            layoutGeneration = store.layoutGeneration
            layOut(onlyOffscreen: false)
        } else if created {
            layOut(onlyOffscreen: true)
        }
    }

    private func makePanel(_ kind: WidgetID) -> WidgetPanel {
        let panel = WidgetPanel(id: kind)
        // The window doesn't size itself to the SwiftUI content (at some scales the two kept
        // re-measuring each other and crashed). The widget reports its natural size, and the
        // window is laid out from that and the scale, after SwiftUI has finished updating.
        let container = WidgetContainerView(id: kind) { [weak self, weak panel] size in
            guard let self, let panel else { return }
            let n = CGSize(width: size.width.rounded(), height: size.height.rounded())
            guard n.width > 0, n.height > 0, self.naturalSizes[kind] != n else { return }
            self.naturalSizes[kind] = n
            self.scheduleLayout(panel)
        }
        panel.contentView = container
        naturalSizes[kind] = container.host.fittingSize
        applyLayout(panel)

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

    private var naturalSizes: [WidgetID: CGSize] = [:]
    private var pendingLayout = Set<WidgetID>()

    /// Lays the panel out on the next turn of the run loop. Resizing a window from inside a
    /// SwiftUI update makes SwiftUI lay out again inside that update, which never finishes.
    private func scheduleLayout(_ panel: WidgetPanel) {
        guard pendingLayout.insert(panel.id).inserted else { return }
        DispatchQueue.main.async { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                self.pendingLayout.remove(panel.id)
                self.applyLayout(panel)
            }
        }
    }

    /// Sizes the panel for its widget's natural size and scale, keeping its saved top-left
    /// corner (or its current one).
    private func applyLayout(_ panel: WidgetPanel) {
        guard let container = panel.contentView as? WidgetContainerView,
              let n = naturalSizes[panel.id], n.width > 0, n.height > 0 else { return }
        let size = WidgetContainerView.windowSize(for: n)
        let topLeft = store.position(for: panel.id) ?? NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        let wanted = NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        let frame = Self.keepOnScreen(wanted, screens: NSScreen.screens.map(\.frame))
        if frame != wanted { store.setPosition(NSPoint(x: frame.minX, y: frame.maxY), for: panel.id) }
        if panel.frame != frame {
            placing = true
            panel.setFrame(frame, display: false)
            placing = false
        }
        container.arrange(size: n)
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
            let width = panelWidth(kind, panel)
            let x = columnRight - width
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
            columnWidth = max(columnWidth, width)
        }
    }

    /// The window's width, or a good guess while its widget hasn't been measured yet
    /// (a width of 0 here once put new widgets just past the right edge of the screen).
    private func panelWidth(_ id: WidgetID, _ panel: NSWindow) -> CGFloat {
        if panel.frame.width > 1 { return panel.frame.width }
        if let n = naturalSizes[id], n.width > 0 { return WidgetContainerView.windowSize(for: n).width }
        var base: CGFloat = 300
        if case .custom(let u) = id, let w = store.custom(u) { base = w.size.width }
        return (base * CGFloat(store.scale(for: id))).rounded() + 2 * WidgetContainerView.margin
    }

    /// Moves `frame` the least needed to sit wholly on the screen it overlaps most (or the
    /// first screen if it's on none). Frames bigger than the screen keep their top-left inside.
    nonisolated static func keepOnScreen(_ frame: NSRect, screens: [NSRect]) -> NSRect {
        guard !screens.isEmpty else { return frame }
        let screen = screens.max { a, b in
            let ia = a.intersection(frame), ib = b.intersection(frame)
            return ia.width * ia.height < ib.width * ib.height
        }!
        let target = screen.intersects(frame) ? screen : screens[0]
        var f = frame
        f.origin.x = max(target.minX, min(f.minX, target.maxX - f.width))
        f.origin.y = min(target.maxY - f.height, max(f.minY, target.minY))
        if f.maxY > target.maxY { f.origin.y = target.maxY - f.height }
        return f
    }

    private static func isOnScreen(_ topLeft: NSPoint) -> Bool {
        let probe = NSPoint(x: topLeft.x + 40, y: topLeft.y - 20) // a bit inside the header
        return NSScreen.screens.contains { $0.frame.contains(probe) }
    }
}
