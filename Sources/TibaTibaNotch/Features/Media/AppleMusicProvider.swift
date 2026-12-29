import AppKit
import Foundation

@MainActor
public final class AppleMusicProvider: MediaProvider {
    public nonisolated static let bundleIdentifier = "com.apple.Music"
    public nonisolated static let playerInfoNotification = Notification.Name("com.apple.Music.playerInfo")

    public let source: MediaSource = .appleMusic
    public private(set) var currentTrack: MediaTrack?
    public private(set) var isAvailable: Bool = false
    public var onUpdate: ((MediaTrack?) -> Void)?

    private nonisolated(unsafe) var distributedObserver: NSObjectProtocol?
    private nonisolated(unsafe) var launchObserver: NSObjectProtocol?
    private nonisolated(unsafe) var terminateObserver: NSObjectProtocol?
    private nonisolated(unsafe) var refreshTask: Task<Void, Never>?
    private nonisolated(unsafe) var delayedRefreshTask: Task<Void, Never>?
    private nonisolated(unsafe) var artworkTask: Task<Void, Never>?
    private var inFlightArtworkKey: String?
    private var refreshGeneration: UInt64 = 0
    private var cachedArtworkKey: String?
    private var cachedArtworkData: Data?
    private var isObserving = false

    public init() {}

    deinit {
        if let observer = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        if let observer = launchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let observer = terminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        refreshTask?.cancel()
        delayedRefreshTask?.cancel()
        artworkTask?.cancel()
    }

    public func startObserving() {
        guard !isObserving else { return }
        isObserving = true

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.playerInfoNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleRefresh()
            }
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        launchObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard bundleID == Self.bundleIdentifier else { return }
            Task { @MainActor [weak self] in
                self?.scheduleRefresh()
            }
        }

        terminateObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard bundleID == Self.bundleIdentifier else { return }
            Task { @MainActor [weak self] in
                self?.handleAppTerminated()
            }
        }

        scheduleRefresh()
    }

    public func stopObserving() {
        guard isObserving else { return }
        isObserving = false

        if let observer = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            distributedObserver = nil
        }
        if let observer = launchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            launchObserver = nil
        }
        if let observer = terminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            terminateObserver = nil
        }
        refreshTask?.cancel()
        refreshTask = nil
        delayedRefreshTask?.cancel()
        delayedRefreshTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        inFlightArtworkKey = nil
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            guard let self = self, self.isObserving, !Task.isCancelled else { return }
            await self.refresh()
        }
    }

    public func refresh() async {
        refreshGeneration &+= 1
        let generation = refreshGeneration

        guard isMusicAppRunning() else {
            handleAppTerminated()
            return
        }

        isAvailable = true

        let metadataScript = """
        set sep to ASCII character 31
        tell application "Music"
            if it is not running then return ""
            set pState to player state as string
            if pState is "stopped" then return "stopped"
            try
                set tName to name of current track as string
                set tArtist to artist of current track as string
                set tAlbum to album of current track as string
                set tDuration to duration of current track as string
                set tPos to player position as string
                return pState & sep & tName & sep & tArtist & sep & tAlbum & sep & tDuration & sep & tPos
            on error
                return "stopped"
            end try
        end tell
        """

        guard let output = await AppleScriptRunner.run(metadataScript, timeoutSeconds: 2.5),
              isObserving,
              !Task.isCancelled,
              generation == refreshGeneration else {
            return
        }

        if !isMusicAppRunning() {
            handleAppTerminated()
            return
        }

        if output == "stopped" {
            cancelArtworkFetch()
            cachedArtworkKey = nil
            cachedArtworkData = nil
            currentTrack = nil
            onUpdate?(nil)
            return
        }

        let parts = output.components(separatedBy: MediaParsing.fieldSeparator)
        guard parts.count >= 6 else { return }

        let stateString = parts[0].lowercased()
        let title = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            cancelArtworkFetch()
            currentTrack = nil
            onUpdate?(nil)
            return
        }

        let artist = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let album = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = max(0, MediaParsing.parseDouble(parts[4]))
        let rawPosition = max(0, MediaParsing.parseDouble(parts[5]))
        let position = duration > 0 ? min(rawPosition, duration) : rawPosition
        let isPlaying = stateString == "playing"

        let artworkKey = "\(title)|\(artist)|\(album)"
        let artworkData: Data? = (artworkKey == cachedArtworkKey) ? cachedArtworkData : nil

        let track = MediaTrack(
            title: title,
            artist: artist,
            album: album,
            artworkData: artworkData,
            artworkURL: nil,
            duration: duration,
            position: position,
            isPlaying: isPlaying,
            source: .appleMusic,
            updatedAt: Date()
        )

        currentTrack = track
        onUpdate?(track)

        if artworkData == nil {
            fetchArtworkAsync(forKey: artworkKey)
        }
    }

    public func send(_ command: MediaCommand) async {
        guard isMusicAppRunning() else {
            handleAppTerminated()
            return
        }

        let action: String
        switch command {
        case .playPause:
            action = "playpause"
        case .play:
            action = "play"
        case .pause:
            action = "pause"
        case .next:
            action = "next track"
        case .previous:
            action = "previous track"
        case .seek(let seconds):
            let formatted = MediaParsing.formatPOSIXSeconds(seconds)
            action = "set player position to \(formatted)"
        }

        let script = """
        tell application "Music"
            if it is running then \(action)
        end tell
        """

        _ = await AppleScriptRunner.run(script, timeoutSeconds: 2.0)
        guard isObserving else { return }
        scheduleDelayedRefresh()
    }

    private func fetchArtworkAsync(forKey key: String) {
        if inFlightArtworkKey == key, artworkTask != nil {
            return
        }
        cancelArtworkFetch()
        inFlightArtworkKey = key

        artworkTask = Task { @MainActor [weak self] in
            defer {
                if self?.inFlightArtworkKey == key {
                    self?.inFlightArtworkKey = nil
                    self?.artworkTask = nil
                }
            }

            let artworkScript = """
            tell application "Music"
                if it is not running then return ""
                try
                    if (count of artworks of current track) > 0 then
                        return raw data of artwork 1 of current track
                    end if
                on error
                    return ""
                end try
            end tell
            return ""
            """

            guard let rawOutput = await AppleScriptRunner.run(artworkScript, timeoutSeconds: 3.0),
                  !Task.isCancelled,
                  let self = self,
                  self.isObserving,
                  self.inFlightArtworkKey == key else {
                return
            }

            let decoded = await Task.detached(priority: .utility) {
                MediaParsing.decodeAppleScriptRawData(rawOutput)
            }.value

            guard !Task.isCancelled,
                  self.isObserving,
                  self.inFlightArtworkKey == key else {
                return
            }

            // Do not permanently cache nil artwork on transient failures so subsequent refreshes retry.
            guard let data = decoded else {
                return
            }

            self.cachedArtworkKey = key
            self.cachedArtworkData = data

            guard let track = self.currentTrack else { return }
            let currentKey = "\(track.title)|\(track.artist)|\(track.album)"
            guard currentKey == key else { return }

            let updated = track.updating(artworkData: data)
            self.currentTrack = updated
            self.onUpdate?(updated)
        }
    }

    private func cancelArtworkFetch() {
        artworkTask?.cancel()
        artworkTask = nil
        inFlightArtworkKey = nil
    }

    private func isMusicAppRunning() -> Bool {
        NSRunningApplication
            .runningApplications(withBundleIdentifier: Self.bundleIdentifier)
            .contains { !$0.isTerminated }
    }

    private func handleAppTerminated() {
        isAvailable = false
        cancelArtworkFetch()
        cachedArtworkKey = nil
        cachedArtworkData = nil
        if currentTrack != nil {
            currentTrack = nil
            onUpdate?(nil)
        }
    }

    private func scheduleDelayedRefresh() {
        delayedRefreshTask?.cancel()
        delayedRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, let self = self, self.isObserving else { return }
            await self.refresh()
        }
    }
}
