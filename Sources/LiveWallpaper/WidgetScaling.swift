import AppKit
import SwiftUI
import Combine

/// A widget window's content: the SwiftUI widget laid out at its natural size inside a view
/// whose bounds AppKit scales. AppKit redraws text and shapes at the scaled size, so they
/// stay sharp (SwiftUI's scaleEffect magnifies a picture of them instead). On top sits the
/// resize box, which is not scaled, so its handles stay the same size at any zoom.
@MainActor
final class WidgetContainerView: NSView {
    /// Clear space around the widget, so the box's handles fit inside the window.
    static let margin: CGFloat = 8

    let id: WidgetID
    let host: NSHostingView<WidgetRoot>
    private let scaler = NSView()
    private let overlay: ResizeOverlayView
    private(set) var natural: CGSize = .zero

    init(id: WidgetID, onNaturalSize: @escaping (CGSize) -> Void) {
        self.id = id
        host = NSHostingView(rootView: WidgetRoot(id: id, onNaturalSize: onNaturalSize))
        overlay = ResizeOverlayView(id: id)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .clear
        host.sizingOptions = [] // the window never follows SwiftUI's size by itself
        scaler.wantsLayer = true
        scaler.addSubview(host)
        addSubview(scaler)
        addSubview(overlay)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The window size for a natural size at a scale.
    static func windowSize(natural n: CGSize, scale: Double) -> CGSize {
        CGSize(width: (n.width * scale).rounded() + 2 * margin, height: (n.height * scale).rounded() + 2 * margin)
    }

    /// Places the widget for its natural size and scale (call once the window has the size
    /// `windowSize` returns).
    func arrange(natural n: CGSize, scale: Double) {
        natural = n
        let m = Self.margin
        scaler.frame = NSRect(x: m, y: m, width: (n.width * scale).rounded(), height: (n.height * scale).rounded())
        scaler.bounds = NSRect(origin: .zero, size: n)
        host.frame = NSRect(origin: .zero, size: n)
        overlay.frame = bounds
        overlay.needsDisplay = true
    }
}

/// The box with corner handles shown around the selected widget. Dragging a handle resizes
/// the widget while the opposite corner stays where it is; the label resets it to 100%.
/// Lets every click through except on the handles and the label.
@MainActor
final class ResizeOverlayView: NSView {
    let id: WidgetID
    private var cancellables = Set<AnyCancellable>()
    private var dragging: Corner?
    /// The corner that stays put while dragging, in screen coordinates.
    private var anchor: NSPoint?

    init(id: WidgetID) {
        self.id = id
        super.init(frame: .zero)
        WidgetSelection.shared.$selected
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.needsDisplay = true }
            .store(in: &cancellables)
        WidgetStore.shared.$scales
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.needsDisplay = true }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var selected: Bool { WidgetSelection.shared.selected == id }
    private var scale: Double { WidgetStore.shared.scale(for: id) }
    private var box: NSRect { bounds.insetBy(dx: WidgetContainerView.margin, dy: WidgetContainerView.margin) }

    private func point(_ c: Corner) -> NSPoint {
        NSPoint(x: c.leading ? box.minX : box.maxX, y: c.top ? box.maxY : box.minY)
    }
    private func handleRect(_ c: Corner) -> NSRect {
        let p = point(c)
        return NSRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18) // a bigger target than it looks
    }
    private func corner(at p: NSPoint) -> Corner? { Corner.allCases.first { handleRect($0).contains(p) } }

    private var labelText: NSAttributedString {
        let s = "\(Int((scale * 100).rounded()))%" + (scale == 1 ? "" : "  ↺")
        return NSAttributedString(string: s, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ])
    }
    private var labelRect: NSRect {
        let size = labelText.size()
        let w = size.width + 16, h = size.height + 6
        return NSRect(x: box.midX - w / 2, y: box.minY + 8, width: w, height: h).integral
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard selected else { return }
        let radius = 20 * scale
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 2
        shadow.set()
        let outline = NSBezierPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), xRadius: radius, yRadius: radius)
        outline.lineWidth = 1.5
        NSColor.white.withAlphaComponent(0.95).setStroke()
        outline.stroke()
        for c in Corner.allCases {
            let p = point(c)
            let dot = NSBezierPath(ovalIn: NSRect(x: p.x - 5.5, y: p.y - 5.5, width: 11, height: 11))
            NSColor.white.setFill()
            dot.fill()
            NSColor.controlAccentColor.setStroke()
            dot.lineWidth = 2
            dot.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        let label = labelRect
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: label, xRadius: label.height / 2, yRadius: label.height / 2).fill()
        let text = labelText
        let ts = text.size()
        text.draw(at: NSPoint(x: label.midX - ts.width / 2, y: label.midY - ts.height / 2))
    }

    // MARK: Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard selected else { return nil }
        let p = convert(point, from: superview)
        return corner(at: p) != nil || labelRect.contains(p) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        guard selected, dragging == nil else { return }
        if let c = corner(at: convert(event.locationInWindow, from: nil)) { c.cursor.set() } else { NSCursor.arrow.set() }
    }

    override func mouseExited(with event: NSEvent) {
        if dragging == nil { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let c = corner(at: p), let window {
            let r = window.frame.insetBy(dx: WidgetContainerView.margin, dy: WidgetContainerView.margin) // the widget, y up
            dragging = c
            anchor = NSPoint(x: c.leading ? r.maxX : r.minX, y: c.top ? r.minY : r.maxY)
            c.cursor.set()
        } else if labelRect.contains(p) {
            WidgetStore.shared.setScale(1, for: id) // the top-left corner stays put
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let c = dragging, let anchor,
              let natural = (superview as? WidgetContainerView)?.natural,
              natural.width > 0, natural.height > 0 else { return }
        // Screen coordinates: the window moves under the pointer while resizing.
        let mouse = NSEvent.mouseLocation
        let dx = c.leading ? anchor.x - mouse.x : mouse.x - anchor.x
        let dy = c.top ? mouse.y - anchor.y : anchor.y - mouse.y
        let range = WidgetStore.scaleRange
        let wanted = max(dx / natural.width, dy / natural.height)
        let newScale = (min(max(wanted, range.lowerBound), range.upperBound) * 100).rounded() / 100
        guard newScale != scale else { return }
        let m = WidgetContainerView.margin
        let w = (natural.width * newScale).rounded(), h = (natural.height * newScale).rounded()
        let minX = c.leading ? anchor.x - w : anchor.x
        let maxY = c.top ? anchor.y + h : anchor.y
        let store = WidgetStore.shared
        store.setPosition(NSPoint(x: minX - m, y: maxY + m), for: id) // the window's new top-left
        store.setScale(newScale, for: id)
    }

    override func mouseUp(with event: NSEvent) {
        dragging = nil
        anchor = nil
        NSCursor.arrow.set()
    }
}

enum Corner: CaseIterable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    var leading: Bool { self == .topLeading || self == .bottomLeading }
    var top: Bool { self == .topLeading || self == .topTrailing }

    var cursor: NSCursor {
        if #available(macOS 15, *) {
            let p: NSCursor.FrameResizePosition = switch self {
                case .topLeading: .topLeft
                case .topTrailing: .topRight
                case .bottomLeading: .bottomLeft
                case .bottomTrailing: .bottomRight
            }
            return .frameResize(position: p, directions: .all)
        }
        return .crosshair
    }
}
