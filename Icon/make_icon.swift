// Draws the app icon and writes AppIcon.iconset PNGs.
// Usage: swift make_icon.swift <output.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

/// Draws on a 1024×1024 canvas (macOS icon grid: 824pt tile, centered).
func drawIcon() {
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

    // Drop shadow under the tile.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    rgb(0x1b1446).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()

    // Dusk sky.
    NSGradient(colors: [rgb(0xff9a5a), rgb(0xf05d8c), rgb(0x8a3fd1), rgb(0x2b1f7a)],
               atLocations: [0.0, 0.3, 0.62, 1.0], colorSpace: .sRGB)!
        .draw(in: tile, angle: 90)

    // Glowing sun.
    let sunCenter = NSPoint(x: 512, y: 470)
    NSGradient(colors: [rgb(0xffe6a8, 0.55), rgb(0xffb36b, 0)])!
        .draw(fromCenter: sunCenter, radius: 0, toCenter: sunCenter, radius: 330, options: [])
    let sun = NSBezierPath(ovalIn: NSRect(x: sunCenter.x - 150, y: sunCenter.y - 150, width: 300, height: 300))
    NSGradient(colors: [rgb(0xfff4c9), rgb(0xffb26b)])!.draw(in: sun, angle: -90)

    // A few stars.
    for (x, y, r) in [(250.0, 800.0, 6.0), (360, 860, 4), (690, 830, 5), (800, 760, 4), (560, 880, 3), (200, 700, 3)] {
        rgb(0xffffff, 0.8).setFill()
        NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2)).fill()
    }

    // Layered waves, back to front — the "live", moving part.
    func wave(base: CGFloat, amp: CGFloat, phase: CGFloat, colors: [NSColor]) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 80, y: 80))
        p.line(to: NSPoint(x: 80, y: base))
        var x: CGFloat = 80
        while x <= 944 {
            p.line(to: NSPoint(x: x, y: base + amp * sin((x / 824) * .pi * 2.2 + phase)))
            x += 4
        }
        p.line(to: NSPoint(x: 944, y: 80))
        p.close()
        NSGradient(colors: colors)!.draw(in: p, angle: -90)
    }
    wave(base: 400, amp: 34, phase: 0.6, colors: [rgb(0x7b3fc4), rgb(0x4a2a9a)])
    wave(base: 320, amp: 40, phase: 2.4, colors: [rgb(0x4d36b8), rgb(0x2d2280)])
    wave(base: 235, amp: 30, phase: 4.1, colors: [rgb(0x2c2a8f), rgb(0x16164f)])

    // Soft top sheen.
    NSGradient(colors: [rgb(0xffffff, 0.18), rgb(0xffffff, 0)])!
        .draw(in: NSRect(x: 100, y: 600, width: 824, height: 324), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Play badge, bottom right.
    let badge = NSRect(x: 650, y: 140, width: 230, height: 230)
    NSGraphicsContext.saveGraphicsState()
    let bShadow = NSShadow()
    bShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    bShadow.shadowBlurRadius = 18
    bShadow.shadowOffset = NSSize(width: 0, height: -6)
    bShadow.set()
    rgb(0xffffff, 0.96).setFill()
    NSBezierPath(ovalIn: badge).fill()
    NSGraphicsContext.restoreGraphicsState()

    let tri = NSBezierPath()
    let c = NSPoint(x: badge.midX + 12, y: badge.midY)
    tri.move(to: NSPoint(x: c.x - 42, y: c.y + 58))
    tri.line(to: NSPoint(x: c.x + 60, y: c.y))
    tri.line(to: NSPoint(x: c.x - 42, y: c.y - 58))
    tri.close()
    tri.lineJoinStyle = .round
    tri.lineWidth = 16
    let triGradient = NSGradient(colors: [rgb(0xf05d8c), rgb(0x8a3fd1)])!
    triGradient.draw(in: tri, angle: -45)
}

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    let s = CGFloat(px) / 1024
    ctx.cgContext.scaleBy(x: s, y: s)
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
print("Wrote \(out.path)")
