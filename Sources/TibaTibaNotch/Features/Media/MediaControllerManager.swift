import Combine
import Foundation

@MainActor
public final class MediaControllerManager: ObservableObject {
    @Published public private(set) var activeTrack: MediaTrack?
    @Published public private(set) var activeSource: MediaSource = .appleMusic
    @Published public private(set) var availableSources: [MediaSource] = []
    @Published public private(set) var tracksBySource: [MediaSource: MediaTrack] = [:]
    @Published public private(set) var displayPosition: TimeInterval = 0
    @Published public private(set) var isYTMusicBridgeConnected: Bool = false
    @Published public var userSelectedSource: MediaSource?

    public let appleMusic: AppleMusicProvider
    public let spotify: SpotifyProvider
    public let youtubeMusic: YouTubeMusicProvider

    private let appState: AppState
    private let settingsStore: SettingsStore
    private let providers: [MediaSource: any MediaProvider]

    private nonisolated(unsafe) var positionTimer: Timer?
    private nonisolated(unsafe) var settingsCancellable: AnyCancellable?
    private nonisolated(unsafe) var visibilityCancellable: AnyCancellable?
    private var isStarted = false
    private var isMediaTabVisible = false

    public init(
        appState: AppState,
        settingsStore: SettingsStore,
        appleMusic: AppleMusicProvider? = nil,
        spotify: SpotifyProvider? = nil,
        youtubeMusic: YouTubeMusicProvider? = nil,
        customProviders: [MediaSource: any MediaProvider]? = nil
    ) {
        self.appState = appState
        self.settingsStore = settingsStore

        let resolvedAppleMusic = appleMusic ?? AppleMusicProvider()
        let resolvedSpotify = spotify ?? SpotifyProvider()
        let resolvedYouTubeMusic = youtubeMusic ?? YouTubeMusicProvider()

        self.appleMusic = resolvedAppleMusic
        self.spotify = resolvedSpotify
        self.youtubeMusic = resolvedYouTubeMusic

        var map: [MediaSource: any MediaProvider] = [
            .appleMusic: resolvedAppleMusic,
            .spotify: resolvedSpotify,
            .youtubeMusic: resolvedYouTubeMusic
        ]
        if let customProviders = customProviders {
            for (source, provider) in customProviders {
                map[source] = provider
            }
        }
        self.providers = map
        self.activeSource = settingsStore.settings.mediaPriority.first ?? .appleMusic
    }

    deinit {
        positionTimer?.invalidate()
        settingsCancellable?.cancel()
        visibilityCancellable?.cancel()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        for (source, provider) in providers {
            provider.onUpdate = { [weak self] track in
                Task { @MainActor [weak self] in
                    self?.handleProviderUpdate(source: source, track: track)
                }
            }
            provider.startObserving()
        }

        settingsCancellable = settingsStore.$settings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.recomputeActiveSource()
            }

        isMediaTabVisible = appState.notchState.isExpanded && appState.selectedTab == .media
        youtubeMusic.setActiveDisplayMode(isMediaTabVisible: isMediaTabVisible)

        visibilityCancellable = Publishers.CombineLatest(
            appState.$notchState.removeDuplicates(),
            appState.$selectedTab.removeDuplicates()
        )
        .map { notchState, selectedTab in
            notchState.isExpanded && selectedTab == .media
        }
        .removeDuplicates()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] isVisible in
            self?.handleMediaTabVisibilityChanged(isVisible)
        }

        recomputeActiveSource()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        stopPositionTimer()
        settingsCancellable?.cancel()
        settingsCancellable = nil
        visibilityCancellable?.cancel()
        visibilityCancellable = nil
        isMediaTabVisible = false
        youtubeMusic.setActiveDisplayMode(isMediaTabVisible: false)

        for provider in providers.values {
            provider.onUpdate = nil
            provider.stopObserving()
        }
    }

    public func refreshAll() async {
        let tasks: [Task<Void, Never>] = providers.keys.map { source in
            Task { @MainActor [weak self] in
                guard let provider = self?.providers[source] else { return }
                await provider.refresh()
            }
        }
        await withTaskCancellationHandler {
            for task in tasks {
                await task.value
            }
        } onCancel: {
            for task in tasks {
                task.cancel()
            }
        }

        for (source, provider) in providers {
            tracksBySource[source] = provider.currentTrack
        }

        recomputeActiveSource()
    }

    public func selectSource(_ source: MediaSource) {
        userSelectedSource = source
        recomputeActiveSource()
    }

    public func send(_ command: MediaCommand) {
        let targetSource = activeSource
        guard let provider = providers[targetSource] else { return }

        applyOptimisticUpdate(command, for: targetSource)

        Task { @MainActor [weak self] in
            await provider.send(command)
            guard let self = self else { return }
            self.isYTMusicBridgeConnected = self.youtubeMusic.isBridgeConnected
        }
    }

    public func seek(to seconds: TimeInterval) {
        let clamped: TimeInterval
        if let duration = activeTrack?.duration, duration > 0 {
            clamped = max(0, min(seconds, duration))
        } else {
            clamped = max(0, seconds)
        }

        displayPosition = clamped
        send(.seek(clamped))
    }

    public func recomputeActiveSource() {
        let priority = normalizedPriority()

        isYTMusicBridgeConnected = youtubeMusic.isBridgeConnected

        availableSources = priority.filter { source in
            if let provider = providers[source], provider.isAvailable {
                return true
            }
            return tracksBySource[source] != nil
        }

        let resolvedSource: MediaSource
        if let selected = userSelectedSource, tracksBySource[selected] != nil {
            resolvedSource = selected
        } else if let firstPlaying = priority.first(where: { tracksBySource[$0]?.isPlaying == true }) {
            resolvedSource = firstPlaying
        } else if let firstWithTrack = priority.first(where: { tracksBySource[$0] != nil }) {
            resolvedSource = firstWithTrack
        } else {
            resolvedSource = priority.first ?? .appleMusic
        }

        activeSource = resolvedSource
        activeTrack = tracksBySource[resolvedSource]
        syncDisplayPositionFromActiveTrack()
        syncAppStateAndTimer()
    }

    private func handleProviderUpdate(source: MediaSource, track: MediaTrack?) {
        if let track = track {
            tracksBySource[source] = track
        } else {
            tracksBySource.removeValue(forKey: source)
        }
        recomputeActiveSource()
    }

    private func applyOptimisticUpdate(_ command: MediaCommand, for source: MediaSource) {
        guard let current = tracksBySource[source] else { return }

        let newIsPlaying: Bool
        let newPosition: TimeInterval

        switch command {
        case .playPause:
            newIsPlaying = !current.isPlaying
            newPosition = extrapolatedPosition(for: current)
        case .play:
            newIsPlaying = true
            newPosition = extrapolatedPosition(for: current)
        case .pause:
            newIsPlaying = false
            newPosition = extrapolatedPosition(for: current)
        case .seek(let seconds):
            newIsPlaying = current.isPlaying
            newPosition = current.duration > 0 ? max(0, min(seconds, current.duration)) : max(0, seconds)
        case .next, .previous:
            return
        }

        let updated = MediaTrack(
            title: current.title,
            artist: current.artist,
            album: current.album,
            artworkData: current.artworkData,
            artworkURL: current.artworkURL,
            duration: current.duration,
            position: newPosition,
            isPlaying: newIsPlaying,
            source: current.source,
            updatedAt: Date()
        )

        tracksBySource[source] = updated
        if activeSource == source {
            activeTrack = updated
            displayPosition = newPosition
            syncAppStateAndTimer()
        }
    }

    private func syncDisplayPositionFromActiveTrack() {
        guard let track = activeTrack else {
            displayPosition = 0
            return
        }
        displayPosition = extrapolatedPosition(for: track)
    }

    private func extrapolatedPosition(for track: MediaTrack) -> TimeInterval {
        let base = max(0, track.position)
        let raw = track.isPlaying
            ? base + max(0, Date().timeIntervalSince(track.updatedAt))
            : base
        if track.duration > 0 {
            return min(raw, track.duration)
        }
        return raw
    }

    private func handleMediaTabVisibilityChanged(_ isVisible: Bool) {
        let becameVisible = isVisible && !isMediaTabVisible
        isMediaTabVisible = isVisible
        youtubeMusic.setActiveDisplayMode(isMediaTabVisible: isVisible)

        if becameVisible {
            syncDisplayPositionFromActiveTrack()
        }

        syncAppStateAndTimer()
    }

    private func syncAppStateAndTimer() {
        let isPlaying = activeTrack?.isPlaying == true
        let hasPausedTrack = activeTrack != nil && !settingsStore.settings.autoHideMediaWhenPaused
        let isMediaActive = isPlaying || hasPausedTrack
        appState.isMediaPlaying = isMediaActive

        let artworkData = isMediaActive ? activeTrack?.artworkData : nil
        if appState.activeMediaArtworkData != artworkData {
            appState.activeMediaArtworkData = artworkData
        }

        let accentHex = isMediaActive ? activeTrack?.source.accentHex : nil
        if appState.activeMediaAccentHex != accentHex {
            appState.activeMediaAccentHex = accentHex
        }

        if isMediaTabVisible && isPlaying {
            startPositionTimerIfNeeded()
        } else {
            stopPositionTimer()
        }
    }

    private func startPositionTimerIfNeeded() {
        guard positionTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickPosition()
            }
        }
        timer.tolerance = 0.2
        positionTimer = timer
    }

    private func stopPositionTimer() {
        positionTimer?.invalidate()
        positionTimer = nil
    }

    private func tickPosition() {
        guard isMediaTabVisible, let track = activeTrack, track.isPlaying else {
            stopPositionTimer()
            return
        }
        displayPosition = extrapolatedPosition(for: track)
    }

    private func normalizedPriority() -> [MediaSource] {
        var ordered = settingsStore.settings.mediaPriority
        for source in MediaSource.allCases where !ordered.contains(source) {
            ordered.append(source)
        }
        return ordered
    }
}
