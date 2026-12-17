import Testing
import AppKit
@testable import LiveWallpaper

@Suite("Widget resize, ids and actions")
@MainActor
struct WidgetBehaviourTests {
    init() { TestEnv.isolate() } // some checks below create the app's stores
    let natural = CGSize(width: 300, height: 120)
    let anchor = NSPoint(x: 1000, y: 500)

    @Test(arguments: Corner.allCases)
    func draggingAwayFromTheAnchorGrows(corner: Corner) {
        // Pointer 450 × 180 away from the anchor, in the corner's direction: 150%.
        let mouse = NSPoint(x: anchor.x + (corner.leading ? -450 : 450), y: anchor.y + (corner.top ? 180 : -180))
        let r = ResizeOverlayView.resize(corner: corner, anchor: anchor, mouse: mouse, natural: natural)
        #expect(r.scale == 1.5)
        // The anchored (opposite) corner doesn't move.
        let m = WidgetContainerView.margin
        let w: CGFloat = 450, h: CGFloat = 180
        let frame = NSRect(x: r.windowTopLeft.x + m, y: r.windowTopLeft.y - m - h, width: w, height: h)
        #expect((corner.leading ? frame.maxX : frame.minX) == anchor.x)
        #expect((corner.top ? frame.minY : frame.maxY) == anchor.y)
    }

    @Test func theLargerDirectionWins() {
        let r = ResizeOverlayView.resize(corner: .bottomTrailing, anchor: anchor,
                                         mouse: NSPoint(x: anchor.x + 330, y: anchor.y - 240), natural: natural)
        #expect(r.scale == 2.0) // 240/120 beats 330/300
    }

    @Test func sizeStaysWithinLimits() {
        let tiny = ResizeOverlayView.resize(corner: .bottomTrailing, anchor: anchor, mouse: anchor, natural: natural)
        #expect(tiny.scale == CGFloat(WidgetStore.scaleRange.lowerBound))
        let huge = ResizeOverlayView.resize(corner: .bottomTrailing, anchor: anchor,
                                            mouse: NSPoint(x: anchor.x + 5000, y: anchor.y - 5000), natural: natural)
        #expect(huge.scale == CGFloat(WidgetStore.scaleRange.upperBound))
    }

    @Test func windowAddsTheMarginAllRound() {
        let s = WidgetContainerView.windowSize(for: CGSize(width: 100, height: 50))
        #expect(s == CGSize(width: 100 + 2 * WidgetContainerView.margin, height: 50 + 2 * WidgetContainerView.margin))
    }

    @Test func widgetsAreKeptOnScreen() {
        let main = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let left = NSRect(x: -1512, y: 200, width: 1512, height: 982)
        // The reported bug: placed with its left edge 24 pt from the right of the screen.
        let stuck = NSRect(x: 2536, y: 1214, width: 272, height: 188)
        #expect(WidgetManager.keepOnScreen(stuck, screens: [main]) == NSRect(x: 2288, y: 1214, width: 272, height: 188))
        // Already on screen: untouched.
        let fine = NSRect(x: 100, y: 100, width: 300, height: 200)
        #expect(WidgetManager.keepOnScreen(fine, screens: [main, left]) == fine)
        // Above the top and past the left edge of the other display.
        let off = NSRect(x: -1600, y: 1100, width: 300, height: 200)
        #expect(WidgetManager.keepOnScreen(off, screens: [main, left]) == NSRect(x: -1512, y: 982, width: 300, height: 200))
        // On no screen at all (a display was unplugged): brought to the first one.
        let gone = NSRect(x: 5000, y: 5000, width: 300, height: 200)
        let back = WidgetManager.keepOnScreen(gone, screens: [main, left])
        #expect(main.contains(back))
    }

    @Test func widgetKeysRoundTrip() {
        for kind in WidgetKind.allCases {
            #expect(WidgetID(key: WidgetID.builtIn(kind).key) == .builtIn(kind))
        }
        let u = UUID()
        #expect(WidgetID(key: WidgetID.custom(u).key) == .custom(u))
        #expect(WidgetID(key: "custom.not-a-uuid") == nil)
        #expect(WidgetID(key: "nonsense") == nil)
        // Saved positions from before custom widgets used the raw kind names.
        #expect(WidgetID.builtIn(.clock).key == "clock")
    }

    @Test func clickActionsForBuiltInWidgets() {
        #expect(WidgetAction.title(for: .builtIn(.stats)) == "Open Activity Monitor")
        #expect(WidgetAction.title(for: .builtIn(.countdown)) != nil)
        #expect(WidgetAction.title(for: .builtIn(.clock))?.hasPrefix("Open") == true)
        // Widgets full of their own controls open nothing on click.
        for kind in [WidgetKind.todo, .focus, .launcher] {
            #expect(WidgetAction.title(for: .builtIn(kind)) == nil, "\(kind)")
        }
    }

    @Test func customWidgetWithoutResultsOpensNothing() {
        #expect(WidgetAction.title(for: .custom(UUID())) == nil)
    }

    @Test func activityMonitorIsInstalled() {
        // The System widget's click target.
        #expect(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") != nil)
    }
}
