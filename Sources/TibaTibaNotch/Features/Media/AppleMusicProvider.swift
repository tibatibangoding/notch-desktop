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
    private var delayedRefreshTask: Task<Void, Never>?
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
        delayedRefreshTask?.cancel()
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
              !Task.isCancelled,
              generation == refreshGeneration else {
            return
        }

        if !isMusicAppRunning() {
            handleAppTerminated()
            return
        }

        if output == "stopped" {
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
        let artworkData: Data?
        if artworkKey == cachedArtworkKey {
            artworkData = cachedArtworkData
        } else {
            artworkData = await fetchArtworkData()
            guard !Task.isCancelled, generation == refreshGeneration else { return }
            cachedArtworkKey = artworkKey
            cachedArtworkData = artworkData
        }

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
    }

    public func send(_ command: MediaCommand) async {
        guard isMusicAppRunning() else {
            handleAppTerminated()
            return
        }

        let script: String
        switch command {
        case .playPause:
            script = #"tell application "Music" to playpause"#
        case .play:
            script = #"tell application "Music" to play"#
        case .pause:
            script = #"tell application "Music" to pause"#
        case .next:
            script = #"tell application "Music" to next track"#
        case .previous:
            script = #"tell application "Music" to previous track"#
        case .seek(let seconds):
            let formatted = MediaParsing.formatPOSIXSeconds(seconds)
            script = #"tell application "Music" to set player position to \#(formatted)"#
        }

        _ = await AppleScriptRunner.run(script, timeoutSeconds: 2.0)
        scheduleDelayedRefresh()
    }

    private func fetchArtworkData() async -> Data? {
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

        guard let rawOutput = await AppleScriptRunner.run(artworkScript, timeoutSeconds: 3.0) else {
            return nil
        }

        return MediaParsing.decodeAppleScriptRawData(rawOutput)
    }

    private func isMusicAppRunning() -> Bool {
        NSRunningApplication
            .runningApplications(withBundleIdentifier: Self.bundleIdentifier)
            .contains { !$0.isTerminated }
    }

    private func handleAppTerminated() {
        isAvailable = false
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
            guard !Task.isCancelled, let self = self else { return }
            await self.refresh()
        }
    }
}
