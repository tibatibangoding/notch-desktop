import AppKit
import Foundation

@MainActor
public final class SpotifyProvider: MediaProvider {
    public nonisolated static let bundleIdentifier = "com.spotify.client"
    public nonisolated static let playbackStateNotification = Notification.Name("com.spotify.client.PlaybackStateChanged")

    public let source: MediaSource = .spotify
    public private(set) var currentTrack: MediaTrack?
    public private(set) var isAvailable: Bool = false
    public var onUpdate: ((MediaTrack?) -> Void)?

    private nonisolated(unsafe) var distributedObserver: NSObjectProtocol?
    private nonisolated(unsafe) var launchObserver: NSObjectProtocol?
    private nonisolated(unsafe) var terminateObserver: NSObjectProtocol?
    private var delayedRefreshTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var refreshGeneration: UInt64 = 0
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
        delayedRefreshTask?.cancel()
        artworkTask?.cancel()
    }

    public func startObserving() {
        guard !isObserving else { return }
        isObserving = true

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.playbackStateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refresh()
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
                await self?.refresh()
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

        Task { @MainActor [weak self] in
            await self?.refresh()
        }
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
        delayedRefreshTask?.cancel()
        delayedRefreshTask = nil
        artworkTask?.cancel()
        artworkTask = nil
    }

    public func refresh() async {
        refreshGeneration &+= 1
        let generation = refreshGeneration

        guard isSpotifyRunning() else {
            handleAppTerminated()
            return
        }

        isAvailable = true

        let metadataScript = """
        set sep to ASCII character 31
        tell application "Spotify"
            if it is not running then return ""
            set pState to player state as string
            if pState is "stopped" then return "stopped"
            try
                set tName to name of current track as string
                set tArtist to artist of current track as string
                set tAlbum to album of current track as string
                set tDuration to duration of current track as string
                set tPos to player position as string
                set tArt to ""
                try
                    set tArt to artwork url of current track as string
                end try
                return pState & sep & tName & sep & tArtist & sep & tAlbum & sep & tDuration & sep & tPos & sep & tArt
            on error
                return "stopped"
            end try
        end tell
        """

        guard let output = await AppleScriptRunner.run(metadataScript, timeoutSeconds: 2.5),
              !Task.isCancelled,
              generation == refreshGeneration else {
            return
        }

        if !isSpotifyRunning() {
            handleAppTerminated()
            return
        }

        if output == "stopped" {
            artworkTask?.cancel()
            currentTrack = nil
            onUpdate?(nil)
            return
        }

        let parts = output.components(separatedBy: MediaParsing.fieldSeparator)
        guard parts.count >= 6 else { return }

        let stateString = parts[0].lowercased()
        let title = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            currentTrack = nil
            onUpdate?(nil)
            return
        }

        let artist = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let album = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
        // Spotify AppleScript reports duration in milliseconds.
        let durationMs = max(0, MediaParsing.parseDouble(parts[4]))
        let durationSeconds = durationMs / 1000.0
        let rawPosition = max(0, MediaParsing.parseDouble(parts[5]))
        let position = durationSeconds > 0 ? min(rawPosition, durationSeconds) : rawPosition
        let isPlaying = stateString == "playing"

        let artworkURLString = parts.count >= 7 ? parts[6].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let artworkURL = artworkURLString.isEmpty ? nil : URL(string: artworkURLString)

        var artworkData: Data?
        if let url = artworkURL {
            if currentTrack?.artworkURL == url, let existingData = currentTrack?.artworkData {
                artworkData = existingData
            } else {
                artworkData = await MediaArtworkCache.shared.cachedData(for: url)
            }
        }

        guard !Task.isCancelled, generation == refreshGeneration else { return }

        let track = MediaTrack(
            title: title,
            artist: artist,
            album: album,
            artworkData: artworkData,
            artworkURL: artworkURL,
            duration: durationSeconds,
            position: position,
            isPlaying: isPlaying,
            source: .spotify,
            updatedAt: Date()
        )

        currentTrack = track
        onUpdate?(track)

        if let url = artworkURL, artworkData == nil {
            fetchArtworkAsync(for: url)
        }
    }

    public func send(_ command: MediaCommand) async {
        guard isSpotifyRunning() else {
            handleAppTerminated()
            return
        }

        let script: String
        switch command {
        case .playPause:
            script = #"tell application "Spotify" to playpause"#
        case .play:
            script = #"tell application "Spotify" to play"#
        case .pause:
            script = #"tell application "Spotify" to pause"#
        case .next:
            script = #"tell application "Spotify" to next track"#
        case .previous:
            script = #"tell application "Spotify" to previous track"#
        case .seek(let seconds):
            let formatted = MediaParsing.formatPOSIXSeconds(seconds)
            script = #"tell application "Spotify" to set player position to \#(formatted)"#
        }

        _ = await AppleScriptRunner.run(script, timeoutSeconds: 2.0)
        scheduleDelayedRefresh()
    }

    private func fetchArtworkAsync(for url: URL) {
        artworkTask?.cancel()
        artworkTask = Task { @MainActor [weak self] in
            let data = await MediaArtworkCache.shared.fetchData(from: url)
            guard !Task.isCancelled,
                  let self = self,
                  let data = data,
                  let track = self.currentTrack,
                  track.artworkURL == url else {
                return
            }

            let updated = MediaTrack(
                title: track.title,
                artist: track.artist,
                album: track.album,
                artworkData: data,
                artworkURL: track.artworkURL,
                duration: track.duration,
                position: track.position,
                isPlaying: track.isPlaying,
                source: track.source,
                updatedAt: track.updatedAt
            )
            self.currentTrack = updated
            self.onUpdate?(updated)
        }
    }

    private func isSpotifyRunning() -> Bool {
        NSRunningApplication
            .runningApplications(withBundleIdentifier: Self.bundleIdentifier)
            .contains { !$0.isTerminated }
    }

    private func handleAppTerminated() {
        isAvailable = false
        artworkTask?.cancel()
        artworkTask = nil
        if currentTrack != nil {
            currentTrack = nil
            onUpdate?(nil)
        }
    }

    private func scheduleDelayedRefresh() {
        delayedRefreshTask?.cancel()
        delayedRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, let self = self else { return }
            await self.refresh()
        }
    }
}
