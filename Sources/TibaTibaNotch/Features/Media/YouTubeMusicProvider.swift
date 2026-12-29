import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

public enum DetectedBrowserKind: String, Equatable, Sendable {
    case chromium
    case safari
    case other
}

public struct YouTubeOEmbedMetadata: Sendable, Equatable {
    public let title: String
    public let artist: String
    public let artworkURL: URL?

    public init(title: String, artist: String, artworkURL: URL?) {
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
    }
}

@MainActor
public final class YouTubeMusicProvider: MediaProvider, ObservableObject {
    public static let bridgeTimeoutSeconds: TimeInterval = 15.0
    private enum Constants {
        static let maxPendingCommands = 20
        static let browserDiscoveryIntervalSeconds: TimeInterval = 300.0
        static let jsUnsupportedTTLSeconds: TimeInterval = 30.0
        static let automationDeniedTTLSeconds: TimeInterval = 60.0
        static let maxSdefBytesPerFile = 512 * 1024
        static let maxOEmbedCacheEntries = 100
        static let oEmbedFailureTTLSeconds: TimeInterval = 60.0
        static let oEmbedTimeoutSeconds: TimeInterval = 3.0

        static let pollIntervalVisibleSeconds: TimeInterval = 1.5
        static let pollIntervalActiveCollapsedSeconds: TimeInterval = 3.0
        static let pollIntervalIdleCollapsedSeconds: TimeInterval = 15.0
        static let initialProbeDelayNanoseconds: UInt64 = 1_000_000_000

        static let jsProbeBody = #"const sep='\x1f';const v=document.querySelector('video');const ms=(navigator.mediaSession&&navigator.mediaSession.metadata)||null;let title=(ms&&ms.title)||'';let artist=(ms&&ms.artist)||'';let album=(ms&&ms.album)||'';let art='';if(ms&&ms.artwork&&ms.artwork.length){art=ms.artwork[ms.artwork.length-1].src||'';}if(!title){const t=document.querySelector('.title.ytmusic-player-bar');if(t)title=t.textContent||'';}if(!artist){const b=document.querySelector('.byline.ytmusic-player-bar');if(b)artist=b.textContent||'';}if(!title){title=(document.title||'').replace(/\s*[-–—|]\s*YouTube Music$/i,'').trim();}if(!title)return '';const dur=(v&&isFinite(v.duration))?v.duration:0;const pos=(v&&isFinite(v.currentTime))?v.currentTime:0;const playing=(v?!v.paused:false);return [playing?'playing':'paused',title.trim(),artist.trim(),album.trim(),String(dur),String(pos),art.trim()].join(sep);"#
        static let jsProbeScript = "(function(){try{\(jsProbeBody)}catch(e){return '';}})()"

        // macOS NX_KEYTYPE_* constants for HID media key events
        static let nxKeyTypePlay: Int32 = 16
        static let nxKeyTypeNext: Int32 = 17
        static let nxKeyTypePrevious: Int32 = 18

        static let knownChromiumBundleIDs: Set<String> = [
            "com.google.chrome",
            "com.google.chrome.beta",
            "com.google.chrome.canary",
            "com.google.chrome.dev",
            "org.chromium.chromium",
            "company.thebrowser.browser",
            "company.thebrowser.dia",
            "com.brave.browser",
            "com.brave.browser.beta",
            "com.brave.browser.nightly",
            "com.microsoft.edgemac",
            "com.microsoft.edgemac.beta",
            "com.microsoft.edgemac.canary",
            "com.microsoft.edgemac.dev",
            "com.vivaldi.vivaldi",
            "com.vivaldi.vivaldi.snapshot",
            "com.operasoftware.opera",
            "com.operasoftware.operagx",
            "com.operasoftware.operanext",
            "ai.perplexity.comet",
            "net.imput.helium",
            "org.thorium.thorium",
            "ru.yandex.desktop.yandex-browser",
            "com.pushplaylabs.sidekick",
            "com.bookry.wavebox"
        ]

        static let knownSafariBundleIDs: Set<String> = [
            "com.apple.safari",
            "com.apple.safaritechnologypreview",
            "com.kagi.kagimacos"
        ]

        static let knownOtherBrowserBundleIDs: Set<String> = [
            "org.mozilla.firefox",
            "org.mozilla.firefoxdeveloperedition",
            "org.mozilla.nightly",
            "app.zen-browser.zen",
            "io.gitlab.librewolf-community.librewolf",
            "one.ablaze.floorp",
            "com.duckduckgo.macos.browser"
        ]

        static let allKnownBrowserBundleIDs: Set<String> = {
            knownChromiumBundleIDs
                .union(knownSafariBundleIDs)
                .union(knownOtherBrowserBundleIDs)
        }()
    }

    private struct RunningBrowser: Sendable {
        let appName: String
        let bundleID: String
        let pid: pid_t
        let kind: DetectedBrowserKind
        let bundleURL: URL?
    }

    private struct BridgeEntry: Sendable {
        let key: String
        let track: MediaTrack
        let updatedAt: Date
    }

    private struct CachedTabTarget: Sendable, Equatable {
        let bundleID: String
        let appName: String
        let kind: DetectedBrowserKind
        let windowIndex: Int
        let tabIndex: Int
    }

    private struct SdefCacheEntry: Sendable {
        let modDate: Date?
        let isBrowser: Bool
        let kind: DetectedBrowserKind
    }

    private struct BrowserDiscoveryResult: Sendable {
        let bundleIDs: Set<String>
        let sdefEntries: [String: SdefCacheEntry]
    }

    private nonisolated static let trailingYTMusicRegex = try? NSRegularExpression(
        pattern: #"\s*[-–—|]\s*YouTube\s+Music(?:\s*[-–—|].*)?$"#,
        options: [.caseInsensitive]
    )
    private nonisolated static let leadingYTMusicRegex = try? NSRegularExpression(
        pattern: #"^\s*YouTube\s+Music(?:\s*[-–—|].*)?$"#,
        options: [.caseInsensitive]
    )
    private nonisolated static let windowTitlePrefixRegex = try? NSRegularExpression(
        pattern: "^(?:\\(\\d+\\)|▶[\u{FE0E}\u{FE0F}]?|❚❚|🔊)\\s*",
        options: []
    )

    private enum OEmbedCacheEntry: Sendable {
        case success(YouTubeOEmbedMetadata)
        case failure(Date)
    }

    private struct FallbackCandidate: Sendable {
        let parsedTitle: String?
        let videoID: String?
        let audioPlayingHint: Bool
        let isWatch: Bool
        let target: CachedTabTarget?

        var hasVideoOrWatch: Bool { isWatch || videoID != nil }
        var hasParsedTitle: Bool { parsedTitle != nil }
    }

    public let source: MediaSource = .youtubeMusic
    public private(set) var currentTrack: MediaTrack?
    public private(set) var isAvailable: Bool = false
    public var onUpdate: ((MediaTrack?) -> Void)?

    public private(set) var isBridgeConnected: Bool = false
    @Published public private(set) var lastBridgeHeartbeat: Date?
    @Published public private(set) var detectedRunningBrowserNames: [String] = []
    @Published public private(set) var hasNonScriptableBrowserRunning: Bool = false
    public private(set) var activeBrowserName: String? = nil
    @Published public private(set) var automationDeniedBrowserNames: [String] = []
    @Published public private(set) var jsDisabledBrowserNames: [String] = []

    private var bridgeEntries: [String: BridgeEntry] = [:]
    private var lastProbedTrack: MediaTrack?
    private var lastProbedIsFrontmost: Bool = false
    private var lastProbedBrowserName: String?
    private var stickyProbedTitleKey: String? = nil
    private var activeTrackFromBridge: Bool = false
    private var automationDeniedBrowsers: [String: String] = [:]
    private var automationDeniedAtByBundleID: [String: Date] = [:]
    private var jsDisabledBrowsers: [String: String] = [:]
    private var observedYTMusicBrowserBundleIDs: Set<String> = []

    private var hasPlayingBridgeTrack: Bool {
        let now = Date()
        return bridgeEntries.values.contains { entry in
            now.timeIntervalSince(entry.updatedAt) <= Self.bridgeTimeoutSeconds
                && entry.track.isPlaying
        }
    }

    private var pendingCommands: [String] = []
    private nonisolated(unsafe) var commandWaiters: [UUID: CheckedContinuation<[String], Never>] = [:]
    private nonisolated(unsafe) var commandWaiterOrder: [UUID] = []
    private nonisolated(unsafe) var commandWaiterTimeoutTasks: [UUID: Task<Void, Never>] = [:]
    private nonisolated(unsafe) var heartbeatWatchdogTask: Task<Void, Never>?
    private nonisolated(unsafe) var initialRefreshTask: Task<Void, Never>?
    private nonisolated(unsafe) var activeRefreshTask: Task<Void, Never>?
    private nonisolated(unsafe) var fallbackPollTask: Task<Void, Never>?
    private var currentPollInterval: TimeInterval?
    private nonisolated(unsafe) var artworkTask: Task<Void, Never>?
    private var inFlightArtworkURL: URL?
    private var refreshGeneration: UInt64 = 0
    private var isObserving = false
    private var isRefreshing = false
    private var isMediaTabVisible = false

    private var cachedInstalledBrowserBundleIDs: Set<String> = Constants.allKnownBrowserBundleIDs
    private var lastBrowserDiscoveryAt: Date?
    private var sdefScanCache: [String: SdefCacheEntry] = [:]
    private var jsUnsupportedBundleIDs: [String: Date] = [:]
    private var oEmbedCache: [String: OEmbedCacheEntry] = [:]
    private var oEmbedOrder: [String] = []
    private var cachedTabTarget: CachedTabTarget? = nil
    private var fastPollTickCount: Int = 0
    private nonisolated(unsafe) var postCommandRefreshTask: Task<Void, Never>?

    public init() {}

    deinit {
        heartbeatWatchdogTask?.cancel()
        initialRefreshTask?.cancel()
        activeRefreshTask?.cancel()
        postCommandRefreshTask?.cancel()
        fallbackPollTask?.cancel()
        artworkTask?.cancel()
        for task in commandWaiterTimeoutTasks.values {
            task.cancel()
        }
        commandWaiterTimeoutTasks.removeAll()
        let waiters = commandWaiters.values
        commandWaiters.removeAll()
        commandWaiterOrder.removeAll()
        for continuation in waiters {
            continuation.resume(returning: [])
        }
    }

    // MARK: - Pure Testable Helpers

    public nonisolated static func classifyBrowser(
        bundleIdentifier: String,
        appName: String,
        sdefContent: String? = nil
    ) -> DetectedBrowserKind {
        let normalizedID = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if Constants.knownChromiumBundleIDs.contains(normalizedID) {
            return .chromium
        }

        // Handle Dia if bundle ID varies across builds.
        if (normalizedID.hasPrefix("company.thebrowser.") && normalizedID.contains("dia"))
            || normalizedName == "dia" {
            return .chromium
        }

        if Constants.knownSafariBundleIDs.contains(normalizedID) {
            return .safari
        }

        if Constants.knownOtherBrowserBundleIDs.contains(normalizedID) {
            return .other
        }

        if let sdef = sdefContent?.lowercased(), !sdef.isEmpty {
            if sdef.contains("execute") && sdef.contains("javascript") {
                return .chromium
            }
            if sdef.contains("do javascript") {
                return .safari
            }
        }

        return .other
    }

    public nonisolated static func parseWindowOrTabTitle(_ rawTitle: String) -> String? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowered = trimmed.lowercased()
        guard lowered.contains("youtube music") else { return nil }
        guard lowered != "youtube music" else { return nil }

        if let regex = Self.trailingYTMusicRegex {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            let stripped = regex.stringByReplacingMatches(in: trimmed, options: [], range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if stripped != trimmed {
                let cleaned = Self.stripWindowTitlePrefixes(stripped)
                if cleaned.isEmpty || cleaned.lowercased() == "youtube music" {
                    return nil
                }
                return cleaned
            }
        }

        // Handle titles that start directly with "YouTube Music - <Browser>".
        if let leadingRegex = Self.leadingYTMusicRegex {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if leadingRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
                return nil
            }
        }

        return nil
    }

    public nonisolated static func detectTitleAudioPlayingHint(_ rawTitle: String) -> Bool {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lowered = trimmed.lowercased()
        return lowered.contains("audio playing")
            || trimmed.contains("🔊")
            || trimmed.hasPrefix("▶")
    }

    public nonisolated static func extractYouTubeVideoID(from rawURL: String) -> String? {
        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty,
              let components = URLComponents(string: trimmedURL),
              let host = components.host?.lowercased(),
              host.contains("youtube.com"),
              let rawVideoID = components.queryItems?.first(where: { $0.name == "v" })?.value else {
            return nil
        }

        let videoID = rawVideoID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (6...20).contains(videoID.count) else { return nil }

        let isValidASCII = videoID.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57,   // 0-9
                 65...90,   // A-Z
                 97...122,  // a-z
                 95,        // _
                 45:        // -
                return true
            default:
                return false
            }
        }
        return isValidASCII ? videoID : nil
    }

    public nonisolated static func parseOEmbedResponse(_ data: Data) -> YouTubeOEmbedMetadata? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            return nil
        }

        let title = (dict["title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { return nil }

        var artist = (dict["author_name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let topicSuffixes = [" - Topic", " – Topic", " — Topic"]
        for suffix in topicSuffixes {
            if let range = artist.range(of: suffix, options: [.caseInsensitive, .anchored, .backwards]) {
                artist = String(artist[..<range.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        let artworkURL: URL?
        if let rawThumb = (dict["thumbnail_url"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !rawThumb.isEmpty,
           let parsedURL = URL(string: rawThumb),
           let scheme = parsedURL.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           let host = parsedURL.host,
           !host.isEmpty {
            artworkURL = parsedURL
        } else {
            artworkURL = nil
        }

        return YouTubeOEmbedMetadata(
            title: title,
            artist: artist,
            artworkURL: artworkURL
        )
    }

    private nonisolated static func stripWindowTitlePrefixes(_ value: String) -> String {
        var current = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = Self.windowTitlePrefixRegex else {
            return current
        }

        while !current.isEmpty {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            let updated = regex.stringByReplacingMatches(in: current, options: [], range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if updated == current {
                break
            }
            current = updated
        }
        return current
    }

    public nonisolated static func normalizedBridgeKey(for payload: YTMusicBridgePayload) -> String {
        if let rawURL = payload.tabURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawURL.isEmpty {
            if var components = URLComponents(string: rawURL),
               let scheme = components.scheme?.lowercased(),
               let host = components.host?.lowercased(),
               !scheme.isEmpty,
               !host.isEmpty {
                let videoID = components.queryItems?.first(where: { $0.name == "v" })?.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                components.scheme = scheme
                components.host = host
                components.fragment = nil
                if let videoID = videoID, !videoID.isEmpty {
                    components.queryItems = [URLQueryItem(name: "v", value: videoID)]
                } else {
                    components.queryItems = nil
                }
                if let normalized = components.string, !normalized.isEmpty {
                    return normalized
                }
                if let videoID = videoID, !videoID.isEmpty {
                    return "\(scheme)://\(host)\(components.path)?v=\(videoID)"
                }
                return "\(scheme)://\(host)\(components.path)"
            }
            return rawURL.lowercased()
        }

        if let rawTitle = payload.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTitle.isEmpty {
            return rawTitle.lowercased()
        }

        return "default"
    }

    public nonisolated static func selectWinningTrack(
        bridgeTracks: [MediaTrack],
        probedTrack: MediaTrack?,
        probedIsFromFrontmostBrowser: Bool
    ) -> (track: MediaTrack?, fromBridge: Bool) {
        // 1. Most recently updated playing track from companion extension bridge.
        if let playingBridge = bridgeTracks
            .filter(\.isPlaying)
            .max(by: { $0.updatedAt < $1.updatedAt }) {
            return (playingBridge, fromBridge: true)
        }

        // 2. Playing probed browser track immediately overrides paused bridge tracks.
        if let probed = probedTrack, probed.isPlaying {
            return (probed, fromBridge: false)
        }

        let pausedBridgeTracks = bridgeTracks.filter { !$0.isPlaying }

        // 3. Fresh title-only or metadata-only oEmbed track from the frontmost browser with a distinct song title
        //    (e.g. Chrome default with Apple Events JS off playing while Zen sits paused).
        if let probed = probedTrack,
           probedIsFromFrontmostBrowser,
           Self.isTitleOnlyTrack(probed) || Self.isMetadataOnlyFallbackTrack(probed) {
            let normalizedProbedTitle = probed.title
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if !normalizedProbedTitle.isEmpty {
                let matchesAnyPausedBridge = pausedBridgeTracks.contains { bridgeTrack in
                    bridgeTrack.title
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased() == normalizedProbedTitle
                }
                if !matchesAnyPausedBridge {
                    return (probed, fromBridge: false)
                }
            }
        }

        // 4. Most recently updated paused track from bridge (preserves rich metadata/artwork).
        if let pausedBridge = pausedBridgeTracks
            .max(by: { $0.updatedAt < $1.updatedAt }) {
            return (pausedBridge, fromBridge: true)
        }

        // 5. Any remaining probed track.
        if let probed = probedTrack {
            return (probed, fromBridge: false)
        }

        // 6. Nothing available.
        return (nil, fromBridge: false)
    }

    private nonisolated static func isTitleOnlyTrack(_ track: MediaTrack) -> Bool {
        track.artist.isEmpty
            && track.album.isEmpty
            && track.duration == 0
            && track.artworkURL == nil
            && track.artworkData == nil
    }

    private nonisolated static func isMetadataOnlyFallbackTrack(_ track: MediaTrack) -> Bool {
        track.duration == 0 && !track.isPlaying
    }

    // MARK: - Lifecycle

    public func startObserving() {
        guard !isObserving else { return }
        isObserving = true

        updateFallbackPollingTimer()
        initialRefreshTask?.cancel()
        initialRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Constants.initialProbeDelayNanoseconds)
            guard !Task.isCancelled, let self = self, self.isObserving else { return }
            self.checkBridgeTimeout()
            if !self.hasPlayingBridgeTrack {
                await self.refresh()
            }
        }
    }

    public func stopObserving() {
        resumeAllCommandWaiters(with: [])

        guard isObserving else { return }
        isObserving = false
        refreshGeneration &+= 1

        heartbeatWatchdogTask?.cancel()
        heartbeatWatchdogTask = nil
        initialRefreshTask?.cancel()
        initialRefreshTask = nil
        activeRefreshTask?.cancel()
        activeRefreshTask = nil
        postCommandRefreshTask?.cancel()
        postCommandRefreshTask = nil
        cachedTabTarget = nil
        fastPollTickCount = 0
        fallbackPollTask?.cancel()
        fallbackPollTask = nil
        currentPollInterval = nil
        cancelArtworkFetch()
    }

    public func setActiveDisplayMode(isMediaTabVisible: Bool) {
        guard self.isMediaTabVisible != isMediaTabVisible else { return }
        self.isMediaTabVisible = isMediaTabVisible
        if isMediaTabVisible {
            jsUnsupportedBundleIDs.removeAll()
        }
        updateFallbackPollingTimer()
        if isMediaTabVisible && !hasPlayingBridgeTrack {
            activeRefreshTask?.cancel()
            activeRefreshTask = Task { @MainActor [weak self] in
                guard let self = self, self.isObserving, !Task.isCancelled else { return }
                await self.refresh()
            }
        }
    }

    // MARK: - Probing

    public func refresh() async {
        guard isObserving, !isRefreshing else { return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        isRefreshing = true
        defer {
            isRefreshing = false
            updateFallbackPollingTimer()
        }

        checkBridgeTimeout()

        if hasPlayingBridgeTrack {
            reconcileActiveTrack()
            return
        }

        // Fast path: probe ONLY the cached (bundleID, windowIndex, tabIndex) on ticks 1–3;
        // always run a full multi-browser sweep every 4th tick so browser switches are caught promptly.
        if let target = cachedTabTarget, fastPollTickCount < 3, !hasPlayingBridgeTrack {
            fastPollTickCount += 1
            let targetBundleLower = target.bundleID.lowercased()
            if !shouldProbeAutomation(for: target.bundleID) {
                cachedTabTarget = nil
            } else if let runningApp = NSWorkspace.shared.runningApplications.first(where: {
                !$0.isTerminated && $0.bundleIdentifier?.lowercased() == targetBundleLower
            }) {
                let isTargetFrontmost = (runningApp.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier)
                if let fastTrack = await probeCachedTabFast(target) {
                    guard isObserving, generation == refreshGeneration else { return }
                    if hasPlayingBridgeTrack {
                        reconcileActiveTrack()
                        return
                    }
                    observedYTMusicBrowserBundleIDs.insert(targetBundleLower)
                    let matchesActiveTrack = (currentTrack?.source == .youtubeMusic) && (currentTrack?.title == fastTrack.title)
                    if fastTrack.isPlaying || matchesActiveTrack {
                        lastProbedTrack = fastTrack
                        lastProbedIsFrontmost = isTargetFrontmost
                        lastProbedBrowserName = target.appName
                        reconcileActiveTrack()
                        return
                    }
                } else {
                    guard isObserving, generation == refreshGeneration else { return }
                }
            } else {
                cachedTabTarget = nil
            }
            fastPollTickCount = 0
            if hasPlayingBridgeTrack {
                reconcileActiveTrack()
                return
            }
        } else {
            fastPollTickCount = 0
        }

        await refreshInstalledBrowsersIfNeeded()
        guard isObserving, generation == refreshGeneration else { return }
        if hasPlayingBridgeTrack {
            reconcileActiveTrack()
            return
        }

        var runningBrowsers = await discoverRunningBrowsers()
        guard isObserving, generation == refreshGeneration else { return }
        if hasPlayingBridgeTrack {
            reconcileActiveTrack()
            return
        }

        updateDetectedRunningBrowserNames(from: runningBrowsers)

        guard !runningBrowsers.isEmpty else {
            cachedTabTarget = nil
            fastPollTickCount = 0
            lastProbedTrack = nil
            lastProbedIsFrontmost = false
            lastProbedBrowserName = nil
            reconcileActiveTrack()
            return
        }

        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        // Prioritize frontmost running browser first, then previously active browser second.
        if let preferredName = activeBrowserName,
           let preferredIndex = runningBrowsers.firstIndex(where: { $0.appName == preferredName }),
           preferredIndex > 0 {
            let preferred = runningBrowsers.remove(at: preferredIndex)
            runningBrowsers.insert(preferred, at: 0)
        }
        if let frontmostPID = frontmostPID,
           let frontmostIndex = runningBrowsers.firstIndex(where: { $0.pid == frontmostPID }),
           frontmostIndex > 0 {
            let frontmost = runningBrowsers.remove(at: frontmostIndex)
            runningBrowsers.insert(frontmost, at: 0)
        }

        // Capture window titles lazily only when a non-scriptable browser is checked or JS probing misses.
        let allBrowserPIDs = runningBrowsers.map(\.pid)
        var lazyWindowTitlesByPID: [pid_t: [String]]? = nil
        func ensureWindowTitles() async -> [pid_t: [String]] {
            if let existing = lazyWindowTitlesByPID {
                return existing
            }
            let captured = await Task.detached(priority: .utility) {
                Self.captureYouTubeMusicWindowTitles(browserPIDs: allBrowserPIDs)
            }.value
            lazyWindowTitlesByPID = captured
            return captured
        }

        var playingRichMatch: (browserName: String, track: MediaTrack, isFrontmost: Bool, target: CachedTabTarget?)?
        var frontmostPausedRichMatch: (browserName: String, track: MediaTrack, target: CachedTabTarget?)?
        var fallbackPausedRichMatch: (browserName: String, track: MediaTrack, isFrontmost: Bool, target: CachedTabTarget?)?
        var frontmostTitleOnlyMatch: (browserName: String, track: MediaTrack, target: CachedTabTarget?)?
        var fallbackTitleOnlyMatch: (browserName: String, track: MediaTrack, target: CachedTabTarget?)?

        for browser in runningBrowsers {
            let isFrontmost = (frontmostPID != nil && browser.pid == frontmostPID)
            let probed: (track: MediaTrack, target: CachedTabTarget?)?
            switch browser.kind {
            case .chromium, .safari:
                if shouldProbeAutomation(for: browser.bundleID),
                   let combined = await queryBrowserCombined(browser) {
                    guard isObserving, generation == refreshGeneration else { return }
                    probed = combined
                } else {
                    guard isObserving, generation == refreshGeneration else { return }
                    let windowTitles = await ensureWindowTitles()
                    guard isObserving, generation == refreshGeneration else { return }
                    probed = queryBrowserTier3WindowTitle(browser, windowTitlesByPID: windowTitles)
                        .map { ($0, nil) }
                }
            case .other:
                let windowTitles = await ensureWindowTitles()
                guard isObserving, generation == refreshGeneration else { return }
                probed = queryBrowserTier3WindowTitle(browser, windowTitlesByPID: windowTitles)
                    .map { ($0, nil) }
            }

            if let probed = probed {
                observedYTMusicBrowserBundleIDs.insert(browser.bundleID.lowercased())
                if hasPlayingBridgeTrack {
                    reconcileActiveTrack()
                    return
                }
                let track = probed.track
                let isTitleOnly = Self.isTitleOnlyTrack(track)
                if !isTitleOnly {
                    if track.isPlaying {
                        playingRichMatch = (browser.appName, track, isFrontmost, probed.target)
                        break
                    }
                    if isFrontmost && frontmostPausedRichMatch == nil {
                        frontmostPausedRichMatch = (browser.appName, track, probed.target)
                    } else if fallbackPausedRichMatch == nil {
                        fallbackPausedRichMatch = (browser.appName, track, isFrontmost, probed.target)
                    }
                } else {
                    if isFrontmost && frontmostTitleOnlyMatch == nil {
                        frontmostTitleOnlyMatch = (browser.appName, track, probed.target)
                    } else if fallbackTitleOnlyMatch == nil {
                        fallbackTitleOnlyMatch = (browser.appName, track, probed.target)
                    }
                }
            }
            if hasPlayingBridgeTrack {
                reconcileActiveTrack()
                return
            }
        }

        if let playing = playingRichMatch {
            cachedTabTarget = playing.target
            lastProbedTrack = playing.track
            lastProbedIsFrontmost = playing.isFrontmost
            lastProbedBrowserName = playing.browserName
            reconcileActiveTrack()
            return
        }

        // macOS 12–15.3 strictly in-process MediaRemote fallback (returns nil immediately on macOS 15.4+).
        // Only consider browsers where a music.youtube.com tab/window has actually been observed
        // so unrelated Netflix/Twitch/regular YouTube playback cannot hijack the notch.
        let allowedBrowserIDs = Set(runningBrowsers.map { $0.bundleID.lowercased() })
            .intersection(observedYTMusicBrowserBundleIDs)
        let mediaRemoteMatch: (browserName: String?, track: MediaTrack, isFrontmost: Bool)?
        if !allowedBrowserIDs.isEmpty,
           let mrSnapshot = await MediaRemoteBridge.fetchNowPlaying(allowedBrowserBundleIDs: allowedBrowserIDs) {
            guard isObserving, generation == refreshGeneration else { return }
            let matchedBrowser = runningBrowsers.first(where: {
                $0.bundleID.lowercased() == mrSnapshot.bundleID
            })
            let mrTrack = MediaTrack(
                title: mrSnapshot.title,
                artist: mrSnapshot.artist,
                album: mrSnapshot.album,
                artworkData: mrSnapshot.artworkData,
                artworkURL: nil,
                duration: mrSnapshot.duration,
                position: mrSnapshot.position,
                isPlaying: mrSnapshot.isPlaying,
                source: .youtubeMusic,
                updatedAt: Date()
            )
            let isFrontmost = matchedBrowser.map { frontmostPID != nil && $0.pid == frontmostPID } ?? false
            mediaRemoteMatch = (matchedBrowser?.appName, mrTrack, isFrontmost)
        } else {
            guard isObserving, generation == refreshGeneration else { return }
            mediaRemoteMatch = nil
        }

        if hasPlayingBridgeTrack {
            reconcileActiveTrack()
            return
        }

        if let mr = mediaRemoteMatch, mr.track.isPlaying {
            cachedTabTarget = nil
            lastProbedTrack = mr.track
            lastProbedIsFrontmost = mr.isFrontmost
            lastProbedBrowserName = mr.browserName
            reconcileActiveTrack()
            return
        }

        if let frontmostPaused = frontmostPausedRichMatch {
            cachedTabTarget = frontmostPaused.target
            lastProbedTrack = frontmostPaused.track
            lastProbedIsFrontmost = true
            lastProbedBrowserName = frontmostPaused.browserName
            reconcileActiveTrack()
            return
        }

        if let frontmostTitle = frontmostTitleOnlyMatch {
            let normalizedFrontmostTitle = frontmostTitle.track.title
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let matchingPausedRich = [
                fallbackPausedRichMatch.map { ($0.browserName, $0.track, $0.isFrontmost, $0.target) },
                mediaRemoteMatch.map { ($0.browserName ?? "", $0.track, $0.isFrontmost, Optional<CachedTabTarget>.none) }
            ]
                .compactMap { $0 }
                .first { candidate in
                    candidate.1.title
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased() == normalizedFrontmostTitle
                }
            if let rich = matchingPausedRich {
                cachedTabTarget = rich.3
                lastProbedTrack = rich.1
                lastProbedIsFrontmost = rich.2
                lastProbedBrowserName = rich.0.isEmpty ? nil : rich.0
            } else {
                cachedTabTarget = frontmostTitle.target
                lastProbedTrack = frontmostTitle.track
                lastProbedIsFrontmost = true
                lastProbedBrowserName = frontmostTitle.browserName
            }
            reconcileActiveTrack()
            return
        }

        if let pausedRich = fallbackPausedRichMatch {
            cachedTabTarget = pausedRich.target
            lastProbedTrack = pausedRich.track
            lastProbedIsFrontmost = pausedRich.isFrontmost
            lastProbedBrowserName = pausedRich.browserName
            reconcileActiveTrack()
            return
        }

        if let mr = mediaRemoteMatch {
            cachedTabTarget = nil
            lastProbedTrack = mr.track
            lastProbedIsFrontmost = mr.isFrontmost
            lastProbedBrowserName = mr.browserName
            reconcileActiveTrack()
            return
        }

        if let fallback = fallbackTitleOnlyMatch {
            cachedTabTarget = fallback.target
            lastProbedTrack = fallback.track
            lastProbedIsFrontmost = false
            lastProbedBrowserName = fallback.browserName
            reconcileActiveTrack()
            return
        }

        // No active music.youtube.com tab or window detected via fallback.
        cachedTabTarget = nil
        fastPollTickCount = 0
        lastProbedTrack = nil
        lastProbedIsFrontmost = false
        lastProbedBrowserName = nil
        reconcileActiveTrack()
    }

    // MARK: - Transport Commands

    public func send(_ command: MediaCommand) async {
        postCommandRefreshTask?.cancel()
        postCommandRefreshTask = nil

        checkBridgeTimeout()

        if isBridgeConnected && activeTrackFromBridge {
            enqueueBridgeCommand(command)
            return
        }

        let preferredName = lastProbedBrowserName ?? activeBrowserName
        let previousIsPlaying = currentTrack?.isPlaying

        // Fast path: try the cached YouTube Music tab directly without browser discovery scans.
        if let target = cachedTabTarget,
           (target.kind == .chromium || target.kind == .safari),
           shouldProbeAutomation(for: target.bundleID),
           shouldTryJS(for: target.bundleID) {
            let targetBundleLower = target.bundleID.lowercased()
            if let runningApp = NSWorkspace.shared.runningApplications.first(where: {
                !$0.isTerminated && $0.bundleIdentifier?.lowercased() == targetBundleLower
            }) {
                let cachedBrowser = RunningBrowser(
                    appName: target.appName,
                    bundleID: target.bundleID,
                    pid: runningApp.processIdentifier,
                    kind: target.kind,
                    bundleURL: runningApp.bundleURL
                )
                let (executed, updatedTrack) = await executeBrowserJavaScript(
                    command,
                    in: cachedBrowser,
                    cachedTarget: target
                )
                if executed {
                    activeBrowserName = cachedBrowser.appName
                    lastProbedBrowserName = cachedBrowser.appName
                    handlePostCommandSync(
                        command: command,
                        updatedTrack: updatedTrack,
                        previousIsPlaying: previousIsPlaying,
                        browserAppName: cachedBrowser.appName,
                        bundleID: cachedBrowser.bundleID
                    )
                    return
                }
            } else {
                cachedTabTarget = nil
            }
        }

        await refreshInstalledBrowsersIfNeeded()
        var runningBrowsers = await discoverRunningBrowsers()
        updateDetectedRunningBrowserNames(from: runningBrowsers)

        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        // Prioritize the frontmost browser if no specific probed browser is active,
        // otherwise prioritize the active probed browser first.
        if let frontmostPID = frontmostPID,
           let frontmostIndex = runningBrowsers.firstIndex(where: { $0.pid == frontmostPID }),
           frontmostIndex > 0 {
            let frontmost = runningBrowsers.remove(at: frontmostIndex)
            runningBrowsers.insert(frontmost, at: 0)
        }
        if let preferredName = preferredName,
           let preferredIndex = runningBrowsers.firstIndex(where: { $0.appName == preferredName }),
           preferredIndex > 0 {
            let preferred = runningBrowsers.remove(at: preferredIndex)
            runningBrowsers.insert(preferred, at: 0)
        }

        // Skip browsers known to have Automation denied or JS from Apple Events disabled
        // so we never waste time spawning osascript before reaching Safari or HID media keys.
        for browser in runningBrowsers
            where (browser.kind == .chromium || browser.kind == .safari)
            && shouldProbeAutomation(for: browser.bundleID)
            && shouldTryJS(for: browser.bundleID) {
            let (executed, updatedTrack) = await executeBrowserJavaScript(
                command,
                in: browser,
                cachedTarget: cachedTabTarget
            )
            if executed {
                activeBrowserName = browser.appName
                lastProbedBrowserName = browser.appName
                handlePostCommandSync(
                    command: command,
                    updatedTrack: updatedTrack,
                    previousIsPlaying: previousIsPlaying,
                    browserAppName: browser.appName,
                    bundleID: browser.bundleID
                )
                return
            }
        }

        // Fallback: send standard macOS media key HID event for non-JS browsers or when JS from Apple Events is off.
        if (preferredName != nil || lastProbedTrack != nil), let keyCode = Self.mediaKeyCode(for: command) {
            Self.postMediaKey(keyCode)
            schedulePostCommandRefresh(for: command)
        }
    }

    @discardableResult
    public func ingestBridgePayload(_ payload: YTMusicBridgePayload) -> [String] {
        let now = Date()
        pruneExpiredBridgeEntries(now: now)
        if lastBridgeHeartbeat != now {
            lastBridgeHeartbeat = now
        }

        let key = Self.normalizedBridgeKey(for: payload)
        let title = payload.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if title.isEmpty {
            bridgeEntries.removeValue(forKey: key)
        } else {
            let artist = payload.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let album = payload.album?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let duration = max(0, (payload.duration ?? 0).isFinite ? (payload.duration ?? 0) : 0)
            let rawPos = max(0, (payload.position ?? 0).isFinite ? (payload.position ?? 0) : 0)
            let position = duration > 0 ? min(rawPos, duration) : rawPos
            let isPlaying = payload.isPlaying ?? false

            let artworkURL = payload.artworkURL
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : URL(string: $0) }

            let reusedArtworkData: Data?
            if let artworkURL = artworkURL {
                if let existingEntry = bridgeEntries[key],
                   existingEntry.track.artworkURL == artworkURL,
                   let existing = existingEntry.track.artworkData {
                    reusedArtworkData = existing
                } else if currentTrack?.artworkURL == artworkURL,
                          let existing = currentTrack?.artworkData {
                    reusedArtworkData = existing
                } else {
                    reusedArtworkData = nil
                }
            } else {
                reusedArtworkData = nil
            }

            let track = MediaTrack(
                title: title,
                artist: artist,
                album: album,
                artworkData: reusedArtworkData,
                artworkURL: artworkURL,
                duration: duration,
                position: position,
                isPlaying: isPlaying,
                source: .youtubeMusic,
                updatedAt: now
            )

            bridgeEntries[key] = BridgeEntry(key: key, track: track, updatedAt: now)
        }

        isBridgeConnected = !bridgeEntries.isEmpty
        if isBridgeConnected {
            scheduleHeartbeatWatchdog()
        } else {
            heartbeatWatchdogTask?.cancel()
            heartbeatWatchdogTask = nil
        }

        reconcileActiveTrack()

        let drained = pendingCommands
        pendingCommands.removeAll()
        return drained
    }

    private func pruneExpiredBridgeEntries(now: Date = Date()) {
        guard !bridgeEntries.isEmpty else {
            isBridgeConnected = false
            return
        }
        bridgeEntries = bridgeEntries.filter { _, entry in
            now.timeIntervalSince(entry.updatedAt) <= Self.bridgeTimeoutSeconds
        }
        isBridgeConnected = !bridgeEntries.isEmpty
        if !isBridgeConnected {
            pendingCommands.removeAll()
            resumeAllCommandWaiters(with: [])
        }
    }

    private func reconcileActiveTrack() {
        pruneExpiredBridgeEntries()

        let bridgeTracks = bridgeEntries.values.map(\.track)
        let winner: MediaTrack?
        let fromBridge: Bool

        if hasPlayingBridgeTrack {
            stickyProbedTitleKey = nil
            (winner, fromBridge) = Self.selectWinningTrack(
                bridgeTracks: bridgeTracks,
                probedTrack: lastProbedTrack,
                probedIsFromFrontmostBrowser: lastProbedIsFrontmost
            )
        } else if let probed = lastProbedTrack {
            let normalizedProbed = probed.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let effectiveFrontmost = lastProbedIsFrontmost
                || (!normalizedProbed.isEmpty && stickyProbedTitleKey == normalizedProbed)
            (winner, fromBridge) = Self.selectWinningTrack(
                bridgeTracks: bridgeTracks,
                probedTrack: lastProbedTrack,
                probedIsFromFrontmostBrowser: effectiveFrontmost
            )
            if !fromBridge,
               winner != nil,
               (Self.isTitleOnlyTrack(probed) || Self.isMetadataOnlyFallbackTrack(probed)),
               lastProbedIsFrontmost {
                stickyProbedTitleKey = normalizedProbed
            }
        } else {
            stickyProbedTitleKey = nil
            (winner, fromBridge) = Self.selectWinningTrack(
                bridgeTracks: bridgeTracks,
                probedTrack: nil,
                probedIsFromFrontmostBrowser: false
            )
        }

        activeTrackFromBridge = fromBridge
        if !fromBridge {
            activeBrowserName = lastProbedBrowserName
        }

        guard let winner = winner else {
            cancelArtworkFetch()
            isAvailable = isBridgeConnected
            if currentTrack != nil {
                currentTrack = nil
                onUpdate?(nil)
            }
            updateFallbackPollingTimer()
            return
        }

        let resolvedTrack: MediaTrack
        if let artworkURL = winner.artworkURL, winner.artworkData == nil {
            if currentTrack?.artworkURL == artworkURL,
               let existingArtwork = currentTrack?.artworkData {
                resolvedTrack = winner.updating(artworkData: existingArtwork)
            } else if let cachedArtwork = MediaArtworkCache.shared.cachedDataSync(for: artworkURL) {
                resolvedTrack = winner.updating(artworkData: cachedArtwork)
            } else {
                resolvedTrack = winner
            }
        } else {
            resolvedTrack = winner
        }

        isAvailable = true
        currentTrack = resolvedTrack
        onUpdate?(resolvedTrack)

        if let artworkURL = resolvedTrack.artworkURL, resolvedTrack.artworkData == nil {
            fetchArtworkAsync(for: artworkURL)
        }

        updateFallbackPollingTimer()
    }

    public nonisolated func handleBridgeUpdate(_ payload: YTMusicBridgePayload) async -> [String] {
        await MainActor.run {
            self.ingestBridgePayload(payload)
        }
    }

    public nonisolated func waitForBridgeCommands(timeoutSeconds: TimeInterval = 20.0) async -> [String] {
        await awaitBridgeCommands(timeoutSeconds: timeoutSeconds)
    }

    private func awaitBridgeCommands(timeoutSeconds: TimeInterval) async -> [String] {
        if !pendingCommands.isEmpty {
            let drained = pendingCommands
            pendingCommands.removeAll()
            return drained
        }
        if Task.isCancelled {
            return []
        }

        let waiterID = UUID()
        let clampedTimeout = max(0.1, min(timeoutSeconds, 60.0))

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<[String], Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: [])
                    return
                }
                if !pendingCommands.isEmpty {
                    let drained = pendingCommands
                    pendingCommands.removeAll()
                    continuation.resume(returning: drained)
                    return
                }

                commandWaiters[waiterID] = continuation
                commandWaiterOrder.append(waiterID)
                let timeoutTask = Task { @MainActor [weak self] in
                    let nanos = UInt64(clampedTimeout * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanos)
                    guard !Task.isCancelled, let self = self else { return }
                    self.resolveCommandWaiterIfMatching(id: waiterID, commands: [])
                }
                commandWaiterTimeoutTasks[waiterID] = timeoutTask
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolveCommandWaiterIfMatching(id: waiterID, commands: [])
            }
        }
    }

    private func resolveCommandWaiterIfMatching(id: UUID, commands: [String]) {
        guard let continuation = commandWaiters.removeValue(forKey: id) else { return }
        if let idx = commandWaiterOrder.firstIndex(of: id) {
            commandWaiterOrder.remove(at: idx)
        }
        commandWaiterTimeoutTasks.removeValue(forKey: id)?.cancel()
        continuation.resume(returning: commands)
    }

    private func deliverCommandsToNextWaiter(_ commands: [String]) -> Bool {
        while !commandWaiterOrder.isEmpty {
            let nextID = commandWaiterOrder.removeFirst()
            if let continuation = commandWaiters.removeValue(forKey: nextID) {
                commandWaiterTimeoutTasks.removeValue(forKey: nextID)?.cancel()
                continuation.resume(returning: commands)
                return true
            }
        }
        return false
    }

    private func resumeAllCommandWaiters(with commands: [String]) {
        for task in commandWaiterTimeoutTasks.values {
            task.cancel()
        }
        commandWaiterTimeoutTasks.removeAll()
        let continuations = commandWaiterOrder.compactMap { commandWaiters.removeValue(forKey: $0) }
        let remaining = Array(commandWaiters.values)
        commandWaiters.removeAll()
        commandWaiterOrder.removeAll()
        for continuation in continuations {
            continuation.resume(returning: commands)
        }
        for continuation in remaining {
            continuation.resume(returning: commands)
        }
    }

    private func enqueueBridgeCommand(_ command: MediaCommand) {
        let serialized: String
        switch command {
        case .playPause:
            serialized = "play_pause"
        case .play:
            serialized = "play"
        case .pause:
            serialized = "pause"
        case .next:
            serialized = "next"
        case .previous:
            serialized = "previous"
        case .seek(let seconds):
            serialized = "seek:\(MediaParsing.formatPOSIXSeconds(seconds))"
        }

        pendingCommands.append(serialized)
        if pendingCommands.count > Constants.maxPendingCommands {
            pendingCommands.removeFirst(pendingCommands.count - Constants.maxPendingCommands)
        }
        if !commandWaiters.isEmpty {
            let drained = pendingCommands
            pendingCommands.removeAll()
            if !deliverCommandsToNextWaiter(drained) {
                pendingCommands = drained
            }
        }
    }

    private func scheduleHeartbeatWatchdog() {
        heartbeatWatchdogTask?.cancel()
        heartbeatWatchdogTask = Task { @MainActor [weak self] in
            let nanos = UInt64(Self.bridgeTimeoutSeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self = self else { return }
            self.checkBridgeTimeout()
        }
    }

    private func checkBridgeTimeout() {
        let hadConnected = isBridgeConnected
        pruneExpiredBridgeEntries()
        guard hadConnected != isBridgeConnected else { return }

        if !hasAnyKnownOrCachedBrowserRunning() {
            cachedTabTarget = nil
            fastPollTickCount = 0
            lastProbedTrack = nil
            lastProbedIsFrontmost = false
            lastProbedBrowserName = nil
            activeBrowserName = nil
        }
        reconcileActiveTrack()
    }

    private func handlePostCommandSync(
        command: MediaCommand,
        updatedTrack: MediaTrack?,
        previousIsPlaying: Bool?,
        browserAppName: String,
        bundleID: String
    ) {
        if let updatedTrack = updatedTrack {
            let bundleLower = bundleID.lowercased()
            let frontmostLower = NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.lowercased()
            lastProbedTrack = updatedTrack
            lastProbedBrowserName = browserAppName
            lastProbedIsFrontmost = (frontmostLower == bundleLower)
            reconcileActiveTrack()

            // Async Polymer/video toggles may not flip video.paused synchronously inside the JS click handler.
            switch command {
            case .playPause, .play, .pause:
                if let previousIsPlaying = previousIsPlaying, updatedTrack.isPlaying == previousIsPlaying {
                    schedulePostCommandRefresh(for: command)
                }
            case .next, .previous, .seek:
                break
            }
            return
        }
        schedulePostCommandRefresh(for: command)
    }

    private func schedulePostCommandRefresh(for command: MediaCommand) {
        postCommandRefreshTask?.cancel()
        let previousTitle = currentTrack?.title

        postCommandRefreshTask = Task { @MainActor [weak self] in
            switch command {
            case .next, .previous:
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled, let self = self, self.isObserving else { return }
                await self.runTargetedPostCommandProbe()
                if self.currentTrack?.title == previousTitle {
                    try? await Task.sleep(nanoseconds: 470_000_000)
                    guard !Task.isCancelled, self.isObserving else { return }
                    await self.runTargetedPostCommandProbe()
                }
            case .playPause, .play, .pause, .seek:
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self = self, self.isObserving else { return }
                await self.runTargetedPostCommandProbe()
            }
            if !Task.isCancelled {
                self?.postCommandRefreshTask = nil
            }
        }
    }

    private func runTargetedPostCommandProbe() async {
        guard isObserving, !hasPlayingBridgeTrack else { return }
        let generation = refreshGeneration
        if let target = cachedTabTarget, shouldProbeAutomation(for: target.bundleID) {
            let targetBundleLower = target.bundleID.lowercased()
            if let runningApp = NSWorkspace.shared.runningApplications.first(where: {
                !$0.isTerminated && $0.bundleIdentifier?.lowercased() == targetBundleLower
            }) {
                let isTargetFrontmost = (runningApp.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier)
                if let track = await probeCachedTabFast(target, qualityOfService: .userInitiated) {
                    guard isObserving, generation == refreshGeneration else { return }
                    lastProbedTrack = track
                    lastProbedBrowserName = target.appName
                    lastProbedIsFrontmost = isTargetFrontmost
                    reconcileActiveTrack()
                    return
                }
                guard isObserving, generation == refreshGeneration else { return }
            } else {
                cachedTabTarget = nil
            }
        }
        await refresh()
    }

    private func desiredFallbackPollInterval() -> TimeInterval? {
        guard isObserving, !hasPlayingBridgeTrack else { return nil }
        if isBridgeConnected {
            return Constants.pollIntervalIdleCollapsedSeconds
        }
        if isMediaTabVisible {
            return Constants.pollIntervalVisibleSeconds
        }
        if currentTrack != nil || activeBrowserName != nil {
            return Constants.pollIntervalActiveCollapsedSeconds
        }
        return Constants.pollIntervalIdleCollapsedSeconds
    }

    private func updateFallbackPollingTimer() {
        guard let desiredInterval = desiredFallbackPollInterval() else {
            fallbackPollTask?.cancel()
            fallbackPollTask = nil
            currentPollInterval = nil
            return
        }

        if currentPollInterval == desiredInterval, fallbackPollTask != nil {
            return
        }

        fallbackPollTask?.cancel()
        currentPollInterval = desiredInterval
        let intervalNanos = UInt64(desiredInterval * 1_000_000_000)
        fallbackPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNanos)
                guard !Task.isCancelled, let self = self, self.isObserving else { break }
                self.checkBridgeTimeout()
                if !self.hasPlayingBridgeTrack {
                    await self.refresh()
                }
            }
        }
    }

    private func cancelArtworkFetch() {
        artworkTask?.cancel()
        artworkTask = nil
        inFlightArtworkURL = nil
    }

    private func fetchArtworkAsync(for url: URL) {
        if inFlightArtworkURL == url, artworkTask != nil {
            return
        }
        cancelArtworkFetch()
        inFlightArtworkURL = url

        artworkTask = Task { @MainActor [weak self] in
            defer {
                if self?.inFlightArtworkURL == url {
                    self?.inFlightArtworkURL = nil
                    self?.artworkTask = nil
                }
            }

            let data = await MediaArtworkCache.shared.fetchData(from: url)
            guard !Task.isCancelled,
                  let self = self,
                  let data = data else {
                return
            }

            // Persist fetched artwork onto matching bridge entries so heartbeats reuse it.
            for (key, entry) in self.bridgeEntries where entry.track.artworkURL == url && entry.track.artworkData == nil {
                let updatedTrack = entry.track.updating(artworkData: data)
                self.bridgeEntries[key] = BridgeEntry(key: key, track: updatedTrack, updatedAt: entry.updatedAt)
            }

            if let probed = self.lastProbedTrack, probed.artworkURL == url, probed.artworkData == nil {
                self.lastProbedTrack = probed.updating(artworkData: data)
            }

            guard let track = self.currentTrack, track.artworkURL == url else {
                return
            }

            let updated = track.updating(artworkData: data)
            self.currentTrack = updated
            self.onUpdate?(updated)
        }
    }

    // MARK: - Dynamic Browser Discovery

    private func refreshInstalledBrowsersIfNeeded() async {
        let now = Date()
        if let last = lastBrowserDiscoveryAt,
           now.timeIntervalSince(last) < Constants.browserDiscoveryIntervalSeconds {
            return
        }
        lastBrowserDiscoveryAt = now

        let knownIDs = Constants.allKnownBrowserBundleIDs
        let existingCache = sdefScanCache
        let discovered = await Task.detached(priority: .utility) { () -> BrowserDiscoveryResult in
            var ids = knownIDs
            var sdefEntries = existingCache
            if let httpsURL = URL(string: "https://") {
                let appURLs = NSWorkspace.shared.urlsForApplications(toOpen: httpsURL)
                for appURL in appURLs {
                    let bundle = Bundle(url: appURL)
                    guard let bundleID = bundle?.bundleIdentifier?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased(),
                          !bundleID.isEmpty else {
                        continue
                    }

                    if knownIDs.contains(bundleID) {
                        ids.insert(bundleID)
                        continue
                    }

                    let modDate = (try? appURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    if let cached = sdefEntries[appURL.path], cached.modDate == modDate {
                        if cached.isBrowser {
                            ids.insert(bundleID)
                        }
                        continue
                    }

                    // Strict browser-only check: only keep unknown apps whose .sdef
                    // declares both "tab" and "url" (excludes Slack, VS Code, Zoom, Teams, etc.).
                    guard let sdef = Self.readSdefContent(in: appURL) else {
                        sdefEntries[appURL.path] = SdefCacheEntry(modDate: modDate, isBrowser: false, kind: .other)
                        continue
                    }
                    let lowered = sdef.lowercased()
                    guard lowered.contains("tab"), lowered.contains("url") else {
                        sdefEntries[appURL.path] = SdefCacheEntry(modDate: modDate, isBrowser: false, kind: .other)
                        continue
                    }

                    ids.insert(bundleID)
                    let appName = (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                        ?? appURL.deletingPathExtension().lastPathComponent
                    let kind = Self.classifyBrowser(
                        bundleIdentifier: bundleID,
                        appName: appName,
                        sdefContent: sdef
                    )
                    sdefEntries[appURL.path] = SdefCacheEntry(modDate: modDate, isBrowser: true, kind: kind)
                }
            }
            return BrowserDiscoveryResult(bundleIDs: ids, sdefEntries: sdefEntries)
        }.value

        cachedInstalledBrowserBundleIDs = discovered.bundleIDs
        sdefScanCache = discovered.sdefEntries
    }

    private func hasAnyKnownOrCachedBrowserRunning() -> Bool {
        let selfBundleID = Bundle.main.bundleIdentifier?.lowercased()
        let allowedIDs = cachedInstalledBrowserBundleIDs
        return NSWorkspace.shared.runningApplications.contains { app in
            guard !app.isTerminated,
                  app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier?.lowercased(),
                  bundleID != selfBundleID else {
                return false
            }
            return allowedIDs.contains(bundleID)
        }
    }

    private func discoverRunningBrowsers() async -> [RunningBrowser] {
        let selfBundleID = Bundle.main.bundleIdentifier?.lowercased()
        let allowedIDs = cachedInstalledBrowserBundleIDs

        struct Candidate {
            let appName: String
            let bundleID: String
            let pid: pid_t
            let bundleURL: URL?
        }

        var candidates: [Candidate] = []
        var uncachedForSdef: [(path: String, bundleID: String, appName: String, bundleURL: URL)] = []

        for app in NSWorkspace.shared.runningApplications {
            guard !app.isTerminated,
                  app.activationPolicy == .regular,
                  let rawBundleID = app.bundleIdentifier,
                  !rawBundleID.isEmpty else {
                continue
            }

            let lowerBundleID = rawBundleID.lowercased()
            guard lowerBundleID != selfBundleID,
                  allowedIDs.contains(lowerBundleID) else {
                continue
            }

            let fallbackName = app.bundleURL?.deletingPathExtension().lastPathComponent ?? rawBundleID
            let appName = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (appName?.isEmpty == false ? appName : nil) ?? fallbackName
            let bundleURL = app.bundleURL

            let candidate = Candidate(
                appName: resolvedName,
                bundleID: rawBundleID,
                pid: app.processIdentifier,
                bundleURL: bundleURL
            )
            candidates.append(candidate)

            // Queue unknown browsers whose .sdef has not yet been inspected.
            let initialKind = Self.classifyBrowser(bundleIdentifier: rawBundleID, appName: resolvedName)
            if initialKind == .other,
               !Constants.knownOtherBrowserBundleIDs.contains(lowerBundleID),
               let url = bundleURL,
               sdefScanCache[url.path] == nil {
                uncachedForSdef.append((path: url.path, bundleID: rawBundleID, appName: resolvedName, bundleURL: url))
            }
        }

        if !uncachedForSdef.isEmpty {
            let inspected = await Task.detached(priority: .utility) { [uncachedForSdef] () -> [String: SdefCacheEntry] in
                var results: [String: SdefCacheEntry] = [:]
                for entry in uncachedForSdef {
                    let modDate = (try? entry.bundleURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    let sdefContent = Self.readSdefContent(in: entry.bundleURL)
                    let kind = Self.classifyBrowser(
                        bundleIdentifier: entry.bundleID,
                        appName: entry.appName,
                        sdefContent: sdefContent
                    )
                    let lowered = sdefContent?.lowercased() ?? ""
                    let isBrowser = lowered.contains("tab") && lowered.contains("url")
                    results[entry.path] = SdefCacheEntry(modDate: modDate, isBrowser: isBrowser, kind: kind)
                }
                return results
            }.value

            for (path, entry) in inspected {
                sdefScanCache[path] = entry
            }
        }

        let resolved: [RunningBrowser] = candidates.map { candidate in
            let lowerID = candidate.bundleID.lowercased()
            let knownKind = Self.classifyBrowser(bundleIdentifier: candidate.bundleID, appName: candidate.appName)
            let finalKind: DetectedBrowserKind
            if knownKind != .other || Constants.knownOtherBrowserBundleIDs.contains(lowerID) {
                finalKind = knownKind
            } else if let path = candidate.bundleURL?.path, let cached = sdefScanCache[path] {
                finalKind = cached.kind
            } else {
                finalKind = .other
            }

            return RunningBrowser(
                appName: candidate.appName,
                bundleID: candidate.bundleID,
                pid: candidate.pid,
                kind: finalKind,
                bundleURL: candidate.bundleURL
            )
        }
        let hasNonScriptable = resolved.contains { $0.kind == .other }
        if hasNonScriptableBrowserRunning != hasNonScriptable {
            hasNonScriptableBrowserRunning = hasNonScriptable
        }
        return resolved
    }

    func applyProbedTrackForTesting(
        _ track: MediaTrack?,
        isFromFrontmostBrowser: Bool,
        browserName: String? = nil
    ) {
        lastProbedTrack = track
        lastProbedIsFrontmost = isFromFrontmostBrowser
        lastProbedBrowserName = browserName
        reconcileActiveTrack()
    }

    private func setAutomationDenied(_ denied: Bool, for browser: RunningBrowser) {
        setAutomationDenied(denied, bundleID: browser.bundleID, appName: browser.appName)
    }

    private func shouldProbeAutomation(for bundleID: String) -> Bool {
        let key = bundleID.lowercased()
        guard let deniedAt = automationDeniedAtByBundleID[key] else { return true }
        return Date().timeIntervalSince(deniedAt) >= Constants.automationDeniedTTLSeconds
    }

    private func setAutomationDenied(_ denied: Bool, bundleID: String, appName: String) {
        let key = bundleID.lowercased()
        if denied {
            automationDeniedBrowsers[key] = appName
            automationDeniedAtByBundleID[key] = Date()
        } else {
            automationDeniedBrowsers.removeValue(forKey: key)
            automationDeniedAtByBundleID.removeValue(forKey: key)
        }
        syncBrowserDiagnosticNames()
    }

    private func setJSDisabled(_ disabled: Bool, for browser: RunningBrowser) {
        setJSDisabled(disabled, bundleID: browser.bundleID, appName: browser.appName)
    }

    private func setJSDisabled(_ disabled: Bool, bundleID: String, appName: String) {
        let key = bundleID.lowercased()
        if disabled {
            jsDisabledBrowsers[key] = appName
        } else {
            jsDisabledBrowsers.removeValue(forKey: key)
        }
        syncBrowserDiagnosticNames()
    }

    private func syncBrowserDiagnosticNames() {
        func uniqueSortedNames(from map: [String: String]) -> [String] {
            var seen = Set<String>()
            var result: [String] = []
            for name in map.values.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
                let normalized = name.lowercased()
                if seen.insert(normalized).inserted {
                    result.append(name)
                }
            }
            return result
        }

        let deniedNames = uniqueSortedNames(from: automationDeniedBrowsers)
        if automationDeniedBrowserNames != deniedNames {
            automationDeniedBrowserNames = deniedNames
        }

        let disabledNames = uniqueSortedNames(from: jsDisabledBrowsers)
        if jsDisabledBrowserNames != disabledNames {
            jsDisabledBrowserNames = disabledNames
        }
    }

    private func updateDetectedRunningBrowserNames(from browsers: [RunningBrowser]) {
        var seen = Set<String>()
        var names: [String] = []
        let runningBundleIDs = Set(browsers.map { $0.bundleID.lowercased() })
        for browser in browsers {
            let key = browser.appName.lowercased()
            if seen.insert(key).inserted {
                names.append(browser.appName)
            }
        }
        if detectedRunningBrowserNames != names {
            detectedRunningBrowserNames = names
        }

        automationDeniedBrowsers = automationDeniedBrowsers.filter { runningBundleIDs.contains($0.key) }
        automationDeniedAtByBundleID = automationDeniedAtByBundleID.filter { runningBundleIDs.contains($0.key) }
        jsDisabledBrowsers = jsDisabledBrowsers.filter { runningBundleIDs.contains($0.key) }
        jsUnsupportedBundleIDs = jsUnsupportedBundleIDs.filter { runningBundleIDs.contains($0.key) }
        observedYTMusicBrowserBundleIDs = observedYTMusicBrowserBundleIDs.filter { runningBundleIDs.contains($0) }
        syncBrowserDiagnosticNames()
    }

    private nonisolated static func readSdefContent(in bundleURL: URL) -> String? {
        let resourcesURL = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: resourcesURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var chunks: [String] = []
        for entry in entries where entry.pathExtension.lowercased() == "sdef" {
            let values = try? entry.resourceValues(forKeys: [.fileSizeKey])
            if let size = values?.fileSize, size > Constants.maxSdefBytesPerFile {
                continue
            }
            if let content = try? String(contentsOf: entry, encoding: .utf8), !content.isEmpty {
                chunks.append(content)
            }
        }

        guard !chunks.isEmpty else { return nil }
        return chunks.joined(separator: "\n")
    }

    // MARK: - Combined Browser Probing & Window Title Fallback

    private func shouldTryJS(for bundleID: String) -> Bool {
        let key = bundleID.lowercased()
        guard let failedAt = jsUnsupportedBundleIDs[key] else { return true }
        if Date().timeIntervalSince(failedAt) >= Constants.jsUnsupportedTTLSeconds {
            jsUnsupportedBundleIDs.removeValue(forKey: key)
            return true
        }
        return false
    }

    private func probeCachedTabFast(
        _ target: CachedTabTarget,
        qualityOfService: QualityOfService = .utility
    ) async -> MediaTrack? {
        let escapedBundleID = Self.escapeForAppleScript(target.bundleID)
        let escapedJS = Self.escapeForAppleScript(Constants.jsProbeScript)
        let tryJS = shouldTryJS(for: target.bundleID)

        let titleProperty: String
        let jsExpression: String
        switch target.kind {
        case .chromium:
            titleProperty = "title"
            jsExpression = "execute t javascript \"\(escapedJS)\""
        case .safari:
            titleProperty = "name"
            jsExpression = "do JavaScript \"\(escapedJS)\" in t"
        case .other:
            cachedTabTarget = nil
            return nil
        }

        let actionBody: String
        if tryJS {
            actionBody = """
                        try
                            set res to \(jsExpression)
                            if res is not missing value and (res as string) is not "" then
                                return "JS" & sep & (res as string)
                            end if
                        on error errMsg number errNum
                            if errNum is -1743 then error errMsg number errNum
                            set fallbackTitle to ""
                            try
                                set fallbackTitle to (\(titleProperty) of t as string)
                            end try
                            return "TITLE" & sep & tabURL & sep & fallbackTitle
                        end try
                        set fallbackTitle to ""
                        try
                            set fallbackTitle to (\(titleProperty) of t as string)
                        end try
                        return "EMPTY" & sep & tabURL & sep & fallbackTitle
            """
        } else {
            actionBody = """
                        set fallbackTitle to ""
                        try
                            set fallbackTitle to (\(titleProperty) of t as string)
                        end try
                        return "TITLE" & sep & tabURL & sep & fallbackTitle
            """
        }

        let script = """
        set sep to character id 31
        tell application id "\(escapedBundleID)"
            if it is not running then return ""
            try
                if (count of windows) < \(target.windowIndex) then return ""
                if (count of tabs of window \(target.windowIndex)) < \(target.tabIndex) then return ""
                set t to tab \(target.tabIndex) of window \(target.windowIndex)
                set rawURL to URL of t
                if rawURL is missing value then return ""
                set tabURL to (rawURL as string)
                if tabURL does not contain "music.youtube.com" then return ""
        \(actionBody)
            on error errMsg number errNum
                if errNum is -1743 then error errMsg number errNum
                return ""
            end try
        end tell
        """

        let result = await AppleScriptRunner.runDetailed(
            script,
            timeoutSeconds: 1.5,
            qualityOfService: qualityOfService
        )
        if AppleScriptRunner.isAutomationDeniedError(stderr: result.stderr) {
            setAutomationDenied(true, bundleID: target.bundleID, appName: target.appName)
            cachedTabTarget = nil
            return nil
        }
        if result.exitStatus == 0 {
            setAutomationDenied(false, bundleID: target.bundleID, appName: target.appName)
        }
        guard result.exitStatus == 0,
              let output = result.output,
              !output.isEmpty else {
            cachedTabTarget = nil
            return nil
        }

        let sep = MediaParsing.fieldSeparator
        let fields = output.components(separatedBy: sep)
        guard let kind = fields.first, fields.count >= 2 else {
            cachedTabTarget = nil
            return nil
        }

        switch kind {
        case "JS":
            let remainder = fields.dropFirst(1).joined(separator: sep)
            if let track = parseJavaScriptTrackPayload(remainder) {
                jsUnsupportedBundleIDs.removeValue(forKey: target.bundleID.lowercased())
                setJSDisabled(false, bundleID: target.bundleID, appName: target.appName)
                return track
            }
            cachedTabTarget = nil
            return nil
        case "TITLE":
            if tryJS {
                jsUnsupportedBundleIDs[target.bundleID.lowercased()] = Date()
                setJSDisabled(true, bundleID: target.bundleID, appName: target.appName)
            }
            guard fields.count >= 3 else {
                cachedTabTarget = nil
                return nil
            }
            let tabURL = fields[1]
            let rawTitle = fields.dropFirst(2).joined(separator: sep)
            let parsedTitle = Self.parseWindowOrTabTitle(rawTitle)
            let videoID = Self.extractYouTubeVideoID(from: tabURL)
            if let track = await resolveFallbackTrack(
                parsedTitle: parsedTitle,
                videoID: videoID,
                audioPlayingHint: Self.detectTitleAudioPlayingHint(rawTitle)
            ) {
                return track
            }
            cachedTabTarget = nil
            return nil
        case "EMPTY":
            guard fields.count >= 3 else {
                cachedTabTarget = nil
                return nil
            }
            let tabURL = fields[1]
            let rawTitle = fields.dropFirst(2).joined(separator: sep)
            let parsedTitle = Self.parseWindowOrTabTitle(rawTitle)
            let videoID = Self.extractYouTubeVideoID(from: tabURL)
            if let track = await resolveFallbackTrack(
                parsedTitle: parsedTitle,
                videoID: videoID,
                audioPlayingHint: Self.detectTitleAudioPlayingHint(rawTitle)
            ) {
                return track
            }
            cachedTabTarget = nil
            return nil
        default:
            cachedTabTarget = nil
            return nil
        }
    }

    private func queryBrowserCombined(_ browser: RunningBrowser) async -> (track: MediaTrack, target: CachedTabTarget?)? {
        let escapedBundleID = Self.escapeForAppleScript(browser.bundleID)
        let escapedJS = Self.escapeForAppleScript(Constants.jsProbeScript)
        let tryJS = shouldTryJS(for: browser.bundleID)

        let titleProperty: String
        let jsExpression: String
        switch browser.kind {
        case .chromium:
            titleProperty = "title"
            jsExpression = "execute t javascript \"\(escapedJS)\""
        case .safari:
            titleProperty = "name"
            jsExpression = "do JavaScript \"\(escapedJS)\" in t"
        case .other:
            return nil
        }

        let matchBody: String
        if tryJS {
            matchBody = """
                                    try
                                        set res to \(jsExpression)
                                        if res is not missing value and (res as string) is not "" then
                                            set resStr to (res as string)
                                            if resStr starts with ("playing" & sep) then return "JS" & sep & wi & sep & ti & sep & tabURL & sep & resStr
                                            if tabResults is not "" then set tabResults to tabResults & recSep
                                            set tabResults to tabResults & "JS" & sep & wi & sep & ti & sep & tabURL & sep & resStr
                                        else
                                            if fallbackTitle is "" then
                                                try
                                                    set fallbackTitle to (\(titleProperty) of t as string)
                                                end try
                                            end if
                                            if tabResults is not "" then set tabResults to tabResults & recSep
                                            set tabResults to tabResults & "EMPTY" & sep & wi & sep & ti & sep & tabURL & sep & fallbackTitle
                                        end if
                                    on error
                                        if fallbackTitle is "" then
                                            try
                                                set fallbackTitle to (\(titleProperty) of t as string)
                                            end try
                                        end if
                                        if tabResults is not "" then set tabResults to tabResults & recSep
                                        set tabResults to tabResults & "TITLE" & sep & wi & sep & ti & sep & tabURL & sep & fallbackTitle
                                    end try
            """
        } else {
            matchBody = """
                                    if fallbackTitle is "" then
                                        try
                                            set fallbackTitle to (\(titleProperty) of t as string)
                                        end try
                                    end if
                                    if tabResults is not "" then set tabResults to tabResults & recSep
                                    set tabResults to tabResults & "TITLE" & sep & wi & sep & ti & sep & tabURL & sep & fallbackTitle
            """
        }

        let script = """
        set sep to character id 31
        set recSep to character id 30
        set tabResults to ""
        tell application id "\(escapedBundleID)"
            if it is not running then return ""
            set allURLs to {}
            try
                set allURLs to URL of every tab of every window
            on error errMsg number errNum
                if errNum is -1743 then error errMsg number errNum
                return ""
            end try
            repeat with wi from 1 to count of allURLs
                try
                    set winURLs to item wi of allURLs
                    repeat with ti from 1 to count of winURLs
                        try
                            set rawURL to item ti of winURLs
                            if rawURL is not missing value then
                                set tabURL to (rawURL as string)
                                if tabURL contains "music.youtube.com" then
                                    set fallbackTitle to ""
                                    set t to tab ti of window wi
        \(matchBody)
                                end if
                            end if
                        end try
                    end repeat
                end try
            end repeat
        end tell
        return tabResults
        """

        let result = await AppleScriptRunner.runDetailed(script, timeoutSeconds: 2.5)
        if AppleScriptRunner.isAutomationDeniedError(stderr: result.stderr) {
            setAutomationDenied(true, for: browser)
            return nil
        }
        if result.exitStatus == 0 {
            setAutomationDenied(false, for: browser)
        }
        guard result.exitStatus == 0,
              let output = result.output,
              !output.isEmpty else {
            return nil
        }

        let sep = MediaParsing.fieldSeparator
        let recSep = "\u{1E}"
        let records = output.components(separatedBy: recSep)

        var bestPausedJSTrack: (track: MediaTrack, isWatch: Bool, target: CachedTabTarget?)?
        var bestFallbackCandidate: FallbackCandidate?
        var sawJSResult = false
        var sawTitleError = false

        for record in records where !record.isEmpty {
            let fields = record.components(separatedBy: sep)
            guard fields.count >= 5 else { continue }

            let kind = fields[0]
            let wi = Int(fields[1]) ?? 0
            let ti = Int(fields[2]) ?? 0
            let tabURL = fields[3]
            let isWatch = tabURL.localizedCaseInsensitiveContains("/watch")
            let remainder = fields.dropFirst(4).joined(separator: sep)
            let target: CachedTabTarget? = (wi > 0 && ti > 0)
                ? CachedTabTarget(
                    bundleID: browser.bundleID,
                    appName: browser.appName,
                    kind: browser.kind,
                    windowIndex: wi,
                    tabIndex: ti
                )
                : nil

            switch kind {
            case "JS":
                sawJSResult = true
                if let track = parseJavaScriptTrackPayload(remainder) {
                    if track.isPlaying {
                        jsUnsupportedBundleIDs.removeValue(forKey: browser.bundleID.lowercased())
                        setJSDisabled(false, for: browser)
                        return (track, target)
                    }
                    if let existing = bestPausedJSTrack {
                        if isWatch && !existing.isWatch {
                            bestPausedJSTrack = (track, isWatch, target)
                        }
                    } else {
                        bestPausedJSTrack = (track, isWatch, target)
                    }
                }
            case "TITLE":
                sawTitleError = true
                let parsedTitle = Self.parseWindowOrTabTitle(remainder)
                let videoID = Self.extractYouTubeVideoID(from: tabURL)
                if parsedTitle != nil || videoID != nil {
                    let candidate = FallbackCandidate(
                        parsedTitle: parsedTitle,
                        videoID: videoID,
                        audioPlayingHint: Self.detectTitleAudioPlayingHint(remainder),
                        isWatch: isWatch,
                        target: target
                    )
                    if let existing = bestFallbackCandidate {
                        if Self.isBetterFallbackCandidate(candidate, than: existing) {
                            bestFallbackCandidate = candidate
                        }
                    } else {
                        bestFallbackCandidate = candidate
                    }
                }
            case "EMPTY":
                let parsedTitle = Self.parseWindowOrTabTitle(remainder)
                let videoID = Self.extractYouTubeVideoID(from: tabURL)
                if parsedTitle != nil || videoID != nil {
                    let candidate = FallbackCandidate(
                        parsedTitle: parsedTitle,
                        videoID: videoID,
                        audioPlayingHint: Self.detectTitleAudioPlayingHint(remainder),
                        isWatch: isWatch,
                        target: target
                    )
                    if let existing = bestFallbackCandidate {
                        if Self.isBetterFallbackCandidate(candidate, than: existing) {
                            bestFallbackCandidate = candidate
                        }
                    } else {
                        bestFallbackCandidate = candidate
                    }
                }
            default:
                continue
            }
        }

        if sawJSResult {
            jsUnsupportedBundleIDs.removeValue(forKey: browser.bundleID.lowercased())
            setJSDisabled(false, for: browser)
        } else if tryJS && sawTitleError {
            jsUnsupportedBundleIDs[browser.bundleID.lowercased()] = Date()
            setJSDisabled(true, for: browser)
        }

        if let paused = bestPausedJSTrack {
            return (paused.track, paused.target)
        }
        if let candidate = bestFallbackCandidate,
           let track = await resolveFallbackTrack(
               parsedTitle: candidate.parsedTitle,
               videoID: candidate.videoID,
               audioPlayingHint: candidate.audioPlayingHint
           ) {
            return (track, candidate.target)
        }
        return nil
    }

    private func parseJavaScriptTrackPayload(_ payload: String) -> MediaTrack? {
        let parts = payload.components(separatedBy: MediaParsing.fieldSeparator)
        guard parts.count >= 6 else { return nil }

        let title = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let isPlaying = parts[0].lowercased() == "playing"
        let artist = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let album = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = max(0, MediaParsing.parseDouble(parts[4]))
        let rawPos = max(0, MediaParsing.parseDouble(parts[5]))
        let position = duration > 0 ? min(rawPos, duration) : rawPos
        let artString = parts.count >= 7 ? parts[6].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let artURL = artString.isEmpty ? nil : URL(string: artString)

        let reusedArtworkData: Data?
        if let artURL = artURL,
           currentTrack?.artworkURL == artURL,
           let existing = currentTrack?.artworkData {
            reusedArtworkData = existing
        } else {
            reusedArtworkData = nil
        }

        return MediaTrack(
            title: title,
            artist: artist,
            album: album,
            artworkData: reusedArtworkData,
            artworkURL: artURL,
            duration: duration,
            position: position,
            isPlaying: isPlaying,
            source: .youtubeMusic,
            updatedAt: Date()
        )
    }

    private nonisolated static func captureYouTubeMusicWindowTitles(browserPIDs: [pid_t]) -> [pid_t: [String]] {
        var snapshot: [pid_t: [String]] = [:]

        if let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] {
            for info in windowList {
                guard let pidNumber = info[kCGWindowOwnerPID as String] as? NSNumber,
                      let rawName = info[kCGWindowName as String] as? String,
                      rawName.localizedCaseInsensitiveContains("youtube music") else {
                    continue
                }
                snapshot[pidNumber.int32Value, default: []].append(rawName)
            }
        }

        // Read-only AX window-title probe for ALL running browsers ONLY when already trusted.
        // Never call AXIsProcessTrustedWithOptions or prompt unasked.
        if !browserPIDs.isEmpty && AXIsProcessTrusted() {
            for pid in browserPIDs {
                let axTitles = captureAXWindowTitles(forPID: pid)
                if !axTitles.isEmpty {
                    snapshot[pid, default: []].append(contentsOf: axTitles)
                }
            }
        }

        return snapshot
    }

    private nonisolated static func captureAXWindowTitles(forPID pid: pid_t) -> [String] {
        guard AXIsProcessTrusted() else { return [] }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)

        var windowsRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            appElement,
            kAXWindowsAttribute as CFString,
            &windowsRef
        )
        guard status == .success, let windows = windowsRef as? [AXUIElement] else {
            return []
        }

        var matches: [String] = []
        for window in windows {
            var titleRef: CFTypeRef?
            let titleStatus = AXUIElementCopyAttributeValue(
                window,
                kAXTitleAttribute as CFString,
                &titleRef
            )
            guard titleStatus == .success,
                  let title = titleRef as? String,
                  title.localizedCaseInsensitiveContains("youtube music") else {
                continue
            }
            matches.append(title)
        }
        return matches
    }

    private func queryBrowserTier3WindowTitle(
        _ browser: RunningBrowser,
        windowTitlesByPID: [pid_t: [String]]
    ) -> MediaTrack? {
        guard let titles = windowTitlesByPID[browser.pid] else { return nil }
        var firstTrack: MediaTrack?
        for rawName in titles {
            if let songTitle = Self.parseWindowOrTabTitle(rawName) {
                let track = makeTitleOnlyTrack(
                    title: songTitle,
                    audioPlayingHint: Self.detectTitleAudioPlayingHint(rawName)
                )
                if track.isPlaying {
                    return track
                }
                if firstTrack == nil {
                    firstTrack = track
                }
            }
        }
        return firstTrack
    }

    private nonisolated static func isBetterFallbackCandidate(
        _ candidate: FallbackCandidate,
        than existing: FallbackCandidate
    ) -> Bool {
        if candidate.audioPlayingHint != existing.audioPlayingHint {
            return candidate.audioPlayingHint
        }
        if candidate.hasVideoOrWatch != existing.hasVideoOrWatch {
            return candidate.hasVideoOrWatch
        }
        if candidate.hasParsedTitle != existing.hasParsedTitle {
            return candidate.hasParsedTitle
        }
        return false
    }

    private func storeOEmbedEntry(_ entry: OEmbedCacheEntry, for videoID: String) {
        oEmbedCache[videoID] = entry
        if let existingIndex = oEmbedOrder.firstIndex(of: videoID) {
            oEmbedOrder.remove(at: existingIndex)
        }
        oEmbedOrder.append(videoID)
        while oEmbedOrder.count > Constants.maxOEmbedCacheEntries {
            let evicted = oEmbedOrder.removeFirst()
            oEmbedCache.removeValue(forKey: evicted)
        }
    }

    private func resolveOEmbedMetadata(for videoID: String) async -> YouTubeOEmbedMetadata? {
        if let cached = oEmbedCache[videoID] {
            switch cached {
            case .success(let metadata):
                return metadata
            case .failure(let failedAt):
                if Date().timeIntervalSince(failedAt) < Constants.oEmbedFailureTTLSeconds {
                    return nil
                }
            }
        }

        // Keep unit tests strictly offline and hermetic.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return nil
        }

        guard let url = URL(string: "https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v=\(videoID)&format=json") else {
            return nil
        }

        let request = URLRequest(
            url: url,
            cachePolicy: .returnCacheDataElseLoad,
            timeoutInterval: Constants.oEmbedTimeoutSeconds
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled else { return nil }
            if let httpResponse = response as? HTTPURLResponse,
               httpResponse.statusCode == 200,
               let metadata = Self.parseOEmbedResponse(data) {
                storeOEmbedEntry(.success(metadata), for: videoID)
                return metadata
            }
            storeOEmbedEntry(.failure(Date()), for: videoID)
            return nil
        } catch is CancellationError {
            return nil
        } catch let urlError as URLError where urlError.code == .cancelled {
            return nil
        } catch {
            storeOEmbedEntry(.failure(Date()), for: videoID)
            return nil
        }
    }

    private func resolveFallbackTrack(
        parsedTitle: String?,
        videoID: String?,
        audioPlayingHint: Bool
    ) async -> MediaTrack? {
        let oEmbed: YouTubeOEmbedMetadata?
        if let videoID = videoID {
            oEmbed = await resolveOEmbedMetadata(for: videoID)
        } else {
            oEmbed = nil
        }

        let title = (oEmbed?.title ?? parsedTitle ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let artist = oEmbed?.artist ?? ""
        let artworkURL = oEmbed?.artworkURL
        let reusedArtworkData: Data?
        if let artworkURL = artworkURL {
            if currentTrack?.artworkURL == artworkURL,
               let existing = currentTrack?.artworkData {
                reusedArtworkData = existing
            } else if lastProbedTrack?.artworkURL == artworkURL,
                      let existing = lastProbedTrack?.artworkData {
                reusedArtworkData = existing
            } else {
                reusedArtworkData = nil
            }
        } else {
            reusedArtworkData = nil
        }

        let isPlaying: Bool
        if audioPlayingHint {
            isPlaying = true
        } else if let existing = currentTrack, existing.source == .youtubeMusic, existing.title == title {
            isPlaying = existing.isPlaying
        } else {
            isPlaying = false
        }

        return MediaTrack(
            title: title,
            artist: artist,
            album: "",
            artworkData: reusedArtworkData,
            artworkURL: artworkURL,
            duration: 0,
            position: 0,
            isPlaying: isPlaying,
            source: .youtubeMusic,
            updatedAt: Date()
        )
    }

    private func makeTitleOnlyTrack(title: String, audioPlayingHint: Bool = false) -> MediaTrack {
        let isPlaying: Bool
        if audioPlayingHint {
            isPlaying = true
        } else if let existing = currentTrack, existing.source == .youtubeMusic, existing.title == title {
            isPlaying = existing.isPlaying
        } else {
            isPlaying = false
        }

        return MediaTrack(
            title: title,
            artist: "",
            album: "",
            artworkData: nil,
            artworkURL: nil,
            duration: 0,
            position: 0,
            isPlaying: isPlaying,
            source: .youtubeMusic,
            updatedAt: Date()
        )
    }

    private func executeBrowserJavaScript(
        _ command: MediaCommand,
        in browser: RunningBrowser,
        cachedTarget: CachedTabTarget?
    ) async -> (executed: Bool, updatedTrack: MediaTrack?) {
        let withStateProbe = Self.hasInlineStateProbe(for: command)
        let js = withStateProbe
            ? Self.javascriptCommandWithStateProbe(for: command)
            : Self.javascriptCommand(for: command)
        let escapedBundleID = Self.escapeForAppleScript(browser.bundleID)
        let escapedJS = Self.escapeForAppleScript(js)
        let jsAction: String
        switch browser.kind {
        case .chromium:
            jsAction = "execute t javascript \"\(escapedJS)\""
        case .safari:
            jsAction = "do JavaScript \"\(escapedJS)\" in t"
        case .other:
            return (false, nil)
        }

        let executeMatchBlock: String
        if withStateProbe {
            executeMatchBlock = """
            try
                set res to \(jsAction)
                if res is not missing value and (res as string) is not "" then
                    return "OK" & sep & (res as string)
                end if
                return "1"
            on error errMsg number errNum
                if errNum is -1743 then error errMsg number errNum
                return "JS_ERR" & sep & errMsg
            end try
            """
        } else {
            executeMatchBlock = """
            try
                \(jsAction)
                return "1"
            on error errMsg number errNum
                if errNum is -1743 then error errMsg number errNum
                return "JS_ERR" & sep & errMsg
            end try
            """
        }

        let cachedProbeBlock: String
        if let target = cachedTarget,
           target.bundleID.lowercased() == browser.bundleID.lowercased() {
            cachedProbeBlock = """
                set cachedMatched to false
                try
                    if (count of windows) >= \(target.windowIndex) then
                        if (count of tabs of window \(target.windowIndex)) >= \(target.tabIndex) then
                            set t to tab \(target.tabIndex) of window \(target.windowIndex)
                            set rawURL to URL of t
                            if rawURL is not missing value and (rawURL as string) contains "music.youtube.com" then
                                set cachedMatched to true
            \(executeMatchBlock)
                            end if
                        end if
                    end if
                on error errMsg number errNum
                    if errNum is -1743 then error errMsg number errNum
                end try
                if cachedMatched then return "0"
            """
        } else {
            cachedProbeBlock = ""
        }

        let script = """
        set sep to character id 31
        tell application id "\(escapedBundleID)"
            if it is not running then return "0"
        \(cachedProbeBlock)
            set allURLs to {}
            try
                set allURLs to URL of every tab of every window
            on error errMsg number errNum
                if errNum is -1743 then error errMsg number errNum
                return "0"
            end try
            repeat with wi from 1 to count of allURLs
                try
                    set winURLs to item wi of allURLs
                    repeat with ti from 1 to count of winURLs
                        try
                            set rawURL to item ti of winURLs
                            if rawURL is not missing value then
                                set tabURL to (rawURL as string)
                                if tabURL contains "music.youtube.com" then
                                    set t to tab ti of window wi
        \(executeMatchBlock)
                                end if
                            end if
                        end try
                    end repeat
                end try
            end repeat
        end tell
        return "0"
        """

        let result = await AppleScriptRunner.runDetailed(
            script,
            timeoutSeconds: 2.0,
            qualityOfService: .userInitiated
        )
        if AppleScriptRunner.isAutomationDeniedError(stderr: result.stderr) {
            setAutomationDenied(true, for: browser)
            return (false, nil)
        }
        if result.exitStatus == 0 {
            setAutomationDenied(false, for: browser)
        }
        guard result.exitStatus == 0, let output = result.output else {
            return (false, nil)
        }
        if output == "1" {
            return (true, nil)
        }
        let jsErrPrefix = "JS_ERR" + MediaParsing.fieldSeparator
        if output.hasPrefix(jsErrPrefix) {
            let errLower = output.dropFirst(jsErrPrefix.count).lowercased()
            if errLower.contains("javascript") || errLower.contains("turned off") || errLower.contains("apple events") {
                jsUnsupportedBundleIDs[browser.bundleID.lowercased()] = Date()
                setJSDisabled(true, for: browser)
            }
            return (false, nil)
        }
        let okPrefix = "OK" + MediaParsing.fieldSeparator
        if output.hasPrefix(okPrefix) {
            let remainder = String(output.dropFirst(okPrefix.count))
            return (true, parseJavaScriptTrackPayload(remainder))
        }
        return (false, nil)
    }

    // MARK: - Media Key HID Fallback

    private nonisolated static func mediaKeyCode(for command: MediaCommand) -> Int32? {
        switch command {
        case .playPause, .play, .pause:
            return Constants.nxKeyTypePlay
        case .next:
            return Constants.nxKeyTypeNext
        case .previous:
            return Constants.nxKeyTypePrevious
        case .seek:
            return nil
        }
    }

    private nonisolated static func postMediaKey(_ keyCode: Int32) {
        func sendEvent(down: Bool) {
            let state: Int32 = down ? 0x0A : 0x0B
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0x0A00 : 0x0B00)
            let data1 = Int((keyCode << 16) | (state << 8))
            guard let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ) else {
                return
            }
            event.cgEvent?.post(tap: .cghidEventTap)
        }

        sendEvent(down: true)
        sendEvent(down: false)
    }

    private nonisolated static func hasInlineStateProbe(for command: MediaCommand) -> Bool {
        switch command {
        case .playPause, .play, .pause, .seek:
            return true
        case .next, .previous:
            return false
        }
    }

    private nonisolated static func javascriptCommand(for command: MediaCommand) -> String {
        switch command {
        case .playPause:
            return "(function(){const b=document.querySelector('.play-pause-button');if(b){b.click();return;}const v=document.querySelector('video');if(v){v.paused?v.play():v.pause();}})();"
        case .play:
            return "(function(){const v=document.querySelector('video');if(v&&v.paused){v.play();return;}const b=document.querySelector('.play-pause-button');if(b&&v&&v.paused){b.click();}})();"
        case .pause:
            return "(function(){const v=document.querySelector('video');if(v&&!v.paused){v.pause();return;}const b=document.querySelector('.play-pause-button');if(b&&v&&!v.paused){b.click();}})();"
        case .next:
            return "(function(){const b=document.querySelector('.next-button');if(b)b.click();})();"
        case .previous:
            return "(function(){const b=document.querySelector('.previous-button');if(b)b.click();})();"
        case .seek(let seconds):
            let formatted = MediaParsing.formatPOSIXSeconds(seconds)
            return "(function(){const v=document.querySelector('video');if(v){v.currentTime=Math.max(0,Math.min(v.duration||\(formatted),\(formatted)));}})();"
        }
    }

    /// Returns a combined command + state-probe JS IIFE for transport commands whose state updates
    /// immediately (`.playPause`, `.play`, `.pause`, `.seek`), or the plain command JS for `.next`/`.previous`.
    public nonisolated static func javascriptCommandWithStateProbe(for command: MediaCommand) -> String {
        let actionJS: String
        switch command {
        case .playPause:
            actionJS = "const v0=document.querySelector('video');const b=document.querySelector('.play-pause-button');if(b){b.click();}else if(v0){v0.paused?v0.play():v0.pause();}"
        case .play:
            actionJS = "const v0=document.querySelector('video');if(v0&&v0.paused){v0.play();}else if(!v0){const b=document.querySelector('.play-pause-button');if(b)b.click();}"
        case .pause:
            actionJS = "const v0=document.querySelector('video');if(v0&&!v0.paused){v0.pause();}else if(!v0){const b=document.querySelector('.play-pause-button');if(b)b.click();}"
        case .seek(let seconds):
            let formatted = MediaParsing.formatPOSIXSeconds(seconds)
            actionJS = "const v0=document.querySelector('video');if(v0){v0.currentTime=Math.max(0,Math.min(v0.duration||\(formatted),\(formatted)));}"
        case .next, .previous:
            return javascriptCommand(for: command)
        }
        return "(function(){try{\(actionJS)\(Constants.jsProbeBody)}catch(e){return '';}})()"
    }

    nonisolated static func escapeForAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\0", with: "")
    }
}

// MARK: - In-Process MediaRemote Fallback (macOS 12.0 – 15.3)

private struct MediaRemoteSnapshot: Sendable {
    let bundleID: String
    let title: String
    let artist: String
    let album: String
    let artworkData: Data?
    let duration: TimeInterval
    let position: TimeInterval
    let isPlaying: Bool
}

private struct MediaRemoteRawInfo: Sendable {
    let title: String
    let artist: String
    let album: String
    let artworkData: Data?
    let duration: TimeInterval
    let elapsedTime: TimeInterval
    let playbackRate: Double?
    let timestamp: Date?
}

private final class OnceResumeBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    private var timeoutWorkItem: DispatchWorkItem?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func setTimeoutWorkItem(_ item: DispatchWorkItem) {
        lock.lock()
        if continuation == nil {
            lock.unlock()
            item.cancel()
            return
        }
        timeoutWorkItem = item
        lock.unlock()
    }

    func resume(_ value: T) {
        lock.lock()
        guard let cont = continuation else {
            lock.unlock()
            return
        }
        continuation = nil
        let workItem = timeoutWorkItem
        timeoutWorkItem = nil
        lock.unlock()

        workItem?.cancel()
        cont.resume(returning: value)
    }
}

private enum MediaRemoteBridge {
    private typealias ClientCallbackBlock = @convention(block) (AnyObject?) -> Void
    private typealias InfoCallbackBlock = @convention(block) (CFDictionary?) -> Void
    private typealias IsPlayingCallbackBlock = @convention(block) (UInt8) -> Void

    private typealias GetNowPlayingClientFn = @convention(c) (DispatchQueue, ClientCallbackBlock) -> Void
    private typealias ClientGetBundleIdentifierFn = @convention(c) (AnyObject) -> Unmanaged<CFString>?
    private typealias GetNowPlayingInfoFn = @convention(c) (DispatchQueue, InfoCallbackBlock) -> Void
    private typealias GetNowPlayingIsPlayingFn = @convention(c) (DispatchQueue, IsPlayingCallbackBlock) -> Void

    private struct Symbols: @unchecked Sendable {
        let getNowPlayingClient: GetNowPlayingClientFn
        let clientGetBundleIdentifier: ClientGetBundleIdentifierFn
        let getNowPlayingInfo: GetNowPlayingInfoFn
        let getNowPlayingIsPlaying: GetNowPlayingIsPlayingFn
    }

    private static let callbackQueue = DispatchQueue(
        label: "com.tibatibangoding.tibatibanotch.mediaremote",
        qos: .utility
    )

    private static let symbols: Symbols? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW) else {
            return nil
        }
        guard let getClientSym = dlsym(handle, "MRMediaRemoteGetNowPlayingClient"),
              let getBundleIDSym = dlsym(handle, "MRNowPlayingClientGetBundleIdentifier"),
              let getInfoSym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo"),
              let getIsPlayingSym = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") else {
            return nil
        }

        return Symbols(
            getNowPlayingClient: unsafeBitCast(getClientSym, to: GetNowPlayingClientFn.self),
            clientGetBundleIdentifier: unsafeBitCast(getBundleIDSym, to: ClientGetBundleIdentifierFn.self),
            getNowPlayingInfo: unsafeBitCast(getInfoSym, to: GetNowPlayingInfoFn.self),
            getNowPlayingIsPlaying: unsafeBitCast(getIsPlayingSym, to: GetNowPlayingIsPlayingFn.self)
        )
    }()

    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        fallback: T,
        operation: @escaping @Sendable (@escaping @Sendable (T) -> Void) -> Void
    ) async -> T {
        await withCheckedContinuation { continuation in
            let box = OnceResumeBox(continuation)
            let timeoutItem = DispatchWorkItem {
                box.resume(fallback)
            }
            box.setTimeoutWorkItem(timeoutItem)
            callbackQueue.asyncAfter(deadline: .now() + seconds, execute: timeoutItem)
            operation { value in
                box.resume(value)
            }
        }
    }

    static func fetchNowPlaying(allowedBrowserBundleIDs: Set<String>) async -> MediaRemoteSnapshot? {
        // macOS 15.4+ restricts direct MediaRemote access to Apple-signed binaries.
        if ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 0)
        ) {
            return nil
        }

        guard !allowedBrowserBundleIDs.isEmpty,
              let symbols = Self.symbols else {
            return nil
        }

        let rawBundleID = await withTimeout(seconds: 0.4, fallback: Optional<String>.none) { finish in
            let callback: ClientCallbackBlock = { client in
                var found: String? = nil
                if let client = client,
                   let unmanagedID = symbols.clientGetBundleIdentifier(client) {
                    found = (unmanagedID.takeUnretainedValue() as String)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                finish(found)
            }
            symbols.getNowPlayingClient(callbackQueue, callback)
        }

        guard let rawBundleID = rawBundleID, !rawBundleID.isEmpty else {
            return nil
        }

        let lowerBundleID = rawBundleID.lowercased()
        let appleMusicID = AppleMusicProvider.bundleIdentifier.lowercased()
        let spotifyID = SpotifyProvider.bundleIdentifier.lowercased()
        guard lowerBundleID != appleMusicID,
              lowerBundleID != spotifyID,
              allowedBrowserBundleIDs.contains(lowerBundleID) else {
            return nil
        }

        async let infoResult = withTimeout(seconds: 0.4, fallback: Optional<MediaRemoteRawInfo>.none) { finish in
            let callback: InfoCallbackBlock = { cfDict in
                guard let dict = cfDict as? [String: Any] else {
                    finish(nil)
                    return
                }
                let title = (dict["kMRMediaRemoteNowPlayingInfoTitle"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !title.isEmpty else {
                    finish(nil)
                    return
                }
                let artist = (dict["kMRMediaRemoteNowPlayingInfoArtist"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let album = (dict["kMRMediaRemoteNowPlayingInfoAlbum"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let artworkData = dict["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data
                let duration = max(0, (dict["kMRMediaRemoteNowPlayingInfoDuration"] as? NSNumber)?.doubleValue ?? 0)
                let elapsed = max(0, (dict["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? NSNumber)?.doubleValue ?? 0)
                let rate = (dict["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue
                let timestamp = dict["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date

                finish(
                    MediaRemoteRawInfo(
                        title: title,
                        artist: artist,
                        album: album,
                        artworkData: artworkData,
                        duration: duration.isFinite ? duration : 0,
                        elapsedTime: elapsed.isFinite ? elapsed : 0,
                        playbackRate: rate.flatMap { $0.isFinite ? $0 : nil },
                        timestamp: timestamp
                    )
                )
            }
            symbols.getNowPlayingInfo(callbackQueue, callback)
        }

        async let isPlayingResult = withTimeout(seconds: 0.4, fallback: Optional<Bool>.none) { finish in
            let callback: IsPlayingCallbackBlock = { playingFlag in
                finish(playingFlag != 0)
            }
            symbols.getNowPlayingIsPlaying(callbackQueue, callback)
        }

        guard let info = await infoResult else {
            return nil
        }
        let reportedPlaying = await isPlayingResult

        let isPlaying: Bool
        switch (reportedPlaying, info.playbackRate) {
        case let (reported?, rate?):
            isPlaying = reported && rate > 0
        case let (reported?, nil):
            isPlaying = reported
        case let (nil, rate?):
            isPlaying = rate > 0
        case (nil, nil):
            isPlaying = false
        }

        var position = info.elapsedTime
        if isPlaying, let timestamp = info.timestamp {
            let rate = max(0, info.playbackRate ?? 1.0)
            let delta = max(0, Date().timeIntervalSince(timestamp))
            position += delta * rate
        }
        if info.duration > 0 {
            position = min(position, info.duration)
        }

        return MediaRemoteSnapshot(
            bundleID: lowerBundleID,
            title: info.title,
            artist: info.artist,
            album: info.album,
            artworkData: info.artworkData,
            duration: info.duration,
            position: max(0, position),
            isPlaying: isPlaying
        )
    }
}
