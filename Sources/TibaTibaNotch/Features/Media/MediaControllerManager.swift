import Combine
import Foundation

@MainActor
public final class MediaProgressState: ObservableObject {
    @Published public var displayPosition: TimeInterval = 0

    public init(displayPosition: TimeInterval = 0) {
        self.displayPosition = displayPosition
    }
}

@MainActor
public final class MediaControllerManager: ObservableObject {
    @Published public private(set) var activeTrack: MediaTrack?
    @Published public private(set) var activeSource: MediaSource = .appleMusic
    @Published public private(set) var availableSources: [MediaSource] = []
    @Published public private(set) var tracksBySource: [MediaSource: MediaTrack] = [:]
    @Published public private(set) var isYTMusicBridgeConnected: Bool = false
    @Published public var userSelectedSource: MediaSource?

    public let progressState = MediaProgressState()
    public var displayPosition: TimeInterval {
        progressState.displayPosition
    }

    public let appleMusic: AppleMusicProvider
    public let spotify: SpotifyProvider
    public let youtubeMusic: YouTubeMusicProvider

    private let appState: AppState
    private let settingsStore: SettingsStore
    private let providers: [MediaSource: any MediaProvider]

    private nonisolated(unsafe) var positionTask: Task<Void, Never>?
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

        let resolvedAppleMusic = (customProviders?[.appleMusic] as? AppleMusicProvider) ?? appleMusic ?? AppleMusicProvider()
        let resolvedSpotify = (customProviders?[.spotify] as? SpotifyProvider) ?? spotify ?? SpotifyProvider()
        let resolvedYouTubeMusic = (customProviders?[.youtubeMusic] as? YouTubeMusicProvider) ?? youtubeMusic ?? YouTubeMusicProvider()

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
        self.activeSource = MediaSource.normalizedPriority(settingsStore.settings.mediaPriority).first ?? .appleMusic
    }

    deinit {
        positionTask?.cancel()
        settingsCancellable?.cancel()
        visibilityCancellable?.cancel()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        for (source, provider) in providers {
            provider.onUpdate = { [weak self] track in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.handleProviderUpdate(source: source, track: track)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.handleProviderUpdate(source: source, track: track)
                    }
                }
            }
            provider.startObserving()
        }

        settingsCancellable = settingsStore.$settings
            .dropFirst()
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
        .dropFirst()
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
        if tracksBySource[source] != nil {
            if userSelectedSource != source {
                userSelectedSource = source
            }
        } else if userSelectedSource != nil {
            userSelectedSource = nil
        }
        recomputeActiveSource()
    }

    public func send(_ command: MediaCommand) {
        let targetSource = activeSource
        guard let provider = providers[targetSource] else { return }

        applyOptimisticUpdate(command, for: targetSource)

        Task { @MainActor [weak self] in
            await provider.send(command)
            guard let self = self else { return }
            let connected = self.youtubeMusic.isBridgeConnected
            if self.isYTMusicBridgeConnected != connected {
                self.isYTMusicBridgeConnected = connected
            }
        }
    }

    public func seek(to seconds: TimeInterval) {
        let clamped: TimeInterval
        if let duration = activeTrack?.duration, duration > 0 {
            clamped = max(0, min(seconds, duration))
        } else {
            clamped = max(0, seconds)
        }

        if progressState.displayPosition != clamped {
            progressState.displayPosition = clamped
        }
        send(.seek(clamped))
    }

    public func recomputeActiveSource() {
        let priority = MediaSource.normalizedPriority(settingsStore.settings.mediaPriority)

        let connected = youtubeMusic.isBridgeConnected
        if isYTMusicBridgeConnected != connected {
            isYTMusicBridgeConnected = connected
        }

        let newAvailable = priority.filter { source in
            if let provider = providers[source], provider.isAvailable {
                return true
            }
            return tracksBySource[source] != nil
        }
        if availableSources != newAvailable {
            availableSources = newAvailable
        }

        if let chosen = userSelectedSource, tracksBySource[chosen] == nil {
            userSelectedSource = nil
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

        if activeSource != resolvedSource {
            activeSource = resolvedSource
        }
        let resolvedTrack = tracksBySource[resolvedSource]
        if activeTrack != resolvedTrack {
            activeTrack = resolvedTrack
        }
        syncDisplayPositionFromActiveTrack()
        syncAppStateAndTimer()
    }

    private func handleProviderUpdate(source: MediaSource, track: MediaTrack?) {
        guard isStarted else { return }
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

        let updated = current.updating(
            isPlaying: newIsPlaying,
            position: newPosition,
            updatedAt: Date()
        )

        tracksBySource[source] = updated
        if activeSource == source {
            activeTrack = updated
            if progressState.displayPosition != newPosition {
                progressState.displayPosition = newPosition
            }
            syncAppStateAndTimer()
        }
    }

    private func syncDisplayPositionFromActiveTrack() {
        let newPosition = activeTrack.map { extrapolatedPosition(for: $0) } ?? 0
        if progressState.displayPosition != newPosition {
            progressState.displayPosition = newPosition
        }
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
            Task { @MainActor [weak self] in
                guard let self = self, self.isStarted else { return }
                await self.refreshNonYouTubeProviders()
            }
        }

        syncAppStateAndTimer()
    }

    private func refreshNonYouTubeProviders() async {
        for (source, provider) in providers where source != .youtubeMusic && provider.isAvailable {
            await provider.refresh()
        }
    }

    private func syncAppStateAndTimer() {
        let isPlaying = activeTrack?.isPlaying == true
        let hasPausedTrack = activeTrack != nil && !settingsStore.settings.autoHideMediaWhenPaused
        let isMediaActive = isPlaying || hasPausedTrack
        if appState.isMediaPlaying != isMediaActive {
            appState.isMediaPlaying = isMediaActive
        }

        let isAudioPlaying = activeTrack?.isPlaying ?? false
        if appState.isMediaAudioPlaying != isAudioPlaying {
            appState.isMediaAudioPlaying = isAudioPlaying
        }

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
        guard positionTask == nil else { return }
        positionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self = self else { break }
                self.tickPosition()
            }
        }
    }

    private func stopPositionTimer() {
        positionTask?.cancel()
        positionTask = nil
    }

    private func tickPosition() {
        guard isMediaTabVisible, let track = activeTrack, track.isPlaying else {
            stopPositionTimer()
            return
        }
        let next = extrapolatedPosition(for: track)
        if progressState.displayPosition != next {
            progressState.displayPosition = next
        }
    }
}
