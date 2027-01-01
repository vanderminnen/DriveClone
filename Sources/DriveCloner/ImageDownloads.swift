import SwiftUI
import Foundation
import AppKit

// MARK: - DistroWatch Linux ISOs

struct DistroISO: Identifiable, Hashable {
    let id: String
    let name: String
    let version: String
    let date: String
    let url: URL
    let filename: String
}

struct DistroRank: Identifiable, Hashable {
    let rank: Int
    let name: String
    let slug: String
    let basedOn: String
    let hits: Int

    var id: String { slug }
}

enum DistroWatch {
    static let pageURL = URL(string: "https://distrowatch.com/dwres.php?resource=latest-mobile")!
    static let popularityURL = URL(string: "https://distrowatch.com/dwres.php?resource=popularity")!
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    enum LoadError: LocalizedError {
        case badResponse(Int)
        case noEntries
        case noRanking

        var errorDescription: String? {
            switch self {
            case .badResponse(let code): return "DistroWatch answered with error \(code). Try again later."
            case .noEntries: return "No Linux ISO links were found on the DistroWatch page."
            case .noRanking: return "No distros were found on the DistroWatch top 100 page."
            }
        }
    }

    private static func fetchHTML(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LoadError.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Fetches the DistroWatch latest releases page and returns the releases
    /// that link directly to an .iso file.
    static func fetchLatest() async throws -> [DistroISO] {
        let html = try await fetchHTML(pageURL)
        let list = parse(html: html)
        if list.isEmpty { throw LoadError.noEntries }
        return list
    }

    /// Fetches the DistroWatch Page Hit Ranking page and returns the top 100
    /// distributions for the last 12 months.
    static func fetchTop100() async throws -> [DistroRank] {
        let html = try await fetchHTML(popularityURL)
        let list = parseRanking(html: html)
        if list.isEmpty { throw LoadError.noRanking }
        return list
    }

    /// Parses the table rows of the DistroWatch latest-mobile page.
    static func parse(html: String) -> [DistroISO] {
        let rowRegex = try! NSRegularExpression(pattern: "<tr>\\s*<th class=\"News\">(.*?)</th>\\s*<td class=\"News\">(.*?)</td>\\s*</tr>", options: [.dotMatchesLineSeparators])
        let anchorRegex = try! NSRegularExpression(pattern: "<a\\s+([^>]*)>(.*?)</a>", options: [.dotMatchesLineSeparators])
        let hrefRegex = try! NSRegularExpression(pattern: "href=\"([^\"]+)\"", options: [])
        let ns = html as NSString
        var seen = Set<String>()
        var result: [DistroISO] = []

        for row in rowRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let date = cleanText(ns.substring(with: row.range(at: 1)))
            let cell = ns.substring(with: row.range(at: 2))
            let cellNS = cell as NSString
            var anchors: [(href: String, text: String)] = []
            for anchor in anchorRegex.matches(in: cell, range: NSRange(location: 0, length: cellNS.length)) {
                let attrs = cellNS.substring(with: anchor.range(at: 1))
                let text = cleanText(cellNS.substring(with: anchor.range(at: 2)))
                let attrNS = attrs as NSString
                guard let hrefMatch = hrefRegex.firstMatch(in: attrs, range: NSRange(location: 0, length: attrNS.length)) else { continue }
                let href = decodeEntities(attrNS.substring(with: hrefMatch.range(at: 1)))
                anchors.append((href: href, text: text))
            }
            guard let iso = anchors.first(where: {
                let h = $0.href.lowercased()
                return h.hasPrefix("http") && h.contains(".iso")
            }), let url = URL(string: iso.href) else { continue }
            guard seen.insert(url.absoluteString).inserted else { continue }

            let name = anchors.first(where: { a in
                !a.href.lowercased().hasPrefix("http") && !a.text.isEmpty
            })?.text ?? "Linux"
            let version = iso.text.isEmpty ? "latest" : iso.text
            var filename = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
            if filename.isEmpty || !filename.lowercased().contains(".iso") {
                filename = "\(name)-\(version).iso".replacingOccurrences(of: " ", with: "-")
            }
            result.append(DistroISO(id: url.absoluteString, name: name, version: version, date: date, url: url, filename: filename))
        }
        return result
    }

    /// Parses the first ranking table (last 12 months) on the DistroWatch
    /// popularity page. The page also holds other time spans with the same
    /// ranks, so stop after the first 100 entries.
    static func parseRanking(html: String) -> [DistroRank] {
        let rowPattern = "<th class=\"phr1\">(\\d+)</th>\\s*<td class=\"phr2\"><a\\s+([^>]*)>(.*?)</a></td>\\s*<td class=\"phr3\"[^>]*>(.*?)</td>"
        let rowRegex = try! NSRegularExpression(pattern: rowPattern, options: [.dotMatchesLineSeparators])
        let hrefRegex = try! NSRegularExpression(pattern: "href=\"([^\"]+)\"", options: [])
        let titleRegex = try! NSRegularExpression(pattern: "title=\"([^\"]*)\"", options: [])
        let ns = html as NSString
        var seen = Set<String>()
        var result: [DistroRank] = []

        for row in rowRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            if result.count >= 100 { break }
            guard let rank = Int(ns.substring(with: row.range(at: 1))), rank >= 1, rank <= 100 else { continue }
            let attrs = ns.substring(with: row.range(at: 2))
            let attrsNS = attrs as NSString
            guard let hrefMatch = hrefRegex.firstMatch(in: attrs, range: NSRange(location: 0, length: attrsNS.length)) else { continue }
            let slug = decodeEntities(attrsNS.substring(with: hrefMatch.range(at: 1)))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !slug.isEmpty, !slug.contains("/"), !slug.contains("?"), seen.insert(slug).inserted else { continue }

            let name = cleanText(ns.substring(with: row.range(at: 3)))
            var basedOn = ""
            if let titleMatch = titleRegex.firstMatch(in: attrs, range: NSRange(location: 0, length: attrsNS.length)) {
                let title = cleanText(attrsNS.substring(with: titleMatch.range(at: 1)))
                if title.lowercased().hasPrefix("based on:") {
                    basedOn = String(title.dropFirst("based on:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    basedOn = title
                }
            }
            let hitsText = cleanText(ns.substring(with: row.range(at: 4))).replacingOccurrences(of: ",", with: "")
            let digits = hitsText.components(separatedBy: CharacterSet.decimalDigits.inverted).first ?? ""
            let hits = Int(digits) ?? 0
            result.append(DistroRank(rank: rank, name: name, slug: slug, basedOn: basedOn, hits: hits))
        }
        return result
    }

    private static func cleanText(_ text: String) -> String {
        let stripped = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(_ text: String) -> String {
        var out = text
        let named = [
            "&amp;": "&", "&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&apos;": "'",
            "&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&ndash;": "–", "&mdash;": "—",
            "&hellip;": "…"
        ]
        for (key, value) in named { out = out.replacingOccurrences(of: key, with: value) }
        if let regex = try? NSRegularExpression(pattern: "&#(x?[0-9A-Fa-f]+);") {
            let ns = out as NSString
            let matches = regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let token = ns.substring(with: match.range(at: 1))
                let value: UInt32?
                if token.lowercased().hasPrefix("x") {
                    value = UInt32(token.dropFirst(), radix: 16)
                } else {
                    value = UInt32(token, radix: 10)
                }
                if let value = value, let scalar = UnicodeScalar(value) {
                    out = (out as NSString).replacingCharacters(in: match.range, with: String(scalar))
                }
            }
        }
        return out
    }
}

// MARK: - File download

@MainActor
final class ImageDownloader: ObservableObject {
    @Published var isDownloading = false
    @Published var progress: Double = 0
    @Published var received: Int64 = 0
    @Published var expected: Int64 = 0
    @Published var errorText: String?

    private var urlTask: URLSessionDownloadTask?
    private var progressTask: Task<Void, Never>?

    func download(_ url: URL, to destination: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        guard !isDownloading else { return }
        isDownloading = true
        progress = 0
        received = 0
        expected = 0
        errorText = nil

        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")

        let task = URLSession.shared.downloadTask(with: request) { [weak self] temp, response, error in
            // Move the file here: the temporary file is only valid during this callback.
            var outcome: Result<URL, Error>
            if let error = error {
                outcome = .failure(error)
            } else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                outcome = .failure(NSError(domain: "Download", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "The download server answered with error \(http.statusCode). Try another release or another time."]))
            } else if let http = response as? HTTPURLResponse, let mime = http.mimeType?.lowercased(), mime.hasPrefix("text/html") {
                outcome = .failure(NSError(domain: "Download", code: 2, userInfo: [NSLocalizedDescriptionKey: "The server sent a web page instead of an ISO file. Try another release or open the distro page in a browser."]))
            } else if let temp = temp {
                let size = (try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size <= 0 {
                    outcome = .failure(NSError(domain: "Download", code: 3, userInfo: [NSLocalizedDescriptionKey: "The downloaded file is empty."]))
                } else {
                    do {
                        try? FileManager.default.removeItem(at: destination)
                        try FileManager.default.moveItem(at: temp, to: destination)
                        outcome = .success(destination)
                    } catch {
                        outcome = .failure(error)
                    }
                }
            } else {
                outcome = .failure(NSError(domain: "Download", code: 1, userInfo: [NSLocalizedDescriptionKey: "The server did not send a valid answer."]))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.finishDownload(outcome, completion: completion)
            }
        }
        urlTask = task
        task.resume()

        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, let active = self.urlTask else { break }
                self.received = active.countOfBytesReceived
                let total = active.countOfBytesExpectedToReceive
                self.expected = total > 0 ? total : 0
                self.progress = active.progress.fractionCompleted
            }
        }
    }

    private func finishDownload(_ outcome: Result<URL, Error>, completion: @escaping (Result<URL, Error>) -> Void) {
        progressTask?.cancel()
        progressTask = nil
        urlTask = nil
        isDownloading = false
        switch outcome {
        case .success(let saved):
            progress = 1
            completion(.success(saved))
        case .failure(let error):
            let nsError = error as NSError
            if nsError.code == NSURLErrorCancelled {
                errorText = nil
                progress = 0
            } else {
                errorText = nsError.localizedDescription
                completion(.failure(error))
            }
        }
    }

    func cancel() {
        urlTask?.cancel()
    }
}

// MARK: - Microsoft Windows ISOs

struct WindowsISOOption: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let editionID: Int
    let downloadType: Int
    let architecture: String
    let pageURL: URL
}

struct WindowsISOLink {
    let url: URL
    let filename: String
}

enum WindowsISOError: LocalizedError {
    case badResponse(String, Int)
    case missingToken
    case noEnglishSKU(String?)
    case noDownloadLink(String?)
    case notOfficial

    var errorDescription: String? {
        let fallback = "Open Microsoft's download page in Safari to get the ISO."
        switch self {
        case .badResponse(let service, let code):
            if code > 0 {
                return "\(service) answered with error \(code). Try again, or open Microsoft's download page."
            }
            return "\(service) sent an answer that the app could not read. Try again, or open Microsoft's download page."
        case .missingToken:
            return "Microsoft did not send its download session token. Try again, or open Microsoft's download page."
        case .noEnglishSKU(let message):
            if let message = message, !message.isEmpty {
                return "Microsoft did not return an English ISO: \(message) \(fallback)"
            }
            return "Microsoft did not return an English ISO. \(fallback)"
        case .noDownloadLink(let message):
            if let message = message, !message.isEmpty {
                return "Microsoft did not return an ISO link: \(message) \(fallback)"
            }
            return "Microsoft did not return an ISO link. \(fallback)"
        case .notOfficial:
            return "Microsoft sent a link that is not on a Microsoft website. The app stopped the download. Use Microsoft's download page."
        }
    }
}

enum WindowsISO {
    static let options: [WindowsISOOption] = [
        WindowsISOOption(
            id: "win11-x64",
            title: "Windows 11 (x64)",
            detail: "Multi-edition ISO · English (United States) · about 9 GB",
            editionID: 3813,
            downloadType: 1,
            architecture: "x64",
            pageURL: URL(string: "https://www.microsoft.com/en-us/software-download/windows11")!
        ),
        WindowsISOOption(
            id: "win11-arm64",
            title: "Windows 11 (Arm64)",
            detail: "Multi-edition ISO · English (United States) · several GB",
            editionID: 3816,
            downloadType: 2,
            architecture: "arm64",
            pageURL: URL(string: "https://www.microsoft.com/en-us/software-download/windows11arm64")!
        ),
        WindowsISOOption(
            id: "win10-x64",
            title: "Windows 10 (x64)",
            detail: "Version 22H2 · English (United States) · several GB",
            editionID: 2618,
            downloadType: 1,
            architecture: "x64",
            pageURL: URL(string: "https://www.microsoft.com/en-us/software-download/windows10ISO")!
        ),
    ]

    private static let profileID = "606624d44113"
    private static let orgID = "y6jn8c31"
    private static let instanceID = "560dc9f3-1aa5-4a2f-b63c-9e18f8d0e175"
    private static let downloadPage = "https://www.microsoft.com/en-us/software-download/windows11"

    private static func queryURL(_ base: String, _ items: [URLQueryItem]) -> URL? {
        var comps = URLComponents(string: base)
        comps?.queryItems = items
        return comps?.url
    }

    private static func fetchData(_ url: URL, session: URLSession, service: String, referer: String? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(DistroWatch.userAgent, forHTTPHeaderField: "User-Agent")
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WindowsISOError.badResponse(service, 0)
        }
        guard (200..<400).contains(http.statusCode) else {
            throw WindowsISOError.badResponse(service, http.statusCode)
        }
        return data
    }

    private static func capture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    private static func errorMessage(from object: Any) -> String? {
        guard let dict = object as? [String: Any] else { return nil }
        var containers: [[String: Any]] = [dict]
        if let validation = dict["ValidationContainer"] as? [String: Any] {
            containers.append(validation)
        }
        for container in containers {
            guard let errors = container["Errors"] as? [Any] else { continue }
            for item in errors {
                if let text = item as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return text
                }
                if let error = item as? [String: Any] {
                    for key in ["Value", "Message", "Description"] {
                        if let text = error[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return text
                        }
                    }
                }
            }
        }
        return nil
    }

    /// Asks Microsoft's official download service for a fresh ISO link.
    /// Microsoft links expire, so call this each time the user starts a download.
    static func resolve(option: WindowsISOOption) async throws -> WindowsISOLink {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 60
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let sessionID = UUID().uuidString.lowercased()

        // Warm up the download page, as a browser does.
        if let page = URL(string: downloadPage) {
            _ = try? await fetchData(page, session: session, service: "Microsoft download page")
        }
        _ = try await fetchData(
            URL(string: "https://vlscppe.microsoft.com/tags?org_id=\(orgID)&session_id=\(sessionID)")!,
            session: session,
            service: "Microsoft download protection"
        )
        let mdtData = try await fetchData(
            URL(string: "https://ov-df.microsoft.com/mdt.js?instanceId=\(instanceID)&PageId=si&session_id=\(sessionID)")!,
            session: session,
            service: "Microsoft download protection"
        )
        let mdtText = String(decoding: mdtData, as: UTF8.self)
        guard let w = capture(pattern: "[?&]w=([A-Fa-f0-9]+)", in: mdtText),
              let rticks = capture(pattern: "rticks\\s*=\\s*\"?\\+?(\\d+)", in: mdtText) else {
            throw WindowsISOError.missingToken
        }
        let mdt = Int64(Date().timeIntervalSince1970 * 1000)
        guard let replyURL = queryURL("https://ov-df.microsoft.com/", [
            URLQueryItem(name: "session_id", value: sessionID),
            URLQueryItem(name: "CustomerId", value: instanceID),
            URLQueryItem(name: "PageId", value: "si"),
            URLQueryItem(name: "w", value: w),
            URLQueryItem(name: "mdt", value: String(mdt)),
            URLQueryItem(name: "rticks", value: rticks),
        ]) else {
            throw WindowsISOError.missingToken
        }
        _ = try await fetchData(replyURL, session: session, service: "Microsoft download protection")

        let skuBase = "https://www.microsoft.com/software-download-connector/api/getskuinformationbyproductedition"
        var skuID: String?
        var lastMessage: String?
        for attempt in 0..<2 {
            guard let skuURL = queryURL(skuBase, [
                URLQueryItem(name: "profile", value: profileID),
                URLQueryItem(name: "productEditionId", value: String(option.editionID)),
                URLQueryItem(name: "SKU", value: "undefined"),
                URLQueryItem(name: "friendlyFileName", value: "undefined"),
                URLQueryItem(name: "Locale", value: "en-US"),
                URLQueryItem(name: "sessionID", value: sessionID),
            ]) else {
                throw WindowsISOError.noEnglishSKU(lastMessage)
            }
            let data = try await fetchData(skuURL, session: session, service: "Microsoft ISO list")
            guard let json = try? JSONSerialization.jsonObject(with: data) else {
                throw WindowsISOError.badResponse("Microsoft ISO list", 0)
            }
            lastMessage = errorMessage(from: json) ?? lastMessage
            if let dict = json as? [String: Any], let skus = dict["Skus"] as? [[String: Any]] {
                let exact = skus.first { (($0["Language"] as? String) ?? "").caseInsensitiveCompare("English") == .orderedSame }
                let fallback = skus.first { ((($0["Language"] as? String) ?? "").lowercased()).hasPrefix("english") }
                if let chosen = exact ?? fallback, let rawID = chosen["Id"] {
                    if let text = rawID as? String {
                        skuID = text
                    } else if let number = rawID as? NSNumber {
                        skuID = number.stringValue
                    }
                    if skuID != nil { break }
                }
            }
            if attempt == 0 {
                try? await Task<Never, Never>.sleep(nanoseconds: 1_200_000_000)
            }
        }
        guard let sku = skuID else {
            throw WindowsISOError.noEnglishSKU(lastMessage)
        }

        let linkBase = "https://www.microsoft.com/software-download-connector/api/GetProductDownloadLinksBySku"
        guard let linkURL = queryURL(linkBase, [
            URLQueryItem(name: "profile", value: profileID),
            URLQueryItem(name: "productEditionId", value: "undefined"),
            URLQueryItem(name: "SKU", value: sku),
            URLQueryItem(name: "friendlyFileName", value: "undefined"),
            URLQueryItem(name: "Locale", value: "en-US"),
            URLQueryItem(name: "sessionID", value: sessionID),
        ]) else {
            throw WindowsISOError.noDownloadLink(lastMessage)
        }
        let linkData = try await fetchData(linkURL, session: session, service: "Microsoft ISO link", referer: downloadPage)
        guard let linkJSON = try? JSONSerialization.jsonObject(with: linkData) else {
            throw WindowsISOError.badResponse("Microsoft ISO link", 0)
        }
        let message = errorMessage(from: linkJSON)
        guard let dict = linkJSON as? [String: Any], let choices = dict["ProductDownloadOptions"] as? [[String: Any]] else {
            throw WindowsISOError.noDownloadLink(message)
        }

        var candidates: [(url: URL, type: Int?, filename: String)] = []
        for choice in choices {
            guard let uri = choice["Uri"] as? String, let url = URL(string: uri), url.scheme?.lowercased() == "https" else { continue }
            let type = (choice["DownloadType"] as? NSNumber)?.intValue
            let filename = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
            candidates.append((url: url, type: type, filename: filename))
        }
        let chosen = candidates.first { $0.type == option.downloadType }
            ?? candidates.first { $0.filename.lowercased().contains(option.architecture.lowercased()) }
            ?? (candidates.count == 1 ? candidates.first : nil)
        guard let chosen else {
            throw WindowsISOError.noDownloadLink(message)
        }
        guard let host = chosen.url.host?.lowercased(), host == "microsoft.com" || host.hasSuffix(".microsoft.com") else {
            throw WindowsISOError.notOfficial
        }
        var filename = chosen.filename
        if filename.isEmpty || !filename.lowercased().hasSuffix(".iso") {
            filename = option.id + "-English.iso"
        }
        return WindowsISOLink(url: chosen.url, filename: filename)
    }
}

// MARK: - linux.wtf Catalog API

struct LinuxWtfDistribution: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let releaseLabel: String?

    enum CodingKeys: String, CodingKey {
        case id, name
        case releaseLabel = "release_label"
    }
}

struct LinuxWtfCatalogPage: Decodable {
    let items: [LinuxWtfDistribution]
    let total: Int?
}

struct LinuxWtfDistributionDetail: Decodable {
    let id: String
    let name: String
    let releaseLabel: String?
    let releases: [LinuxWtfRelease]?

    enum CodingKeys: String, CodingKey {
        case id, name, releases
        case releaseLabel = "release_label"
    }
}

struct LinuxWtfRelease: Decodable, Hashable {
    let id: String
    let version: String?
    let label: String?
    let current: Bool?
    let downloads: [LinuxWtfDownload]?
}

struct LinuxWtfDownload: Decodable, Hashable {
    let id: String
    let label: String?
    let architecture: String?
    let kind: String?
    let officialURL: String?
    let filename: String?
    let upstreamSizeBytes: Int64?
    let official: LinuxWtfOfficial?
    let hosted: LinuxWtfHosted?

    enum CodingKeys: String, CodingKey {
        case id, label, architecture, kind, filename, official, hosted
        case officialURL = "official_url"
        case upstreamSizeBytes = "upstream_size_bytes"
    }

    var directISOURL: URL? {
        var candidates: [String] = []
        if official?.kind?.lowercased() != "download-page", let raw = official?.url {
            candidates.append(raw)
        }
        if hosted?.available == true, let raw = hosted?.url {
            candidates.append(raw)
        }
        if kind?.lowercased() != "download-page", let raw = officialURL {
            candidates.append(raw)
        }
        for raw in candidates where !raw.isEmpty {
            guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
            if url.path.lowercased().hasSuffix(".iso") {
                return url
            }
        }
        return nil
    }
}

struct LinuxWtfOfficial: Decodable, Hashable {
    let url: String?
    let kind: String?
}

struct LinuxWtfHosted: Decodable, Hashable {
    let available: Bool?
    let url: String?
}

struct LinuxWtfISODownload: Identifiable, Hashable {
    let id: String
    let title: String
    let filename: String
    let url: URL
    let architecture: String?
    let sizeBytes: Int64?

    var sizeText: String? {
        guard let sizeBytes = sizeBytes, sizeBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var architectureText: String? {
        switch architecture?.lowercased() {
        case "x86_64": return "Intel/AMD 64-bit"
        case "aarch64": return "Arm 64-bit"
        case .some(let other): return other
        case .none: return nil
        }
    }

    var summaryText: String {
        var parts = [filename]
        if let architectureText = architectureText { parts.append(architectureText) }
        if let sizeText = sizeText { parts.append(sizeText) }
        return parts.joined(separator: " · ")
    }
}

enum LinuxWtf {
    static let baseURL = URL(string: "https://linux.wtf/api/v1")!

    enum LoadError: LocalizedError {
        case badResponse(Int)
        case badPayload
        case noCatalog

        var errorDescription: String? {
            switch self {
            case .badResponse(let code): return "linux.wtf answered with error \(code)."
            case .badPayload: return "linux.wtf sent an answer that the app could not read."
            case .noCatalog: return "linux.wtf returned an empty catalog."
            }
        }
    }

    private static func fetch<T: Decodable>(_ type: T.Type, url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(DistroWatch.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LoadError.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw LoadError.badPayload
        }
    }

    static func fetchCatalog() async throws -> [LinuxWtfDistribution] {
        var all: [LinuxWtfDistribution] = []
        var offset = 0
        while all.count < 2000 {
            var comps = URLComponents(url: baseURL.appendingPathComponent("distributions"), resolvingAgainstBaseURL: false)
            comps?.queryItems = [
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "offset", value: String(offset)),
            ]
            guard let url = comps?.url else { throw LoadError.badResponse(0) }
            let page = try await fetch(LinuxWtfCatalogPage.self, url: url)
            all.append(contentsOf: page.items)
            offset += page.items.count
            if page.items.isEmpty { break }
            if let total = page.total, offset >= total { break }
            if page.items.count < 100 { break }
        }
        if all.isEmpty { throw LoadError.noCatalog }
        return all
    }

    static func fetchDetail(id: String) async throws -> LinuxWtfDistributionDetail {
        let url = baseURL.appendingPathComponent("distributions").appendingPathComponent(id)
        return try await fetch(LinuxWtfDistributionDetail.self, url: url)
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Matches a DistroWatch entry to a linux.wtf catalog entry. Only exact
    /// names/ids and a few known aliases are used, so related distros such
    /// as Kubuntu are not treated as Ubuntu.
    static func match(for distro: DistroRank, in catalog: [LinuxWtfDistribution]) -> LinuxWtfDistribution? {
        let aliases = [
            "mint": "linuxmint",
            "endeavour": "endeavouros",
            "alma": "almalinux",
            "redhat": "rhel",
        ]
        let slug = normalize(distro.slug)
        let name = normalize(distro.name)
        let target = aliases[slug] ?? slug
        return catalog.first { item in
            let itemID = normalize(item.id)
            let itemName = normalize(item.name)
            return itemID == target || itemID == name || itemName == target || itemName == name
        }
    }

    /// Returns the direct ISO downloads for the current release. Only
    /// x86_64 and aarch64 ISO files are included. Download options that only
    /// lead to a download page are skipped.
    static func directISODownloads(from detail: LinuxWtfDistributionDetail) -> [LinuxWtfISODownload] {
        let releases = detail.releases ?? []
        guard let release = releases.first(where: { $0.current == true }) ?? releases.first else { return [] }
        var entries: [(index: Int, archRank: Int, download: LinuxWtfISODownload)] = []
        for (index, item) in (release.downloads ?? []).enumerated() {
            if let kind = item.kind?.lowercased(), kind == "download-page" { continue }
            let arch = item.architecture?.lowercased()
            if let arch = arch, arch != "x86_64" && arch != "aarch64" { continue }
            guard let url = item.directISOURL else { continue }
            var filename = (item.filename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if filename.isEmpty {
                filename = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
            }
            guard filename.lowercased().hasSuffix(".iso") else { continue }
            let rawTitle = (item.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawTitle.isEmpty ? filename : rawTitle
            let archRank: Int
            if arch == "x86_64" {
                archRank = 0
            } else if arch == "aarch64" {
                archRank = 1
            } else {
                archRank = 2
            }
            let download = LinuxWtfISODownload(id: item.id, title: title, filename: filename, url: url, architecture: arch, sizeBytes: item.upstreamSizeBytes)
            entries.append((index: index, archRank: archRank, download: download))
        }
        entries.sort { lhs, rhs in
            if lhs.archRank != rhs.archRank { return lhs.archRank < rhs.archRank }
            return lhs.index < rhs.index
        }
        return entries.map { $0.download }
    }
}

// MARK: - DistroWatch Top 100

@MainActor
final class DistroTop100Model: ObservableObject {
    @Published var distros: [DistroRank] = []
    @Published var isLoading = false
    @Published var errorText: String?
    @Published var catalog: [LinuxWtfDistribution] = []
    @Published var catalogError: String?
    @Published var loadingDetailFor: String?
    @Published var detailDistroID: String?
    @Published var selectedDetail: LinuxWtfDistributionDetail?
    @Published var detailError: String?

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorText = nil
        catalogError = nil
        clearDetail()
        do {
            distros = try await DistroWatch.fetchTop100()
        } catch {
            errorText = error.localizedDescription
        }
        do {
            catalog = try await LinuxWtf.fetchCatalog()
        } catch {
            catalog = []
            catalogError = error.localizedDescription
        }
        isLoading = false
    }

    func matchingDistribution(for distro: DistroRank) -> LinuxWtfDistribution? {
        LinuxWtf.match(for: distro, in: catalog)
    }

    func loadDetail(for distro: DistroRank, force: Bool = false) {
        guard let match = matchingDistribution(for: distro) else {
            detailDistroID = distro.id
            loadingDetailFor = nil
            selectedDetail = nil
            detailError = nil
            return
        }
        if !force, detailDistroID == distro.id, selectedDetail != nil || loadingDetailFor == distro.id {
            return
        }
        detailDistroID = distro.id
        selectedDetail = nil
        detailError = nil
        loadingDetailFor = distro.id
        let targetID = match.id
        Task {
            do {
                let detail = try await LinuxWtf.fetchDetail(id: targetID)
                guard detailDistroID == distro.id else { return }
                selectedDetail = detail
                loadingDetailFor = nil
            } catch {
                guard detailDistroID == distro.id else { return }
                detailError = error.localizedDescription
                loadingDetailFor = nil
            }
        }
    }

    func clearDetail() {
        loadingDetailFor = nil
        detailDistroID = nil
        selectedDetail = nil
        detailError = nil
    }
}

struct DistroTop100View: View {
    @ObservedObject var downloader: ImageDownloader
    var onUseISO: (URL) -> Void

    @StateObject private var model = DistroTop100Model()
    @State private var search = ""
    @State private var selectedID: String?
    @State private var selectedDownloadID: String?

    private var filteredDistros: [DistroRank] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return model.distros }
        return model.distros.filter { item in
            item.name.lowercased().contains(query) || item.basedOn.lowercased().contains(query) || item.slug.lowercased().contains(query)
        }
    }

    private var selectedDistro: DistroRank? {
        filteredDistros.first { $0.id == selectedID }
    }

    private var directDownloads: [LinuxWtfISODownload] {
        guard let distro = selectedDistro,
              model.detailDistroID == distro.id,
              let detail = model.selectedDetail else { return [] }
        return LinuxWtf.directISODownloads(from: detail)
    }

    private var chosenDownload: LinuxWtfISODownload? {
        if let id = selectedDownloadID, let found = directDownloads.first(where: { $0.id == id }) {
            return found
        }
        return directDownloads.first
    }

    private var downloadSelection: Binding<String> {
        Binding(
            get: { chosenDownload?.id ?? directDownloads.first?.id ?? "" },
            set: { selectedDownloadID = $0 }
        )
    }

    private var downloadText: String {
        let done = ByteCountFormatter.string(fromByteCount: downloader.received, countStyle: .file)
        if downloader.expected > 0 {
            let total = ByteCountFormatter.string(fromByteCount: downloader.expected, countStyle: .file)
            return "Downloading… \(done) of \(total)"
        }
        return "Downloading… \(done)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("This is the DistroWatch Page Hit Ranking top 100 for the last 12 months. Drive Cloner checks the linux.wtf Catalog API for a direct ISO link. Distros with a direct link download in the app. For the rest, the app shows that no direct ISO link exists.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Search distros by name or base", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .disabled(downloader.isDownloading)
                Button("Refresh List") {
                    refresh()
                }
                .disabled(model.isLoading || downloader.isDownloading)
            }

            if model.isLoading && model.distros.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the DistroWatch ranking and linux.wtf catalog…")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 190, alignment: .center)
            } else if let error = model.errorText, model.distros.isEmpty {
                NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
                Button("Try Again") {
                    refresh()
                }
            } else {
                List(selection: $selectedID) {
                    ForEach(filteredDistros) { distro in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(distro.rank)")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                                .frame(width: 26, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(distro.name).font(.body.weight(.semibold))
                                if !distro.basedOn.isEmpty {
                                    Text("Based on: \(distro.basedOn)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                            if distro.hits > 0 {
                                Text("\(distro.hits) hits")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .tag(distro.id)
                        .padding(.vertical, 2)
                    }
                }
                .frame(minHeight: 165, maxHeight: 190)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                .disabled(downloader.isDownloading)

                if let catalogError = model.catalogError, model.catalog.isEmpty {
                    NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: "Could not load direct ISO links from linux.wtf: \(catalogError) Click Refresh List to try again.")
                }

                if let distro = selectedDistro {
                    Text("Selected: #\(distro.rank) \(distro.name)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    directLinkSection(for: distro)
                } else {
                    Text("Pick a distribution in the list.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if let error = downloader.errorText {
                    NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
                }

                Text("DistroWatch updates this ranking each day. Direct ISO links come from the linux.wtf Catalog API. linux.wtf lists file sizes and checksums. The Latest ISO links view has more direct downloads.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            if model.distros.isEmpty && !model.isLoading { await loadInitial() }
        }
        .onChange(of: selectedID) { newValue in
            handleSelectionChange(newValue)
        }
    }

    @ViewBuilder
    private func directLinkSection(for distro: DistroRank) -> some View {
        if model.catalog.isEmpty, model.catalogError != nil {
            EmptyView()
        } else if model.matchingDistribution(for: distro) == nil {
            Text("No direct ISO link exists for this distro.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if downloader.isDownloading {
            VStack(alignment: .leading, spacing: 6) {
                if downloader.expected > 0 {
                    ProgressView(value: downloader.progress)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                HStack(spacing: 8) {
                    Text(downloadText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Stop Download") { downloader.cancel() }
                }
            }
        } else if model.loadingDetailFor == distro.id {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking linux.wtf for direct ISO links…")
                    .font(.callout)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .frame(height: 24)
        } else if let error = model.detailError, model.detailDistroID == distro.id {
            NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
            HStack(spacing: 8) {
                Button("Try Again") {
                    model.loadDetail(for: distro, force: true)
                }
                Spacer()
            }
        } else if model.detailDistroID == distro.id, model.selectedDetail != nil {
            if directDownloads.isEmpty {
                Text("No direct ISO link exists for this distro.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if directDownloads.count > 1 {
                    Picker("ISO file", selection: downloadSelection) {
                        ForEach(directDownloads) { item in
                            Text(item.title).tag(item.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(downloader.isDownloading)
                }
                if let download = chosenDownload {
                    Text(download.summaryText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    HStack(spacing: 8) {
                        Button("Download ISO…") {
                            chooseDownloadDestination(for: download)
                        }
                        .buttonStyle(.borderedProminent)
                        Spacer()
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking linux.wtf for direct ISO links…")
                    .font(.callout)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .frame(height: 24)
        }
    }

    private func loadInitial() async {
        await model.load()
        if let distro = selectedDistro {
            model.loadDetail(for: distro)
        }
    }

    private func refresh() {
        selectedDownloadID = nil
        Task {
            await model.load()
            if let distro = selectedDistro {
                model.loadDetail(for: distro)
            }
        }
    }

    private func handleSelectionChange(_ newValue: String?) {
        selectedDownloadID = nil
        downloader.errorText = nil
        guard let newValue = newValue, let distro = model.distros.first(where: { $0.id == newValue }) else {
            model.clearDetail()
            return
        }
        model.loadDetail(for: distro)
    }

    private func chooseDownloadDestination(for download: LinuxWtfISODownload) {
        let panel = NSSavePanel()
        panel.title = "Save Linux ISO"
        panel.message = "Choose where to save \(download.filename)."
        panel.prompt = "Download Here"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = download.filename
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, var destination = panel.url else { return }
        if destination.pathExtension.lowercased() != "iso" {
            destination = destination.appendingPathExtension("iso")
        }
        downloader.errorText = nil
        downloader.download(download.url, to: destination) { result in
            if case .success(let saved) = result {
                onUseISO(saved)
            }
        }
    }
}

// MARK: - Mist (macOS installers)

struct MistInstaller: Decodable, Identifiable, Hashable {
    let identifier: String?
    let name: String
    let version: String
    let build: String
    let date: String?
    let beta: Bool?
    let compatible: Bool?
    let size: Int64?

    var id: String { "\(name)-\(version)-\(build)" }

    var sizeText: String? {
        guard let size = size, size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

enum MistTool {
    enum MistError: LocalizedError {
        case failed(String)
        case badList

        var errorDescription: String? {
            switch self {
            case .failed(let text): return text.isEmpty ? "Mist did not finish the list request." : text
            case .badList: return "Mist did not return a valid list of installers."
            }
        }
    }

    /// Finds the mist command-line tool in the usual install locations and PATH.
    static func findCLI() -> URL? {
        var directoryURLs: [URL] = []
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            directoryURLs.append(contentsOf: path.split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) })
        }
        directoryURLs.append(contentsOf: [
            URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
            URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/sbin", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("bin", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true),
        ])
        var seen = Set<String>()
        for directory in directoryURLs {
            let candidate = directory.appendingPathComponent("mist")
            if seen.insert(candidate.path).inserted && FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    static func findApp() -> URL? {
        let candidates = [
            URL(fileURLWithPath: "/Applications/Mist.app"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Mist.app"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func listInstallers(mist: URL, workDir: URL) async throws -> [MistInstaller] {
        let exportURL = workDir.appendingPathComponent("mist-installers.json")
        let result = try await PrivilegedRunner.runToolStdout(mist.path, ["list", "installer", "--export", exportURL.path])
        guard result.exitCode == 0 else {
            throw MistError.failed(result.output)
        }
        guard let data = try? Data(contentsOf: exportURL) else {
            throw MistError.badList
        }
        do {
            return try JSONDecoder().decode([MistInstaller].self, from: data)
        } catch {
            throw MistError.badList
        }
    }
}

@MainActor
final class MistModel: ObservableObject {
    @Published var cliURL: URL?
    @Published var appURL: URL?
    @Published var installers: [MistInstaller] = []
    @Published var isLoading = false
    @Published var errorText: String?
    @Published var isDownloading = false
    @Published var statusText = ""
    @Published var output = ""
    @Published var resultText: String?
    @Published var isError = false

    private var process: Process?
    private var stoppedByUser = false

    func refreshDetection() {
        cliURL = MistTool.findCLI()
        appURL = MistTool.findApp()
    }

    func loadInstallers() {
        refreshDetection()
        guard let cli = cliURL, !isLoading else { return }
        isLoading = true
        errorText = nil
        resultText = nil
        output = ""
        Task {
            let dir = PrivilegedRunner.makeJobDir()
            defer {
                try? FileManager.default.removeItem(at: dir)
                isLoading = false
            }
            do {
                let list = try await MistTool.listInstallers(mist: cli, workDir: dir)
                installers = list
                if list.isEmpty {
                    errorText = "Mist returned an empty list of macOS installers."
                }
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    func startDownload(installer: MistInstaller, to folder: URL) {
        guard let cli = cliURL, !isDownloading else { return }
        if let size = installer.size, size > 0, let free = Self.freeSpace(at: folder), free < size {
            isError = true
            resultText = "Not enough free space in \(folder.path). This installer needs \(installer.sizeText ?? "more") free."
            return
        }
        isDownloading = true
        stoppedByUser = false
        isError = false
        resultText = nil
        output = ""
        statusText = "Mist is starting…"

        let proc = Process()
        proc.executableURL = cli
        proc.arguments = ["download", "installer", installer.build, "image", "--output-directory", folder.path, "--no-ansi"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { self?.append(text) }
        }
        proc.terminationHandler = { [weak self] finished in
            pipe.fileHandleForReading.readabilityHandler = nil
            let tail = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(decoding: tail, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.append(text)
                self.isDownloading = false
                self.statusText = ""
                self.process = nil
                if self.stoppedByUser {
                    self.isError = false
                    self.resultText = "Mist stopped. Partly downloaded files may stay in Mist's temporary folder."
                } else if finished.terminationStatus == 0 {
                    self.isError = false
                    self.resultText = "Mist finished. The DMG is in \(folder.path)."
                } else {
                    self.isError = true
                    self.resultText = "Mist could not finish. Read the details below. Check that the Mac has enough free space."
                }
            }
        }
        do {
            try proc.run()
            process = proc
            statusText = "Mist is downloading the macOS installer. This can take a long time and uses a lot of disk space."
        } catch {
            isDownloading = false
            statusText = ""
            isError = true
            resultText = error.localizedDescription
        }
    }

    func stop() {
        stoppedByUser = true
        statusText = "Stopping Mist…"
        process?.terminate()
    }

    func append(_ text: String) {
        guard !text.isEmpty else { return }
        output += text
        if output.count > 8000 {
            output = String(output.suffix(8000))
        }
    }

    private static func freeSpace(at folder: URL) -> Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return Int64(important) }
        if let capacity = values?.volumeAvailableCapacity { return Int64(capacity) }
        return nil
    }
}

// MARK: - Download Images window

struct ImageDownloadsSheet: View {
    var onUseISO: (URL) -> Void

    @State private var tab = 0

    // Linux ISOs
    @State private var linuxListMode = 0
    @State private var isos: [DistroISO] = []
    @State private var loadingISOs = false
    @State private var isoError: String?
    @State private var isoSearch = ""
    @State private var selectedISOID: String?
    @StateObject private var downloader = ImageDownloader()

    // Windows ISOs
    @State private var windowsSearch = ""
    @State private var selectedWindowsID: String? = WindowsISO.options.first?.id
    @State private var windowsResolvingID: String?
    @State private var windowsError: String?

    // Mist
    @StateObject private var mist = MistModel()
    @State private var mistSearch = ""
    @State private var selectedMistID: String?

    private var filteredISOs: [DistroISO] {
        let query = isoSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return isos }
        return isos.filter { iso in
            iso.name.lowercased().contains(query) || iso.version.lowercased().contains(query) || iso.filename.lowercased().contains(query)
        }
    }

    private var filteredMistInstallers: [MistInstaller] {
        let query = mistSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return mist.installers }
        return mist.installers.filter { item in
            item.name.lowercased().contains(query) || item.version.lowercased().contains(query) || item.build.lowercased().contains(query)
        }
    }

    private var filteredWindowsOptions: [WindowsISOOption] {
        let query = windowsSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return WindowsISO.options }
        return WindowsISO.options.filter { option in
            "\(option.title) \(option.detail) microsoft windows".lowercased().contains(query)
        }
    }

    private var selectedISO: DistroISO? { isos.first { $0.id == selectedISOID } }
    private var selectedWindows: WindowsISOOption? { filteredWindowsOptions.first { $0.id == selectedWindowsID } }
    private var selectedMistInstaller: MistInstaller? { mist.installers.first { $0.id == selectedMistID } }

    private var anyDownloadRunning: Bool {
        downloader.isDownloading || mist.isDownloading || windowsResolvingID != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Source", selection: $tab) {
                Text("Linux ISOs (OpenSource)").tag(0)
                Text("Windows ISOs (Microsoft)").tag(1)
                Text("macOS installers (Mist)").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(anyDownloadRunning)

            if tab == 0 {
                linuxTab
            } else if tab == 1 {
                windowsTab
            } else {
                mistTab
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Linux tab

    private var linuxTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Linux list", selection: $linuxListMode) {
                Text("Latest ISO links").tag(0)
                Text("Top 100 distros").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(downloader.isDownloading)

            if linuxListMode == 0 {
                linuxLatestTab
            } else {
                DistroTop100View(downloader: downloader, onUseISO: onUseISO)
            }
        }
        .task {
            if linuxListMode == 0 && isos.isEmpty && !loadingISOs { await loadISOs() }
        }
    }

    private var linuxLatestTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pick a recent Linux release from DistroWatch. The app downloads the ISO straight from the distribution's download link and sets it as the USB image file.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Search Linux distros or versions", text: $isoSearch)
                    .textFieldStyle(.roundedBorder)
                    .disabled(loadingISOs || downloader.isDownloading)
                Button("Refresh List") {
                    Task { await loadISOs() }
                }
                .disabled(loadingISOs || downloader.isDownloading)
            }

            if loadingISOs && isos.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the DistroWatch releases page…").font(.callout).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220, alignment: .center)
            } else if let error = isoError, isos.isEmpty {
                NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
                Button("Try Again") {
                    Task { await loadISOs() }
                }
            } else {
                List(selection: $selectedISOID) {
                    ForEach(filteredISOs) { iso in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(iso.name) \(iso.version)").font(.body.weight(.semibold))
                                if !iso.date.isEmpty {
                                    Text(iso.date).font(.caption).foregroundColor(.secondary)
                                }
                            }
                            Text(iso.filename)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .tag(iso.id)
                        .padding(.vertical, 2)
                    }
                }
                .frame(minHeight: 220, maxHeight: 250)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                .disabled(downloader.isDownloading)

                if let iso = selectedISO {
                    Text("Selected: \(iso.name) \(iso.version) — the file downloads from \(iso.url.host ?? "the distro mirror").")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }

                if downloader.isDownloading {
                    VStack(alignment: .leading, spacing: 6) {
                        if downloader.expected > 0 {
                            ProgressView(value: downloader.progress)
                        } else {
                            ProgressView().progressViewStyle(.linear)
                        }
                        HStack(spacing: 8) {
                            Text(downloadText)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("Stop Download") { downloader.cancel() }
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        Button("Download ISO…") {
                            guard let iso = selectedISO else { return }
                            chooseISODestination(for: iso)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedISO == nil || loadingISOs)
                        Spacer()
                    }
                }

                if let error = downloader.errorText {
                    NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
                }

                Text("DistroWatch lists the new releases and their direct ISO links. DistroWatch does not show checksums on this page. Check the file on the distribution's own site if you need a checksum or signature. Some large distros take a while to download.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Windows tab

    private var windowsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pick an official Microsoft Windows ISO. Microsoft does not publish fixed links: it makes a new link that expires. The app asks Microsoft's download service for a fresh link when you click Download ISO.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            NoticeRow(icon: "info.circle", color: .secondary, text: "These are large English (United States) ISOs. Use x64 for most PCs and Intel Macs. Use Arm64 only for Windows on Arm virtual machines. A Windows ISO is an installer image, not a live desktop.")

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Search Windows ISOs by name or architecture", text: $windowsSearch)
                    .textFieldStyle(.roundedBorder)
                    .disabled(downloader.isDownloading || windowsResolvingID != nil)
            }

            List(selection: $selectedWindowsID) {
                ForEach(filteredWindowsOptions) { option in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.title).font(.body.weight(.semibold))
                        Text(option.detail).font(.caption).foregroundColor(.secondary)
                    }
                    .tag(option.id)
                    .padding(.vertical, 2)
                }
            }
            .frame(minHeight: 120, maxHeight: 140)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
            .overlay {
                if filteredWindowsOptions.isEmpty && !windowsSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("No Windows ISO matches your search.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
            }
            .disabled(downloader.isDownloading || windowsResolvingID != nil)

            if downloader.isDownloading {
                VStack(alignment: .leading, spacing: 6) {
                    if downloader.expected > 0 {
                        ProgressView(value: downloader.progress)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    HStack(spacing: 8) {
                        Text(downloadText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Stop Download") { downloader.cancel() }
                    }
                }
            } else if windowsResolvingID != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Asking Microsoft for a fresh download link…")
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(height: 24)
            } else {
                HStack(spacing: 8) {
                    Button("Download ISO…") {
                        guard let option = selectedWindows else { return }
                        startWindowsDownload(option)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedWindows == nil)
                    Button("Open Microsoft Page") {
                        if let option = selectedWindows { NSWorkspace.shared.open(option.pageURL) }
                    }
                    .disabled(selectedWindows == nil)
                    Spacer()
                }
            }

            if let error = windowsError {
                NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
            }
            if let error = downloader.errorText {
                NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
            }

            Text("The link from Microsoft is valid for a short time. If the download stops or fails, click Download ISO again to get a new link. Microsoft changes its download service from time to time. If this tab fails, use Open Microsoft Page in Safari.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func startWindowsDownload(_ option: WindowsISOOption) {
        guard !downloader.isDownloading, windowsResolvingID == nil else { return }
        windowsResolvingID = option.id
        windowsError = nil
        downloader.errorText = nil
        Task {
            do {
                let link = try await WindowsISO.resolve(option: option)
                windowsResolvingID = nil
                chooseWindowsDestination(for: option, link: link)
            } catch {
                windowsResolvingID = nil
                windowsError = error.localizedDescription
            }
        }
    }

    private func chooseWindowsDestination(for option: WindowsISOOption, link: WindowsISOLink) {
        let panel = NSSavePanel()
        panel.title = "Save Windows ISO"
        panel.message = "Choose where to save \(option.title) English ISO."
        panel.prompt = "Download Here"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = link.filename
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, var destination = panel.url else { return }
        if destination.pathExtension.lowercased() != "iso" {
            destination = destination.appendingPathExtension("iso")
        }
        windowsError = nil
        downloader.download(link.url, to: destination) { result in
            if case .success(let saved) = result {
                onUseISO(saved)
            }
        }
    }

    private var downloadText: String {
        let done = ByteCountFormatter.string(fromByteCount: downloader.received, countStyle: .file)
        if downloader.expected > 0 {
            let total = ByteCountFormatter.string(fromByteCount: downloader.expected, countStyle: .file)
            return "Downloading… \(done) of \(total)"
        }
        return "Downloading… \(done)"
    }

    private func loadISOs() async {
        guard !loadingISOs else { return }
        loadingISOs = true
        isoError = nil
        do {
            let list = try await DistroWatch.fetchLatest()
            isos = list
            if selectedISOID == nil || !list.contains(where: { $0.id == selectedISOID }) {
                selectedISOID = list.first?.id
            }
        } catch {
            if isos.isEmpty { isoError = error.localizedDescription }
        }
        loadingISOs = false
    }

    private func chooseISODestination(for iso: DistroISO) {
        let panel = NSSavePanel()
        panel.title = "Save Linux ISO"
        panel.message = "Choose where to save \(iso.name) \(iso.version)."
        panel.prompt = "Download Here"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = iso.filename
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, var destination = panel.url else { return }
        if destination.pathExtension.lowercased() != "iso" {
            destination = destination.appendingPathExtension("iso")
        }
        downloader.download(iso.url, to: destination) { result in
            if case .success(let saved) = result {
                onUseISO(saved)
            }
        }
    }

    // MARK: Mist tab

    private var mistTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mist is a free macOS app from ninxsoft that downloads macOS installers. Drive Cloner uses the mist command-line tool to list them and can save one as a DMG in a folder you choose.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            NoticeRow(icon: "info.circle", color: .secondary, text: "A Mist DMG holds a macOS installer app. It is not a live USB image. Do not flash it raw to a USB stick: it will not boot. To make a bootable macOS USB stick, use Apple's createinstallmedia tool or Mist's bootable installer option. Drive Cloner's USB flash is for live Linux ISOs and raw disk images.")

            if mist.cliURL == nil {
                if let app = mist.appURL {
                    Text("Mist is installed at \(app.path), but the mist command-line tool was not found. Install mist-cli to download installers from this window.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Mist and its command-line tool mist-cli are not installed on this Mac. Install them first, then click Check Again.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button("Open Mist on GitHub") {
                        if let url = URL(string: "https://github.com/ninxsoft/Mist/releases/latest") { NSWorkspace.shared.open(url) }
                    }
                    Button("Get mist-cli") {
                        if let url = URL(string: "https://github.com/ninxsoft/mist-cli/releases/latest") { NSWorkspace.shared.open(url) }
                    }
                    if let app = mist.appURL {
                        Button("Open Mist") { NSWorkspace.shared.open(app) }
                    }
                    Button("Check Again") {
                        mist.refreshDetection()
                    }
                }
                Spacer(minLength: 0)
            } else {
                HStack(spacing: 8) {
                    Text("mist: \(mist.cliURL?.path ?? "")")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Check Again") { mist.loadInstallers() }
                        .disabled(mist.isLoading || mist.isDownloading)
                }

                if mist.isLoading && mist.installers.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Asking Mist for the list of macOS installers…").font(.callout).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
                } else if let error = mist.errorText, mist.installers.isEmpty {
                    NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
                    Button("Try Again") { mist.loadInstallers() }
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                        TextField("Search macOS installers by name, version or build", text: $mistSearch)
                            .textFieldStyle(.roundedBorder)
                            .disabled(mist.isDownloading)
                    }
                    List(selection: $selectedMistID) {
                        ForEach(filteredMistInstallers) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text("\(item.name) \(item.version)").font(.body.weight(.semibold))
                                        if item.beta == true {
                                            Text("Beta").font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 4)
                                                .background(Capsule().fill(Color.orange.opacity(0.25)))
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        Text("Build \(item.build)")
                                        if let date = item.date, !date.isEmpty { Text("· \(date)") }
                                        if let size = item.sizeText { Text("· \(size)") }
                                    }
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                }
                            }
                            .tag(item.id)
                            .padding(.vertical, 2)
                        }
                    }
                    .frame(minHeight: 180, maxHeight: 210)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    .disabled(mist.isDownloading)

                    if mist.isDownloading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(mist.statusText.isEmpty ? "Mist is working…" : mist.statusText)
                                .font(.callout)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                            Spacer()
                            Button("Stop Mist") { mist.stop() }
                        }
                        if !mist.output.isEmpty {
                            ScrollView {
                                Text(mist.output)
                                    .font(.system(.caption2, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                            }
                            .frame(height: 90)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                        }
                    } else {
                        HStack(spacing: 8) {
                            Button("Download DMG…") {
                                guard let item = selectedMistInstaller else { return }
                                chooseMistDestination(for: item)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(selectedMistInstaller == nil)
                            Spacer()
                            if let item = selectedMistInstaller, let size = item.sizeText {
                                Text("Needs \(size) free")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }

                    if let result = mist.resultText {
                        NoticeRow(icon: mist.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                                  color: mist.isError ? .red : .green, text: result)
                    }
                    if let error = mist.errorText, !mist.installers.isEmpty {
                        NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
                    }
                }
            }
        }
        .onAppear {
            mist.refreshDetection()
            if mist.cliURL != nil && mist.installers.isEmpty && !mist.isLoading {
                mist.loadInstallers()
            }
        }
    }

    private func chooseMistDestination(for item: MistInstaller) {
        let panel = NSOpenPanel()
        panel.title = "Choose a Folder for the Mist DMG"
        panel.message = "Mist saves the macOS installer DMG in this folder. It needs about \(item.sizeText ?? "a lot of") free."
        panel.prompt = "Download Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        mist.startDownload(installer: item, to: folder)
    }
}
