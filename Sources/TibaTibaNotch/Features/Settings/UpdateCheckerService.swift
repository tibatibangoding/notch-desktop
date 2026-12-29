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

    private nonisolated static let maxResponseBytes = 2 * 1024 * 1024

    public func checkForUpdates(appcastURLString: String) async {
        guard !isChecking else { return }

        let trimmed = appcastURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = Self.validatedWebURL(from: trimmed) else {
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

            if response.expectedContentLength > Int64(Self.maxResponseBytes) || data.count > Self.maxResponseBytes {
                statusMessage = "Appcast feed exceeds the 2 MB size limit."
                return
            }

            let hostOSVersion = ProcessInfo.processInfo.operatingSystemVersion
            let parseOutcome = await Task.detached(priority: .utility) {
                Self.parseFeed(from: data, hostOSVersion: hostOSVersion)
            }.value

            guard parseOutcome.isValidFeed else {
                statusMessage = "Appcast feed could not be parsed."
                return
            }

            lastCheckedAt = Date()

            guard let latestItem = parseOutcome.latestItem else {
                statusMessage = "You're up to date (v\(currentVersion))."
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

    nonisolated static func parseLatestItem(
        from data: Data,
        hostOSVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> AppcastItem? {
        parseFeed(from: data, hostOSVersion: hostOSVersion).latestItem
    }

    private nonisolated static func parseFeed(
        from data: Data,
        hostOSVersion: OperatingSystemVersion
    ) -> (isValidFeed: Bool, latestItem: AppcastItem?) {
        guard !data.isEmpty, data.count <= maxResponseBytes else {
            return (false, nil)
        }
        let delegate = AppcastXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else {
            return (false, nil)
        }

        var bestItem: AppcastItem?
        var bestVersion: SemVer?

        for var item in delegate.items {
            if let minOSString = item.minimumSystemVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
               !minOSString.isEmpty {
                guard let minOS = parseOSVersion(minOSString),
                      compareOSVersion(hostOSVersion, minOS) != .orderedAscending else {
                    continue
                }
            }

            let resolvedVersionString: String?
            if let shortVer = item.shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
               !shortVer.isEmpty {
                resolvedVersionString = shortVer
            } else if let buildVer = item.buildVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
                      buildVer.contains(".") {
                // Only treat build version as SemVer when it uses dotted notation, never raw integer build numbers.
                resolvedVersionString = buildVer
            } else {
                resolvedVersionString = nil
            }

            guard let candidateString = resolvedVersionString,
                  let candidateSemVer = parseSemVer(candidateString) else {
                continue
            }

            item.version = candidateString
            if let currentBest = bestVersion {
                if compareSemVer(candidateSemVer, currentBest) == .orderedDescending {
                    bestVersion = candidateSemVer
                    bestItem = item
                }
            } else {
                bestVersion = candidateSemVer
                bestItem = item
            }
        }

        return (true, bestItem)
    }

    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        guard let left = parseSemVer(lhs), let right = parseSemVer(rhs) else {
            return .orderedSame
        }
        return compareSemVer(left, right)
    }

    private struct SemVer: Sendable, Equatable {
        let core: [Int]
        let prerelease: [String]
    }

    private nonisolated static func parseSemVer(_ raw: String) -> SemVer? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }

        // Strip optional build metadata (+build.123).
        if let plusIndex = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIndex])
        }
        guard !cleaned.isEmpty else { return nil }

        let coreString: String
        let prereleaseIdentifiers: [String]
        if let hyphenIndex = cleaned.firstIndex(of: "-") {
            coreString = String(cleaned[..<hyphenIndex])
            let prePart = String(cleaned[cleaned.index(after: hyphenIndex)...])
            let ids = prePart.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !ids.isEmpty, ids.allSatisfy({ !$0.isEmpty }) else {
                return nil
            }
            prereleaseIdentifiers = ids
        } else {
            coreString = cleaned
            prereleaseIdentifiers = []
        }

        let coreSegments = coreString.split(separator: ".", omittingEmptySubsequences: false)
        guard !coreSegments.isEmpty else { return nil }

        var parsedCore: [Int] = []
        parsedCore.reserveCapacity(coreSegments.count)
        for segment in coreSegments {
            guard !segment.isEmpty,
                  segment.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(segment) else {
                return nil
            }
            parsedCore.append(number)
        }

        return SemVer(core: parsedCore, prerelease: prereleaseIdentifiers)
    }

    private nonisolated static func compareSemVer(_ lhs: SemVer, _ rhs: SemVer) -> ComparisonResult {
        let coreCount = max(lhs.core.count, rhs.core.count)
        for index in 0..<coreCount {
            let left = index < lhs.core.count ? lhs.core[index] : 0
            let right = index < rhs.core.count ? rhs.core[index] : 0
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }

        // Versions without pre-release have higher precedence than pre-release versions.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty {
            return .orderedSame
        }
        if lhs.prerelease.isEmpty {
            return .orderedDescending
        }
        if rhs.prerelease.isEmpty {
            return .orderedAscending
        }

        let minCount = min(lhs.prerelease.count, rhs.prerelease.count)
        for index in 0..<minCount {
            let lID = lhs.prerelease[index]
            let rID = rhs.prerelease[index]
            if lID == rID { continue }

            let lIsNum = lID.allSatisfy { $0.isASCII && $0.isNumber }
            let rIsNum = rID.allSatisfy { $0.isASCII && $0.isNumber }

            if lIsNum && rIsNum {
                let lNum = Int(lID) ?? 0
                let rNum = Int(rID) ?? 0
                if lNum < rNum { return .orderedAscending }
                if lNum > rNum { return .orderedDescending }
                if lID.count != rID.count {
                    return lID.count < rID.count ? .orderedAscending : .orderedDescending
                }
            } else if lIsNum != rIsNum {
                // Numeric identifiers have lower precedence than non-numeric identifiers.
                return lIsNum ? .orderedAscending : .orderedDescending
            } else {
                return lID < rID ? .orderedAscending : .orderedDescending
            }
        }

        if lhs.prerelease.count < rhs.prerelease.count { return .orderedAscending }
        if lhs.prerelease.count > rhs.prerelease.count { return .orderedDescending }
        return .orderedSame
    }

    private nonisolated static func parseOSVersion(_ raw: String) -> OperatingSystemVersion? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let segments = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !segments.isEmpty, segments.count <= 3 else { return nil }

        var numbers: [Int] = []
        for segment in segments {
            guard !segment.isEmpty,
                  segment.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(segment) else {
                return nil
            }
            numbers.append(value)
        }
        return OperatingSystemVersion(
            majorVersion: numbers[0],
            minorVersion: numbers.count > 1 ? numbers[1] : 0,
            patchVersion: numbers.count > 2 ? numbers[2] : 0
        )
    }

    private nonisolated static func compareOSVersion(
        _ lhs: OperatingSystemVersion,
        _ rhs: OperatingSystemVersion
    ) -> ComparisonResult {
        if lhs.majorVersion != rhs.majorVersion {
            return lhs.majorVersion < rhs.majorVersion ? .orderedAscending : .orderedDescending
        }
        if lhs.minorVersion != rhs.minorVersion {
            return lhs.minorVersion < rhs.minorVersion ? .orderedAscending : .orderedDescending
        }
        if lhs.patchVersion != rhs.patchVersion {
            return lhs.patchVersion < rhs.patchVersion ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }

    nonisolated static func validatedWebURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        if scheme == "https" {
            return url
        }
        if scheme == "http" && (host == "127.0.0.1" || host == "localhost") {
            return url
        }
        return nil
    }
}

struct AppcastItem: Sendable, Equatable {
    var title: String?
    var version: String?
    var shortVersion: String?
    var buildVersion: String?
    var minimumSystemVersion: String?
    var linkURL: String?
    var enclosureURL: String?
}

private final class AppcastXMLParserDelegate: NSObject, XMLParserDelegate {
    private(set) var items: [AppcastItem] = []

    private var insideItem = false
    private var currentText = ""
    private var currentItem: AppcastItem?

    private static func attributeValue(in attributes: [String: String], keys: [String]) -> String? {
        let lowerKeys = Set(keys.map { $0.lowercased() })
        for (key, value) in attributes {
            if lowerKeys.contains(key.lowercased()) {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        currentText = ""

        if lower == "item" {
            insideItem = true
            currentItem = AppcastItem()
            return
        }

        guard insideItem else { return }

        if lower == "enclosure" {
            if let shortVersion = Self.attributeValue(
                in: attributeDict,
                keys: ["sparkle:shortVersionString", "shortVersionString"]
            ) {
                currentItem?.shortVersion = shortVersion
                currentItem?.version = shortVersion
            }

            if let buildVersion = Self.attributeValue(
                in: attributeDict,
                keys: ["sparkle:version", "version"]
            ) {
                currentItem?.buildVersion = buildVersion
                if currentItem?.version == nil {
                    currentItem?.version = buildVersion
                }
            }

            if let minOS = Self.attributeValue(
                in: attributeDict,
                keys: ["sparkle:minimumSystemVersion", "minimumSystemVersion"]
            ) {
                currentItem?.minimumSystemVersion = minOS
            }

            if let url = Self.attributeValue(in: attributeDict, keys: ["url"]) {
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
                currentItem?.shortVersion = trimmed
                currentItem?.version = trimmed
            }
        case "sparkle:version":
            if !trimmed.isEmpty {
                currentItem?.buildVersion = trimmed
                if currentItem?.version == nil {
                    currentItem?.version = trimmed
                }
            }
        case "sparkle:minimumsystemversion":
            if !trimmed.isEmpty {
                currentItem?.minimumSystemVersion = trimmed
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
