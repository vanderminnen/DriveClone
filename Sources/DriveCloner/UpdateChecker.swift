import AppKit
import Foundation

/// Checks GitHub for a newer release of Drive Cloner and shows the result.
enum UpdateChecker {
    static let owner = "vanderminnen"
    static let repo = "DriveClone"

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
    }

    enum CheckError: Error {
        case badStatus
        case badData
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
        if let assets = object["assets"] as? [[String: Any]] {
            for asset in assets {
                guard let name = asset["name"] as? String,
                      name.lowercased().hasSuffix(".dmg"),
                      let link = asset["browser_download_url"] as? String,
                      let url = URL(string: link) else { continue }
                download = url
                break
            }
        }
        return Release(tagName: tag, pageURL: page, downloadURL: download)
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
        alert.informativeText = "Drive Cloner \(latest) is available. You have version \(current)."
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn {
            if let url = release.downloadURL ?? release.pageURL {
                NSWorkspace.shared.open(url)
            }
        }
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
}
