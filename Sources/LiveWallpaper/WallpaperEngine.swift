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

    /// True while every display shows a fullscreen app's Space, so the desktop and the
    /// wallpaper can't be seen. macOS has no public way to ask, so this reads the Space type
    /// through CoreGraphics' undocumented Spaces call; if that call is ever missing it
    /// answers false and nothing changes.
    @MainActor static var desktopHidden: Bool {
        guard let conn = cgsMainConnection, let copySpaces = cgsCopyManagedDisplaySpaces,
              let displays = copySpaces(conn())?.takeRetainedValue() as? [[String: Any]],
              !displays.isEmpty else { return false }
        return displays.allSatisfy { display in
            ((display["Current Space"] as? [String: Any])?["type"] as? Int) == 4 // 4: a fullscreen app
        }
    }

    /// True while `screen` shows a fullscreen app's Space. A desktop picture set then goes to
    /// that Space only, while the desktop and new Spaces keep the old one.
    @MainActor static func showsFullscreen(_ screen: NSScreen) -> Bool {
        guard let conn = cgsMainConnection, let copySpaces = cgsCopyManagedDisplaySpaces,
              let displays = copySpaces(conn())?.takeRetainedValue() as? [[String: Any]] else { return false }
        var uuid: String?
        if let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
           let u = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue() {
            uuid = CFUUIDCreateString(nil, u) as String
        }
        // One entry for every display ("Main") when displays don't have separate Spaces.
        let display = displays.first { ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(uuid ?? "") == .orderedSame }
            ?? (displays.count == 1 ? displays.first : nil)
        return ((display?["Current Space"] as? [String: Any])?["type"] as? Int) == 4
    }

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias SpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let coreGraphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
    private static let cgsMainConnection: ConnectionFn? =
        dlsym(coreGraphics, "CGSMainConnectionID").map { unsafeBitCast($0, to: ConnectionFn.self) }
    private static let cgsCopyManagedDisplaySpaces: SpacesFn? =
        dlsym(coreGraphics, "CGSCopyManagedDisplaySpaces").map { unsafeBitCast($0, to: SpacesFn.self) }

    /// Below the desktop icons normally; just above them (and catching clicks, so hidden
    /// icons can't be opened by accident) when icons are hidden. Widgets sit higher still.
    func setHidesIcons(_ hide: Bool) {
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + (hide ? 1 : -1))
        ignoresMouseEvents = !hide
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// One loaded wallpaper file. A video is decoded once and shared by every display showing it;
/// an image or GIF is decoded once and each display gets its own layer.
@MainActor
final class Media {
    let url: URL
    let player: AVQueuePlayer?
    private let looper: AVPlayerLooper?
    private let frames: [CGImage]
    private let frameTimes: [NSNumber]
    private let gifDuration: CFTimeInterval

    init?(url: URL) {
        guard let kind = MediaKind.of(url) else { return nil }
        self.url = url
        switch kind {
        case .video:
            let p = AVQueuePlayer()
            p.preventsDisplaySleepDuringVideoPlayback = false // let the Mac sleep normally
            p.allowsExternalPlayback = false
            p.actionAtItemEnd = .advance
            looper = AVPlayerLooper(player: p, templateItem: AVPlayerItem(url: url))
            player = p
            frames = []; frameTimes = []; gifDuration = 0
        case .image:
            player = nil; looper = nil
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let count = CGImageSourceGetCount(src)
            var images: [CGImage] = []
            var delays: [Double] = []
            for i in 0..<count {
                guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
                images.append(img)
                delays.append(count > 1 ? Self.delay(src, i) : 0)
            }
            guard !images.isEmpty else { return nil }
            frames = images
            let total = delays.reduce(0, +)
            gifDuration = total
            var times: [NSNumber] = []
            var t = 0.0
            for d in delays {
                times.append(NSNumber(value: total > 0 ? t / total : 0))
                t += d
            }
            frameTimes = times
        }
    }

    var isAnimatedImage: Bool { frames.count > 1 && gifDuration > 0 }

    /// A fresh layer showing this media.
    func makeLayer() -> CALayer {
        if let player { return AVPlayerLayer(player: player) }
        let l = CALayer()
        l.contents = frames[0]
        if isAnimatedImage {
            let a = CAKeyframeAnimation(keyPath: "contents")
            a.values = frames
            a.keyTimes = frameTimes
            a.duration = gifDuration
            a.calculationMode = .discrete
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            l.add(a, forKey: "gif")
        }
        return l
    }

    private static func delay(_ src: CGImageSource, _ i: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let png = props?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        let d = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double)
            ?? (png?[kCGImagePropertyAPNGUnclampedDelayTime] as? Double)
            ?? (png?[kCGImagePropertyAPNGDelayTime] as? Double) ?? 0.1
        return d < 0.02 ? 0.1 : d // browsers treat tiny delays as 0.1 s
    }
}

/// Draws one display's wallpaper with plain Core Animation layers, so wallpapers can
/// crossfade, zoom, flip (mirrored mode) or be cut from one big picture (spanned mode).
final class WallpaperView: NSView {
    private struct Slot {
        let media: Media
        let container: CALayer
        let content: CALayer
    }
    private var slot: Slot?
    private var outgoing: [Slot] = []

    var url: URL? { slot?.media.url }
    /// Media still on screen: the current one plus any fading out.
    var mediaInUse: [Media] { (slot.map { [$0.media] } ?? []) + outgoing.map(\.media) }

    var scaling: Scaling = .fill { didSet { if scaling != oldValue { layoutContent() } } }
    var mirrored = false { didSet { if mirrored != oldValue { layoutContent() } } }
    /// Where the whole picture goes, in this view's coordinates (nil = fill this display).
    /// For spanned mode this is the union of all displays, so each one shows its own part.
    var contentRect: NSRect? { didSet { if contentRect != oldValue { layoutContent() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.backgroundColor = NSColor.black.cgColor
        root.masksToBounds = true
        layer = root      // layer-hosting: we manage the sublayers ourselves
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows `media` (nil = black), handing over from what was there with `transition`.
    func show(_ media: Media?, transition: Transition, duration: Double) {
        guard media?.url != url || media == nil && slot != nil else { return }
        let old = slot
        slot = nil
        var effect = transition
        if old == nil && effect != .cut { effect = .crossfade } // first wallpaper: fade in from black
        let d = effect == .cut ? 0 : max(0.1, duration)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let media {
            let container = CALayer()
            container.frame = layer!.bounds
            container.masksToBounds = true
            let content = media.makeLayer()
            container.addSublayer(content)
            layer!.addSublayer(container)
            let s = Slot(media: media, container: container, content: content)
            slot = s
            layoutContent()
            animateIn(container, effect: effect, duration: d)
        }
        if let old {
            outgoing.append(old)
            if effect == .fadeThroughBlack {
                fade(old.container, from: 1, to: 0, duration: d / 2, delay: 0)
                old.container.opacity = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + d + 0.05) { [weak self] in
                old.container.removeFromSuperlayer()
                self?.outgoing.removeAll { $0.container === old.container }
            }
        }
        CATransaction.commit()
    }

    private func animateIn(_ l: CALayer, effect: Transition, duration d: Double) {
        switch effect {
        case .cut:
            break
        case .crossfade:
            fade(l, from: 0, to: 1, duration: d, delay: 0)
        case .fadeThroughBlack:
            fade(l, from: 0, to: 1, duration: d / 2, delay: d / 2)
        case .zoom:
            fade(l, from: 0, to: 1, duration: d, delay: 0)
            let z = CABasicAnimation(keyPath: "transform.scale")
            z.fromValue = 1.12
            z.toValue = 1.0
            z.duration = d * 2.5 // keeps drifting in after the fade finishes
            z.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(z, forKey: "zoom")
        }
    }

    private func fade(_ l: CALayer, from: Float, to: Float, duration: Double, delay: Double) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        a.beginTime = delay > 0 ? CACurrentMediaTime() + delay : 0
        a.fillMode = .backwards
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        l.add(a, forKey: "fade")
    }

    /// Pauses or resumes GIF animation at the given speed (videos are driven by their player).
    func setAnimating(_ on: Bool, speed: Double) {
        for s in [slot].compactMap({ $0 }) + outgoing where !(s.content is AVPlayerLayer) {
            let l = s.content
            if on {
                if l.speed == 0 {
                    let paused = l.timeOffset
                    l.speed = Float(speed)
                    l.timeOffset = 0
                    l.beginTime = 0
                    l.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) - paused
                } else if l.speed != Float(speed) {
                    l.speed = Float(speed)
                }
            } else if l.speed != 0 {
                let t = l.convertTime(CACurrentMediaTime(), from: nil)
                l.speed = 0
                l.timeOffset = t
            }
        }
    }

    override func layout() {
        super.layout()
        layoutContent()
    }

    private func layoutContent() {
        guard let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let target = contentRect ?? root.bounds
        for s in [slot].compactMap({ $0 }) + outgoing {
            s.container.frame = root.bounds
            // bounds + position rather than frame, because of the mirror transform
            s.content.bounds = CGRect(origin: .zero, size: target.size)
            s.content.position = CGPoint(x: target.midX, y: target.midY)
            s.content.transform = mirrored ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
            if let pl = s.content as? AVPlayerLayer {
                switch scaling {
                case .fill: pl.videoGravity = .resizeAspectFill
                case .fit: pl.videoGravity = .resizeAspect
                case .stretch: pl.videoGravity = .resize
                }
            } else {
                switch scaling {
                case .fill: s.content.contentsGravity = .resizeAspectFill
                case .fit: s.content.contentsGravity = .resizeAspect
                case .stretch: s.content.contentsGravity = .resize
                }
            }
        }
        CATransaction.commit()
    }
}

/// Keeps one wallpaper window per screen and decides what each one shows.
@MainActor
final class WallpaperEngine {
    private let store: WallpaperStore
    private var windows: [WallpaperWindow] = []
    private var cancellables = Set<AnyCancellable>()
    private var syncedURL: URL?
    private var wasPlaying = true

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
        // macOS keeps a desktop picture per Space and only the active one can be set,
        // so bring each Space up to date as you arrive in it.
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.store.syncSystemWallpaper else { return }
                SystemWallpaper.reapply()
            }
        }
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
        update()
    }

    func update() {
        let wanted = store.wallpapers(forDisplays: windows.count)
        let mode = store.displayMode
        let span = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }

        // Reuse loaded media (a video plays once, however many displays show it).
        var loaded: [URL: Media] = [:]
        for w in windows { for m in w.wallpaperView.mediaInUse { loaded[m.url] = m } }

        for (i, w) in windows.enumerated() {
            let view = w.wallpaperView
            view.scaling = store.scaling
            view.mirrored = mode == .mirrored && i % 2 == 1
            view.contentRect = mode == .span && windows.count > 1
                ? span.offsetBy(dx: -w.frame.minX, dy: -w.frame.minY) : nil
            w.setHidesIcons(store.hideDesktopIcons)

            let url = i < wanted.count ? wanted[i] : nil
            if url != view.url {
                var media: Media?
                if let url {
                    media = loaded[url] ?? Media(url: url)
                    loaded[url] = media
                }
                view.show(media, transition: store.transition, duration: store.transitionSeconds)
            }
        }

        if wanted.contains(where: { $0 != nil }) {
            windows.forEach { $0.orderFront(nil) }
        } else {
            windows.forEach { $0.orderOut(nil) }
        }

        let primary = wanted.first ?? nil
        if primary != syncedURL {
            syncedURL = primary
            if let primary, store.syncSystemWallpaper, let kind = MediaKind.of(primary) {
                SystemWallpaper.setStill(from: primary, kind: kind)
            }
        }
        applyPlayback()
    }

    private func applyPlayback() {
        let shouldPlay = !store.paused && !systemPaused && store.autoPauseReason == nil
        let speed = min(max(store.playbackSpeed, 0.1), 2)
        let primaryURL = windows.first?.wallpaperView.url
        // On pausing, make the macOS still the exact frame shown, so Mission Control and
        // Space switches show the same picture instead of jumping to the first frame.
        if wasPlaying, !shouldPlay, store.syncSystemWallpaper, let url = primaryURL,
           let media = windows.first?.wallpaperView.mediaInUse.first(where: { $0.url == url }),
           let p = media.player {
            SystemWallpaper.setFrame(of: url, at: p.currentTime())
        }
        wasPlaying = shouldPlay
        var seen = Set<ObjectIdentifier>()
        for w in windows {
            w.wallpaperView.setAnimating(shouldPlay, speed: speed)
            for m in w.wallpaperView.mediaInUse {
                guard let p = m.player, seen.insert(ObjectIdentifier(p)).inserted else { continue }
                // Only the main display's wallpaper may make sound.
                p.isMuted = store.muted || m.url != primaryURL
                p.defaultRate = Float(speed)
                if shouldPlay {
                    if p.rate != Float(speed) { p.rate = Float(speed) }
                } else if p.rate != 0 {
                    p.pause()
                }
            }
        }
    }
}

/// Sets a still image as the real macOS desktop picture, so Mission Control,
/// the Spaces bar and the moment before the app launches look consistent.
enum SystemWallpaper {
    /// The still frame last set, re-applied to each Space as you switch to it.
    @MainActor private static var lastStill: URL?

    @MainActor
    static func setStill(from url: URL, kind: MediaKind) {
        switch kind {
        case .image:
            apply(url)
        case .video:
            // Use the saved still right away if there is one, then refresh it.
            let cached = stillURL(for: url)
            if FileManager.default.fileExists(atPath: cached.path) { apply(cached) }
            Task {
                guard let still = await stillFrame(for: url) else { return }
                apply(still)
            }
        }
    }

    /// Sets the frame at `time` as the desktop picture (used when playback pauses).
    /// Alternates between two files because macOS caches desktop pictures by path.
    @MainActor
    static func setFrame(of video: URL, at time: CMTime) {
        frameToggle.toggle()
        let out = stillURL(for: video).deletingPathExtension()
            .appendingPathExtension(frameToggle ? "a.jpg" : "b.jpg")
        Task {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            let at = time.isValid && time.isNumeric ? time : .zero // not loaded yet: first frame
            guard let cg = try? await gen.image(at: at).image,
                  let jpg = NSBitmapImageRep(cgImage: cg)
                    .representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { return }
            do { try jpg.write(to: out) } catch { return }
            apply(out)
        }
    }
    @MainActor private static var frameToggle = false

    /// Sets the last still on the current Space if it shows something else.
    @MainActor
    static func reapply() {
        guard let still = lastStill, FileManager.default.fileExists(atPath: still.path) else { return }
        for screen in NSScreen.screens where !WallpaperWindow.showsFullscreen(screen)
                && NSWorkspace.shared.desktopImageURL(for: screen) != still {
            try? NSWorkspace.shared.setDesktopImageURL(still, for: screen, options: [:])
        }
    }

    @MainActor
    private static func apply(_ url: URL) {
        lastStill = url
        // A display showing a fullscreen app gets it when you return to its desktop.
        for screen in NSScreen.screens where !WallpaperWindow.showsFullscreen(screen) {
            try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
        }
    }

    /// macOS caches desktop pictures by path, so each video gets its own file name.
    private static func stillURL(for video: URL) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveWallpaper", isDirectory: true)
        return dir.appendingPathComponent(video.deletingPathExtension().lastPathComponent + "-still.png")
    }

    private static func stillFrame(for url: URL) async -> URL? {
        let out = stillURL(for: url)
        if FileManager.default.fileExists(atPath: out.path) { return out } // frame 0 never changes
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        guard let cg = try? await gen.image(at: .zero).image else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try png.write(to: out) } catch { return nil }
        return out
    }
}
