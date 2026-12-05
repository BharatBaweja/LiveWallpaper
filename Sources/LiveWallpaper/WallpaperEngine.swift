import AppKit
import AVFoundation
import Combine

/// A borderless, click-through window that sits at desktop level:
/// above the system wallpaper, below desktop icons and every app window.
final class WallpaperWindow: NSWindow {
    let wallpaperView: WallpaperView

    init(screen: NSScreen) {
        wallpaperView = WallpaperView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        // Just below the desktop icons. Not at the plain desktop level: when you click the
        // desktop or use macOS desktop widgets, WindowManager raises a static copy of the
        // system wallpaper a couple of levels above it, which would cover the live one.
        setHidesIcons(false)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        isReleasedWhenClosed = false
        contentView = wallpaperView
        setFrame(screen.frame, display: false)
    }

    /// Below the desktop icons normally; just above them (and catching clicks, so hidden
    /// icons can't be opened by accident) when icons are hidden. Widgets sit higher still.
    func setHidesIcons(_ hide: Bool) {
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + (hide ? 1 : -1))
        ignoresMouseEvents = !hide
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class WallpaperView: NSView {
    private var playerLayer: AVPlayerLayer?
    private var imageView: NSImageView?

    var scaling: Scaling = .fill {
        didSet { applyGravity(); needsLayout = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(player: AVPlayer) {
        clear()
        let l = AVPlayerLayer(player: player)
        l.frame = bounds
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(l)
        playerLayer = l
        applyGravity()
    }

    func show(image: NSImage) {
        clear()
        let iv = NSImageView()
        iv.image = image
        iv.animates = true                      // animated GIFs play
        iv.imageScaling = .scaleAxesIndependently // we size the view ourselves
        addSubview(iv)
        imageView = iv
        needsLayout = true
    }

    func setImageAnimating(_ on: Bool) { imageView?.animates = on }

    func clear() {
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        imageView?.removeFromSuperview()
        imageView = nil
    }

    private func applyGravity() {
        switch scaling {
        case .fill: playerLayer?.videoGravity = .resizeAspectFill
        case .fit: playerLayer?.videoGravity = .resizeAspect
        case .stretch: playerLayer?.videoGravity = .resize
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer?.frame = bounds
        CATransaction.commit()
        if let iv = imageView, let size = iv.image?.size, size.width > 0, size.height > 0 {
            iv.frame = frame(for: size)
        }
    }

    private func frame(for size: NSSize) -> NSRect {
        let b = bounds
        let sx = b.width / size.width, sy = b.height / size.height
        let s: CGFloat
        switch scaling {
        case .stretch: return b
        case .fill: s = max(sx, sy)
        case .fit: s = min(sx, sy)
        }
        let w = size.width * s, h = size.height * s
        return NSRect(x: (b.width - w) / 2, y: (b.height - h) / 2, width: w, height: h)
    }
}

/// Keeps one wallpaper window per screen and plays the current wallpaper in all of them.
@MainActor
final class WallpaperEngine {
    private let store: WallpaperStore
    private var windows: [WallpaperWindow] = []
    private var cancellables = Set<AnyCancellable>()

    private var loadedURL: URL?
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var image: NSImage?

    /// Paused because the screen is asleep/locked or the user switched accounts.
    private var systemPaused = false

    init(store: WallpaperStore) {
        self.store = store

        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.update() }
            .store(in: &cancellables)

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildWindows() }
        }

        let ws = NSWorkspace.shared.notificationCenter
        for (name, paused) in [
            (NSWorkspace.screensDidSleepNotification, true),
            (NSWorkspace.screensDidWakeNotification, false),
            (NSWorkspace.sessionDidResignActiveNotification, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, false),
        ] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setSystemPaused(paused) }
            }
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSystemPaused(true) }
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSystemPaused(false) }
        }

        rebuildWindows()
    }

    private func setSystemPaused(_ paused: Bool) {
        systemPaused = paused
        applyPlayback()
    }

    private func rebuildWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { WallpaperWindow(screen: $0) }
        loadedURL = nil // force media to be attached to the new windows
        update()
    }

    func update() {
        let url = store.current.flatMap { store.isMissing($0) ? nil : $0 }
        if url != loadedURL { load(url) }
        windows.forEach {
            $0.wallpaperView.scaling = store.scaling
            $0.setHidesIcons(store.hideDesktopIcons)
        }
        player?.isMuted = store.muted
        applyPlayback()
    }

    private func load(_ url: URL?) {
        loadedURL = url
        player?.pause()
        looper = nil
        player = nil
        image = nil
        windows.forEach { $0.wallpaperView.clear() }

        guard let url, let kind = MediaKind.of(url) else {
            windows.forEach { $0.orderOut(nil) }
            return
        }

        switch kind {
        case .video:
            let item = AVPlayerItem(url: url)
            let p = AVQueuePlayer()
            p.isMuted = store.muted
            p.preventsDisplaySleepDuringVideoPlayback = false // let the Mac sleep normally
            p.allowsExternalPlayback = false
            looper = AVPlayerLooper(player: p, templateItem: item)
            player = p
            windows.forEach { $0.wallpaperView.show(player: p) }
        case .image:
            guard let img = NSImage(contentsOf: url) else { return }
            image = img
            windows.forEach { $0.wallpaperView.show(image: img) }
        }
        windows.forEach { $0.orderFront(nil) }

        if store.syncSystemWallpaper { SystemWallpaper.setStill(from: url, kind: kind) }
    }

    private func applyPlayback() {
        let shouldPlay = !store.paused && !systemPaused && store.autoPauseReason == nil
        if let player {
            if shouldPlay { player.play() } else { player.pause() }
        }
        windows.forEach { $0.wallpaperView.setImageAnimating(shouldPlay) }
    }
}

/// Sets a still image as the real macOS desktop picture, so Mission Control,
/// the Spaces bar and the moment before the app launches look consistent.
enum SystemWallpaper {
    @MainActor
    static func setStill(from url: URL, kind: MediaKind) {
        switch kind {
        case .image:
            apply(url)
        case .video:
            Task {
                guard let still = await stillFrame(for: url) else { return }
                apply(still)
            }
        }
    }

    @MainActor
    private static func apply(_ url: URL) {
        for screen in NSScreen.screens {
            try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
        }
    }

    private static func stillFrame(for url: URL) async -> URL? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        guard let cg = try? await gen.image(at: .zero).image else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }

        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveWallpaper", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // macOS caches desktop pictures by path, so each video gets its own file name.
        let name = url.deletingPathExtension().lastPathComponent + "-still.png"
        let out = dir.appendingPathComponent(name)
        do { try png.write(to: out) } catch { return nil }
        return out
    }
}
