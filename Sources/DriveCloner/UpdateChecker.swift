import AppKit
import CryptoKit
import Foundation

/// Checks GitHub for a newer release of Drive Cloner, downloads the DMG in the
/// app with progress, checks its SHA-256 hash, and installs it.
enum UpdateChecker {
    static let owner = "vanderminnen"
    static let repo = "DriveClone"

    /// Keeps the download object alive until the download ends.
    private static var activeDownload: UpdateDownload?

    /// The version of this app, e.g. "1.0".
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Asks GitHub for the latest release. Shows an alert with the result.
    @MainActor
    static func check() {
        Task {
            do {
                let release = try await latestRelease()
                let latest = release.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                let current = currentVersion
                if compare(latest, current) == .orderedDescending {
                    showNewerVersion(latest: latest, current: current, release: release)
                } else {
                    showUpToDate(current: current)
                }
            } catch {
                showError()
            }
        }
    }

    struct Release {
        let tagName: String
        let pageURL: URL?
        let downloadURL: URL?
        /// SHA-256 of the DMG as published by GitHub (from the asset digest).
        let sha256: String?
    }

    enum CheckError: Error {
        case badStatus
        case badData
    }

    enum InstallError: Error {
        case mount
        case badApp
        case copy
    }

    /// Reads the newest published release from the GitHub API.
    static func latestRelease() async throws -> Release {
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else {
            throw CheckError.badData
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DriveCloner/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CheckError.badStatus
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String, !tag.isEmpty else {
            throw CheckError.badData
        }
        let page = (object["html_url"] as? String).flatMap(URL.init(string:))
        var download: URL?
        var digest: String?
        if let assets = object["assets"] as? [[String: Any]] {
            for asset in assets {
                guard let name = asset["name"] as? String,
                      name.lowercased().hasSuffix(".dmg"),
                      let link = asset["browser_download_url"] as? String,
                      let url = URL(string: link) else { continue }
                download = url
                if let value = asset["digest"] as? String, value.lowercased().hasPrefix("sha256:") {
                    digest = String(value.dropFirst("sha256:".count))
                }
                break
            }
        }
        return Release(tagName: tag, pageURL: page, downloadURL: download, sha256: digest)
    }

    /// Compares dotted version numbers, e.g. "1.10" is newer than "1.9".
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let left = a.split(separator: ".").map { Int($0) ?? 0 }
        let right = b.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    @MainActor
    private static func showNewerVersion(latest: String, current: String, release: Release) {
        let alert = NSAlert()
        alert.messageText = "A new version is available"
        alert.informativeText = "Drive Cloner \(latest) is available. You have version \(current). The update downloads in the app, its hash is checked, and then it is installed."
        alert.addButton(withTitle: "Download and Install")
        alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let url = release.downloadURL, let expected = release.sha256, !expected.isEmpty else {
            // No published hash to check: open the release page in the browser.
            if let page = release.downloadURL ?? release.pageURL {
                NSWorkspace.shared.open(page)
            }
            return
        }
        startDownload(url: url, expectedSHA256: expected, latest: latest)
    }

    @MainActor
    private static func showUpToDate(current: String) {
        let alert = NSAlert()
        alert.messageText = "Drive Cloner is up to date"
        alert.informativeText = "You have version \(current), the newest version."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @MainActor
    private static func showError() {
        let alert = NSAlert()
        alert.messageText = "Could not check for updates"
        alert.informativeText = "Check your internet connection. Then try again."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Download

    @MainActor
    private static func startDownload(url: URL, expectedSHA256: String, latest: String) {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("DriveCloner-\(latest).dmg")
        let download = UpdateDownload(url: url, destination: destination, latest: latest) { result in
            DispatchQueue.main.async {
                activeDownload = nil
                switch result {
                case .success(let file):
                    verifyAndInstall(file: file, expectedSHA256: expectedSHA256, latest: latest)
                case .failure(let error):
                    if (error as NSError).code == NSURLErrorCancelled { return }
                    showDownloadError()
                }
            }
        }
        activeDownload = download
        download.start()
    }

    @MainActor
    private static func showDownloadError() {
        let alert = NSAlert()
        alert.messageText = "Could not download the update"
        alert.informativeText = "Check your internet connection. Then try again."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Hash check

    /// Returns the SHA-256 hash of a file as lowercase hex text.
    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 4 * 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    private static func verifyAndInstall(file: URL, expectedSHA256: String, latest: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let actual = (try? sha256Hex(of: file)) ?? ""
            DispatchQueue.main.async {
                if actual.lowercased() != expectedSHA256.lowercased() {
                    try? FileManager.default.removeItem(at: file)
                    showHashError()
                    return
                }
                do {
                    let installed = try installUpdate(dmg: file, latest: latest)
                    try? FileManager.default.removeItem(at: file)
                    showInstalled(appURL: installed, latest: latest)
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    showInstallError()
                }
            }
        }
    }

    @MainActor
    private static func showHashError() {
        let alert = NSAlert()
        alert.messageText = "Could not verify the update"
        alert.informativeText = "The downloaded file does not match the published hash. The update was not installed. Try again, or download the DMG from GitHub."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Install

    private static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return -1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Mounts the DMG, checks the app inside, and copies it into Applications.
    /// If Drive Cloner runs from Applications, it replaces that copy.
    @MainActor
    private static func installUpdate(dmg: URL, latest: String) throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("DriveClonerUpdate-\(UUID().uuidString)")
        let mount = work.appendingPathComponent("mnt")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        guard run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noverify", "-mountpoint", mount.path, dmg.path]) == 0 else {
            throw InstallError.mount
        }
        defer { _ = run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        let newApp = mount.appendingPathComponent("DriveCloner.app")
        guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
              let bundleID = info["CFBundleIdentifier"] as? String,
              bundleID == Bundle.main.bundleIdentifier,
              let version = info["CFBundleShortVersionString"] as? String,
              compare(version, latest) == .orderedSame else {
            throw InstallError.badApp
        }

        let stage = work.appendingPathComponent("DriveCloner.app")
        guard run("/usr/bin/ditto", [newApp.path, stage.path]) == 0 else { throw InstallError.copy }
        guard run("/usr/bin/codesign", ["--verify", "--deep", stage.path]) == 0 else {
            throw InstallError.badApp
        }

        let current = Bundle.main.bundleURL
        let dest = current.deletingLastPathComponent().path == "/Applications"
            ? current
            : URL(fileURLWithPath: "/Applications/DriveCloner.app")
        let backup = work.appendingPathComponent("old.app")
        let hadOld = fm.fileExists(atPath: dest.path)
        if hadOld {
            try fm.moveItem(at: dest, to: backup)
        }
        if run("/usr/bin/ditto", [stage.path, dest.path]) != 0 {
            if hadOld { try? fm.moveItem(at: backup, to: dest) }
            throw InstallError.copy
        }
        return dest
    }

    @MainActor
    private static func showInstalled(appURL: URL, latest: String) {
        let alert = NSAlert()
        alert.messageText = "Update installed"
        alert.informativeText = "Drive Cloner \(latest) is installed in \(appURL.deletingLastPathComponent().path). Restart Drive Cloner to use the new version."
        alert.addButton(withTitle: "Restart Now")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-n", appURL.path]
            try? process.run()
            process.waitUntilExit()
            NSApp.terminate(nil)
        }
    }

    @MainActor
    private static func showInstallError() {
        let alert = NSAlert()
        alert.messageText = "Could not install the update"
        alert.informativeText = "The update was not installed. Download the DMG from GitHub, open it, and drag Drive Cloner to Applications."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

/// Downloads the update DMG and shows a small window with a progress bar.
final class UpdateDownload: NSObject, URLSessionDownloadDelegate {
    private let url: URL
    private let destination: URL
    private let latest: String
    private let onFinish: (Result<URL, Error>) -> Void

    private var panel: NSPanel?
    private var bar: NSProgressIndicator?
    private var label: NSTextField?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var tempURL: URL?
    private var moveError: Error?
    private var finished = false

    init(url: URL, destination: URL, latest: String, onFinish: @escaping (Result<URL, Error>) -> Void) {
        self.url = url
        self.destination = destination
        self.latest = latest
        self.onFinish = onFinish
    }

    func start() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 120),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Downloading Update"
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let text = NSTextField(labelWithString: "Downloading Drive Cloner \(latest)…")
        text.frame = NSRect(x: 20, y: 84, width: 400, height: 20)
        panel.contentView?.addSubview(text)

        let progress = NSProgressIndicator(frame: NSRect(x: 20, y: 56, width: 400, height: 20))
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 100
        progress.doubleValue = 0
        panel.contentView?.addSubview(progress)

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.frame = NSRect(x: 350, y: 14, width: 70, height: 28)
        cancel.bezelStyle = .rounded
        panel.contentView?.addSubview(cancel)

        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.panel = panel
        self.bar = progress
        self.label = text

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: OperationQueue.main)
        self.session = session
        let task = session.downloadTask(with: url)
        self.task = task
        task.resume()
    }

    @objc private func cancelPressed() {
        task?.cancel()
    }

    private func closePanel() {
        panel?.orderOut(nil)
        panel = nil
    }

    private func finish(_ result: Result<URL, Error>) {
        precondition(Thread.isMainThread)
        guard !finished else { return }
        finished = true
        session?.invalidateAndCancel()
        session = nil
        closePanel()
        onFinish(result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let written = formatter.string(fromByteCount: totalBytesWritten)
        if totalBytesExpectedToWrite > 0 {
            let percent = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100
            bar?.doubleValue = min(100, max(0, percent))
            let total = formatter.string(fromByteCount: totalBytesExpectedToWrite)
            label?.stringValue = "Downloading Drive Cloner \(latest)… \(written) of \(total)"
        } else {
            label?.stringValue = "Downloading Drive Cloner \(latest)… \(written)"
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            let fm = FileManager.default
            try? fm.removeItem(at: destination)
            try fm.moveItem(at: location, to: destination)
            tempURL = destination
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            finish(.failure(error))
        } else if let moveError = moveError {
            finish(.failure(moveError))
        } else if let tempURL = tempURL {
            finish(.success(tempURL))
        } else {
            finish(.failure(URLError(.cannotWriteToFile)))
        }
    }
}
