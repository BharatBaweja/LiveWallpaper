import ScreenSaver
import AVFoundation
import os

private let log = Logger(subsystem: "local.livewallpaper.saver", category: "saver")

/// One playing clip. Frames are pulled from the player and set as plain layer contents:
/// inside macOS's full-screen screensaver host an AVPlayerLayer decodes but never updates on screen.
private final class Clip {
    let layer = CALayer()
    let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private var endObserver: NSObjectProtocol?
    private var ticks = 0, drawn = 0

    init(url: URL, gravity: CALayerContentsGravity, rate: Float) {
        let item = AVPlayerItem(url: url)
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()])
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .none
        player.preventsDisplaySleepDuringVideoPlayback = false
        // Loop by rewinding at the end.
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            self?.player.seek(to: .zero)
        }
        layer.contentsGravity = gravity
        player.defaultRate = rate
        player.rate = rate
    }

    deinit { if let endObserver { NotificationCenter.default.removeObserver(endObserver) } }

    /// Shows the newest decoded frame, if there is one.
    func drawFrame() {
        ticks += 1
        if ticks == 120 {
            log.notice("clip drawn=\(self.drawn, privacy: .public) of \(self.ticks, privacy: .public) ticks, t=\(self.player.currentTime().seconds, privacy: .public)")
        }
        let t = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: t),
              let pb = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil),
              let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = surface
        CATransaction.commit()
        drawn += 1
    }

    func pause() { player.pause() }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil) }
}

/// What the Live Wallpaper app shares with the screensaver
/// (~/Library/Application Support/LiveWallpaper/Screensaver/manifest.json).
private struct Manifest: Decodable {
    var files: [String]
    var shuffle: Bool
    var scaling: String
    var speed: Double
    var transitionSeconds: Double
    var clipSeconds: Double
}

/// Plays the Live Wallpaper app's current playlist as a screensaver, crossfading between clips.
/// Runs inside macOS's sandboxed screensaver host, so it only reads the files the app
/// mirrors into its support folder, and never touches the network.
@objc(LiveWallpaperSaverView)
final class LiveWallpaperSaverView: ScreenSaverView {
    private var manifest: Manifest?
    private var order: [URL] = []
    private var index = 0
    private var timer: Timer?
    private var currentLayer: CALayer?
    private var clips: [ObjectIdentifier: Clip] = [:]
    private var stopping = false
    private var frameTimer: Timer?
    private var playing = false
    /// The real screensaver has been dismissed: never start again in this process.
    private var ended = false

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        // Layer-backed (not layer-hosting): the full-screen host only shows a view's own backing layer.
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        for name in ["com.apple.screensaver.didstart", "com.apple.screensaver.willstart", "com.apple.screensaver.didstop"] {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
                log.notice("notification \(name, privacy: .public)")
            }
        }
        animationTimeInterval = 1
        log.notice("init preview=\(isPreview, privacy: .public) frame=\(NSStringFromRect(frame), privacy: .public)")
        // Since macOS 14 the host keeps savers alive after they stop; stop playback ourselves.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(hostWillStop),
            name: Notification.Name("com.apple.screensaver.willstop"), object: nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        log.notice("window \(self.window == nil ? "none" : "set", privacy: .public) visible=\(self.window?.occlusionState.contains(.visible) ?? false, privacy: .public)")
        if let w = window {
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
                self?.visibilityChanged()
            }
        }
        visibilityChanged()
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    /// The real home folder (NSHomeDirectory() points into the sandbox container here).
    private static var home: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    private static var folder: URL {
        home.appendingPathComponent("Library/Application Support/LiveWallpaper/Screensaver", isDirectory: true)
    }

    override func startAnimation() {
        super.startAnimation()
        log.notice("startAnimation preview=\(self.isPreview, privacy: .public) ended=\(self.ended, privacy: .public)")
        if isPreview || window?.occlusionState.contains(.visible) == true { beginPlayback() }
    }

    /// Since macOS 14 the host prepares the full-screen view ahead of time and may not call
    /// startAnimation until the screensaver is dismissed, so play exactly while it's on screen.
    private func visibilityChanged() {
        guard !isPreview, !ended else { return }
        let visible = window?.occlusionState.contains(.visible) ?? false
        log.notice("visible=\(visible, privacy: .public) playing=\(self.playing, privacy: .public)")
        if visible {
            if playing { resume() } else { beginPlayback() }
        } else if playing {
            clips.values.forEach { $0.pause() }
            stopping = true
        }
    }

    private func resume() {
        stopping = false
        clips.values.forEach { $0.player.rate = $0.player.defaultRate }
    }

    private func beginPlayback() {
        guard !playing, !ended else { return }
        playing = true
        stopping = false
        load()
        log.notice("start preview=\(self.isPreview, privacy: .public) files=\(self.order.count, privacy: .public)")
        showNext(fade: false)
        // Pull frames on our own timer: the host doesn't reliably call animateOneFrame.
        frameTimer?.invalidate()
        let ft = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.drawFrames() }
        RunLoop.main.add(ft, forMode: .common)
        frameTimer = ft
        guard order.count > 1, let m = manifest else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(10, m.clipSeconds), repeats: true) { [weak self] _ in
            self?.showNext(fade: true)
        }
    }

    override func stopAnimation() {
        super.stopAnimation()
        log.notice("stop preview=\(self.isPreview, privacy: .public)")
        if isPreview { stopAll(); playing = false } else { end() }
    }

    /// The full-screen screensaver was dismissed. Hold the current frame while macOS fades out
    /// (removing it would flash black), then quit: the host otherwise stays running and may
    /// even start us again after the screensaver is gone.
    private func end() {
        guard !ended else { return }
        ended = true
        freeze()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { exit(0) }
    }

    /// Since macOS 14 the host neither calls stopAnimation reliably nor quits afterwards,
    /// which would leave the videos decoding in the background. Freeze on the current frame
    /// (removing it would flash black while the screensaver fades out), then quit.
    @objc private func hostWillStop() {
        log.notice("willstop preview=\(self.isPreview, privacy: .public)")
        guard !isPreview else { stopAll(); playing = false; return }
        end()
    }

    override func animateOneFrame() {} // frames are drawn by frameTimer

    private func drawFrames() {
        guard !stopping else { return }
        for c in clips.values { c.drawFrame() }
    }

    override var hasConfigureSheet: Bool { false }

    private func load() {
        let url = Self.folder.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url),
              let m = try? JSONDecoder().decode(Manifest.self, from: data) else {
            manifest = nil; order = []; return
        }
        manifest = m
        let files = m.files.map { Self.folder.appendingPathComponent($0) }
            .filter { FileManager.default.isReadableFile(atPath: $0.path) }
        order = m.shuffle ? files.shuffled() : files
        index = 0
    }

    private func showNext(fade: Bool) {
        guard let root = layer else { return }
        guard !order.isEmpty, let m = manifest else {
            showMessage("Open Live Wallpaper and add some wallpapers to use this screensaver.")
            return
        }
        let url = order[index % order.count]
        index += 1

        let new: CALayer
        if ["png", "jpg", "jpeg", "heic", "gif", "tiff", "bmp", "webp"].contains(url.pathExtension.lowercased()) {
            let l = CALayer()
            l.contents = NSImage(contentsOf: url)
            l.contentsGravity = m.scaling == "fit" ? .resizeAspect : m.scaling == "stretch" ? .resize : .resizeAspectFill
            new = l
        } else {
            let c = Clip(url: url,
                         gravity: m.scaling == "fit" ? .resizeAspect : m.scaling == "stretch" ? .resize : .resizeAspectFill,
                         rate: Float(min(max(m.speed, 0.1), 2)))
            clips[ObjectIdentifier(c.layer)] = c
            new = c.layer
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        new.frame = root.bounds
        new.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        root.addSublayer(new)
        let old = currentLayer
        currentLayer = new
        let d = fade ? max(0.3, m.transitionSeconds) : 0.8
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0
        a.toValue = 1
        a.duration = d
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        new.add(a, forKey: "fade")
        CATransaction.commit()

        if let old {
            DispatchQueue.main.asyncAfter(deadline: .now() + d + 0.1) { [weak self] in self?.remove(old) }
        }
    }

    private func remove(_ l: CALayer) {
        clips.removeValue(forKey: ObjectIdentifier(l))?.stop()
        l.removeFromSuperlayer()
    }

    private func freeze() {
        stopping = true
        timer?.invalidate()
        timer = nil
        frameTimer?.invalidate()
        frameTimer = nil
        clips.values.forEach { $0.pause() }
    }

    private func stopAll() {
        stopping = true
        frameTimer?.invalidate()
        frameTimer = nil
        timer?.invalidate()
        timer = nil
        layer?.sublayers?.forEach { remove($0) }
        currentLayer = nil
    }

    private func showMessage(_ text: String) {
        guard let root = layer else { return }
        let t = CATextLayer()
        t.string = text
        t.alignmentMode = .center
        t.isWrapped = true
        t.fontSize = isPreview ? 9 : 22
        t.foregroundColor = NSColor(white: 1, alpha: 0.7).cgColor
        t.contentsScale = window?.backingScaleFactor ?? 2
        t.frame = root.bounds.insetBy(dx: root.bounds.width * 0.1, dy: root.bounds.height * 0.42)
        root.addSublayer(t)
        currentLayer = t
    }
}
