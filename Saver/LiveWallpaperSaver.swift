import ScreenSaver
import AVFoundation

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
    private var players: [ObjectIdentifier: (AVQueuePlayer, AVPlayerLooper)] = [:]

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        let root = CALayer()
        root.backgroundColor = NSColor.black.cgColor
        layer = root
        wantsLayer = true
        animationTimeInterval = 1
        // Since macOS 14 the host keeps savers alive after they stop; stop playback ourselves.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(hostWillStop),
            name: Notification.Name("com.apple.screensaver.willstop"), object: nil)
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
        load()
        showNext(fade: false)
        guard order.count > 1, let m = manifest else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(10, m.clipSeconds), repeats: true) { [weak self] _ in
            self?.showNext(fade: true)
        }
    }

    override func stopAnimation() {
        super.stopAnimation()
        stopAll()
    }

    @objc private func hostWillStop() { stopAll() }

    override func animateOneFrame() {} // Core Animation does the drawing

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
            let p = AVQueuePlayer()
            p.isMuted = true
            p.preventsDisplaySleepDuringVideoPlayback = false
            let looper = AVPlayerLooper(player: p, templateItem: AVPlayerItem(url: url))
            let l = AVPlayerLayer(player: p)
            l.videoGravity = m.scaling == "fit" ? .resizeAspect : m.scaling == "stretch" ? .resize : .resizeAspectFill
            players[ObjectIdentifier(l)] = (p, looper)
            p.defaultRate = Float(min(max(m.speed, 0.1), 2))
            p.rate = p.defaultRate
            new = l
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
        if let (p, _) = players.removeValue(forKey: ObjectIdentifier(l)) { p.pause(); p.removeAllItems() }
        l.removeFromSuperlayer()
    }

    private func stopAll() {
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
