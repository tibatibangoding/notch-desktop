import Combine
import Foundation

@MainActor
public final class UpdateCheckerService: ObservableObject {
    @Published public private(set) var isChecking: Bool = false
    @Published public private(set) var statusMessage: String? = nil
    @Published public private(set) var availableVersion: String? = nil
    @Published public private(set) var releaseURL: URL? = nil
    @Published public private(set) var lastCheckedAt: Date? = nil

    public let currentVersion: String
    public let buildNumber: String
    public let runtimeArchitecture: String

    private let urlSession: URLSession

    public init(bundle: Bundle = .main, urlSession: URLSession = .shared) {
        let rawVersion = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.currentVersion = (rawVersion?.isEmpty == false) ? rawVersion! : "1.0.0"

        let rawBuild = (bundle.infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.buildNumber = (rawBuild?.isEmpty == false) ? rawBuild! : "1"

        #if arch(arm64)
        self.runtimeArchitecture = "Apple Silicon (arm64)"
        #elseif arch(x86_64)
        self.runtimeArchitecture = "Intel (x86_64)"
        #else
        self.runtimeArchitecture = "Unknown"
        #endif

        self.urlSession = urlSession
    }

    public func checkForUpdates(appcastURLString: String) async {
        guard !isChecking else { return }

        let trimmed = appcastURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            statusMessage = "Enter a valid https:// appcast URL (http:// is allowed only for 127.0.0.1 or localhost)."
            availableVersion = nil
            releaseURL = nil
            return
        }

        let isAllowedLoopbackHTTP = (scheme == "http") && (host == "127.0.0.1" || host == "localhost")
        guard scheme == "https" || isAllowedLoopbackHTTP else {
            statusMessage = "Appcast URL must use https:// (http:// is allowed only for 127.0.0.1 or localhost)."
            availableVersion = nil
            releaseURL = nil
            return
        }

        isChecking = true
        statusMessage = "Checking for updates…"
        availableVersion = nil
        releaseURL = nil

        defer {
            isChecking = false
            lastCheckedAt = Date()
        }

        do {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 10.0
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("TibaTibaNotch/\(currentVersion)", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await urlSession.data(for: request)
            if let httpResponse = response as? HTTPURLResponse,
               !(200...299).contains(httpResponse.statusCode) {
                statusMessage = "Update server returned HTTP \(httpResponse.statusCode)."
                return
            }

            guard let latestItem = Self.parseLatestItem(from: data) else {
                statusMessage = "Appcast feed could not be parsed or contains no releases."
                return
            }

            let candidateVersion = latestItem.version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !candidateVersion.isEmpty else {
                statusMessage = "No version information found in the appcast feed."
                return
            }

            let resolvedDownloadURL = (latestItem.enclosureURL ?? latestItem.linkURL)
                .flatMap { Self.validatedWebURL(from: $0) }

            if Self.compareVersions(candidateVersion, currentVersion) == .orderedDescending {
                availableVersion = candidateVersion
                releaseURL = resolvedDownloadURL
                if let title = latestItem.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !title.isEmpty {
                    statusMessage = "Update available: \(title) (v\(candidateVersion))."
                } else {
                    statusMessage = "Update available: v\(candidateVersion)."
                }
            } else {
                availableVersion = nil
                releaseURL = nil
                statusMessage = "You're up to date (v\(currentVersion))."
            }
        } catch let urlError as URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                statusMessage = "No internet connection. Unable to check for updates."
            case .timedOut:
                statusMessage = "Update check timed out."
            case .cannotFindHost, .cannotConnectToHost:
                statusMessage = "Could not reach the update server."
            case .cancelled:
                statusMessage = "Update check cancelled."
            default:
                statusMessage = "Update check failed: \(urlError.localizedDescription)"
            }
        } catch {
            statusMessage = "Update check failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    nonisolated static func parseLatestItem(from data: Data) -> AppcastItem? {
        guard !data.isEmpty else { return nil }
        let delegate = AppcastXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else {
            return nil
        }
        return delegate.items.first
    }

    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lhsParts = numericComponents(from: lhs)
        let rhsParts = numericComponents(from: rhs)
        let count = max(lhsParts.count, rhsParts.count)

        guard count > 0 else {
            return lhs.compare(rhs, options: .numeric)
        }

        for index in 0..<count {
            let left = index < lhsParts.count ? lhsParts[index] : 0
            let right = index < rhsParts.count ? rhsParts[index] : 0
            if left < right {
                return .orderedAscending
            } else if left > right {
                return .orderedDescending
            }
        }
        return .orderedSame
    }

    private nonisolated static func numericComponents(from version: String) -> [Int] {
        let cleaned = version
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .drop(while: { $0 == "v" })

        let mainPart = cleaned.split(separator: "-", maxSplits: 1).first ?? cleaned
        return mainPart
            .split(separator: ".")
            .map { segment in
                let digits = segment.prefix(while: { $0.isNumber })
                return Int(digits) ?? 0
            }
    }

    private nonisolated static func validatedWebURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }
}

struct AppcastItem: Sendable, Equatable {
    var title: String?
    var version: String?
    var linkURL: String?
    var enclosureURL: String?
}

private final class AppcastXMLParserDelegate: NSObject, XMLParserDelegate {
    private(set) var items: [AppcastItem] = []

    private var insideItem = false
    private var currentElement = ""
    private var currentText = ""
    private var currentItem: AppcastItem?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        currentElement = lower
        currentText = ""

        if lower == "item" {
            insideItem = true
            currentItem = AppcastItem()
            return
        }

        guard insideItem else { return }

        if lower == "enclosure" {
            let shortVersion = attributeDict["sparkle:shortVersionString"]
            let sparkleVersion = attributeDict["sparkle:version"]
            let plainVersion = attributeDict["version"]

            if let candidate = shortVersion ?? sparkleVersion ?? plainVersion,
               !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                currentItem?.version = candidate
            }

            if let url = attributeDict["url"],
               !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                currentItem?.enclosureURL = url
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideItem else { return }
        currentText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        defer {
            currentText = ""
            currentElement = ""
        }

        guard insideItem else { return }

        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch lower {
        case "title":
            if !trimmed.isEmpty, currentItem?.title == nil {
                currentItem?.title = trimmed
            }
        case "link":
            if !trimmed.isEmpty, currentItem?.linkURL == nil {
                currentItem?.linkURL = trimmed
            }
        case "sparkle:shortversionstring":
            if !trimmed.isEmpty {
                currentItem?.version = trimmed
            }
        case "sparkle:version":
            if !trimmed.isEmpty, currentItem?.version == nil {
                currentItem?.version = trimmed
            }
        case "item":
            if let item = currentItem {
                items.append(item)
            }
            currentItem = nil
            insideItem = false
        default:
            break
        }
    }
}
