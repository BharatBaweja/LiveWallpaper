import AppKit
import CryptoKit

/// Keeps the app up to date from its GitHub releases.
///
/// This is the app's only network connection. It asks GitHub for the latest release (once a day,
/// or when the user clicks Check Now), and, when the user agrees, downloads the release zip,
/// checks it, swaps it into place and relaunches. Turning off automatic checks stops all of it.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    static let repo = "BharatBaweja/LiveWallpaper"
    private static let assetName = "LiveWallpaper.zip"
    private static let checkEvery: TimeInterval = 24 * 3600

    struct Release: Equatable {
        var version: String
        var notes: String
        var zipURL: URL
        var sha256: String?   // from GitHub's asset digest
        var pageURL: URL
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var state = State.idle
    @Published private(set) var lastCheck: Date? {
        didSet { defaults.set(lastCheck, forKey: "updateLastCheck") }
    }
    @Published var automatic: Bool {
        didSet { defaults.set(automatic, forKey: "updateAutomatic"); schedule() }
    }

    var available: Release? { if case .available(let r) = state { return r } else { return nil } }

    private let defaults = UserDefaults.standard
    private var timer: Timer?
    /// The version the user chose to skip; they aren't asked about it again.
    private var skipped: String? {
        get { defaults.string(forKey: "updateSkipped") }
        set { defaults.set(newValue, forKey: "updateSkipped") }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private init() {
        automatic = defaults.object(forKey: "updateAutomatic") as? Bool ?? true
        lastCheck = defaults.object(forKey: "updateLastCheck") as? Date
    }

    /// Starts the daily check (first one shortly after launch if a day has passed).
    func start() { schedule() }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard automatic else { return }
        let due = (lastCheck ?? .distantPast).addingTimeInterval(Self.checkEvery)
        let first = max(30, due.timeIntervalSinceNow)
        timer = Timer.scheduledTimer(withTimeInterval: first, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.check(userInitiated: false)
                self?.schedule()
            }
        }
    }

    // MARK: Check

    /// With installWithoutAsking, a newer version is installed straight away (the --update switch).
    func check(userInitiated: Bool, installWithoutAsking: Bool = false) {
        if case .checking = state { return }
        if case .installing = state { return }
        state = .checking
        Task {
            do {
                let release = try await Self.fetchLatest()
                lastCheck = Date()
                if Self.isNewer(release.version, than: Self.currentVersion) {
                    state = .available(release)
                    if installWithoutAsking { install(release) }
                    else if userInitiated || release.version != skipped { prompt(release) }
                } else {
                    state = .upToDate
                    if userInitiated, !installWithoutAsking {
                        let alert = NSAlert()
                        alert.messageText = "You’re up to date"
                        alert.informativeText = "Live Wallpaper \(Self.currentVersion) is the latest version."
                        NSApp.activate(ignoringOtherApps: true)
                        alert.runModal()
                    }
                }
            } catch {
                state = userInitiated ? .failed("Couldn’t check for updates: \(error.localizedDescription)") : .idle
            }
        }
    }

    private static func fetchLatest() async throws -> Release {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("LiveWallpaper-Updater", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
              let assets = json["assets"] as? [[String: Any]],
              let zip = assets.first(where: { $0["name"] as? String == assetName }),
              let urlString = zip["browser_download_url"] as? String, let url = URL(string: urlString),
              url.scheme == "https", url.host == "github.com"
        else { throw UpdateError("GitHub’s reply didn’t include \(assetName).") }
        let digest = (zip["digest"] as? String).flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, notes: json["body"] as? String ?? "", zipURL: url, sha256: digest, pageURL: page)
    }

    /// "1.10" is newer than "1.9"; missing parts count as 0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }, pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: Ask

    private func prompt(_ r: Release) {
        let alert = NSAlert()
        alert.messageText = "Live Wallpaper \(r.version) is available"
        alert.informativeText = "You have \(Self.currentVersion). Install it now? The app restarts on its own.\n\n"
            + Self.summary(r.notes)
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: install(r)
        case .alertThirdButtonReturn: skipped = r.version
        default: break
        }
    }

    /// The "What's new" part of the release notes, as plain text, kept short.
    private static func summary(_ notes: String) -> String {
        let body = notes.components(separatedBy: "## Install").first ?? notes
        let plain = body.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "## ", with: "")
        return String(plain.trimmingCharacters(in: .whitespacesAndNewlines).prefix(900))
    }

    // MARK: Install

    func install(_ r: Release) {
        if case .installing = state { return }
        state = .installing("Downloading \(r.version)…")
        Task {
            do {
                let newApp = try await Self.downloadAndVerify(r) { [weak self] step in
                    Task { @MainActor in self?.state = .installing(step) }
                }
                state = .installing("Installing…")
                try Self.replaceRunningApp(with: newApp)
                Self.relaunch()
            } catch {
                state = .failed("Update failed: \(error.localizedDescription)")
                let alert = NSAlert()
                alert.messageText = "Couldn’t install the update"
                alert.informativeText = "\(error.localizedDescription)\n\nYour current version is unchanged. You can download it from GitHub instead."
                alert.addButton(withTitle: "Open Download Page")
                alert.addButton(withTitle: "OK")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(r.pageURL) }
            }
        }
    }

    /// Downloads the zip, checks its checksum, unzips it and checks the app inside.
    /// Returns the unzipped app, in a temporary folder.
    private nonisolated static func downloadAndVerify(_ r: Release, progress: @escaping @Sendable (String) -> Void) async throws -> URL {
        var req = URLRequest(url: r.zipURL)
        req.setValue("LiveWallpaper-Updater", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 120
        let (tmpZip, response) = try await URLSession.shared.download(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError("The download failed.") }

        progress("Checking the download…")
        let data = try Data(contentsOf: tmpZip)
        if let expected = r.sha256 {
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == expected.lowercased() else { throw UpdateError("The download is damaged (checksum mismatch).") }
        }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("LiveWallpaperUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent("update.zip")
        try data.write(to: zip)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.appendingPathComponent("unzipped").path])

        let app = work.appendingPathComponent("unzipped/Live Wallpaper.app")
        guard let info = Bundle(url: app)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier
        else { throw UpdateError("The download doesn’t contain Live Wallpaper.") }
        guard info["CFBundleShortVersionString"] as? String == r.version
        else { throw UpdateError("The download is a different version than expected.") }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        // Downloaded by the app itself, so no quarantine flag is set; remove one just in case.
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        return app
    }

    /// Puts the new app where the running one is. The old one goes to the Trash.
    private static func replaceRunningApp(with newApp: URL) throws {
        let current = Bundle.main.bundleURL
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: current.deletingLastPathComponent().path) else {
            throw UpdateError("Live Wallpaper can’t write to \(current.deletingLastPathComponent().path).")
        }
        var trashed: NSURL?
        try fm.trashItem(at: current, resultingItemURL: &trashed)
        do {
            try fm.moveItem(at: newApp, to: current)
        } catch {
            // Put the old app back so nothing is lost.
            if let trashed = trashed as URL? { try? fm.moveItem(at: trashed, to: current) }
            throw error
        }
    }

    /// Starts the new copy once this one has quit.
    private static func relaunch() {
        let path = Bundle.main.bundleURL.path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", path]
        try? p.run()
        NSApp.terminate(nil)
    }

    @discardableResult
    private nonisolated static func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw UpdateError("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(msg.prefix(200))")
        }
        return p.terminationStatus
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
