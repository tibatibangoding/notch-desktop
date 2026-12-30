import AppKit
import SwiftUI

public struct MediaControllerView: View {
    @ObservedObject var manager: MediaControllerManager
    @ObservedObject private var youtubeMusic: YouTubeMusicProvider
    private let appState: AppState?

    public init(manager: MediaControllerManager, appState: AppState? = nil) {
        self.manager = manager
        self._youtubeMusic = ObservedObject(wrappedValue: manager.youtubeMusic)
        self.appState = appState
    }

    public nonisolated static func mascotMood(isPlaying: Bool) -> NotchMascotMood {
        isPlaying ? .dancing : .calm
    }

    public nonisolated static func isExpandedMediaMascotActive(
        notchState: NotchState,
        selectedTab: NotchTab,
        isPanelVisible: Bool,
        isScreenAsleep: Bool
    ) -> Bool {
        notchState == .expandedStandard
            && selectedTab == .media
            && isPanelVisible
            && !isScreenAsleep
    }

    public nonisolated static func mascotAnchorPoint(
        panelScreenFrame: NSRect,
        isEmptyState: Bool
    ) -> CGPoint? {
        guard panelScreenFrame.width > 0, panelScreenFrame.height > 0 else {
            return nil
        }
        if isEmptyState {
            return CGPoint(x: panelScreenFrame.midX, y: panelScreenFrame.minY + 135)
        }
        return CGPoint(x: panelScreenFrame.maxX - 60, y: panelScreenFrame.minY + 40)
    }

    public var body: some View {
        Group {
            if let track = manager.activeTrack {
                activePlayerContent(track: track)
            } else {
                emptyStateContent
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Active Player Layout

    private func activePlayerContent(track: MediaTrack) -> some View {
        HStack(alignment: .center, spacing: 16) {
            MediaArtworkView(
                artworkData: track.artworkData,
                source: track.source,
                isPlaying: track.isPlaying
            )

            VStack(alignment: .leading, spacing: 10) {
                headerAndSwitcher(for: track)
                MediaProgressSectionView(
                    progressState: manager.progressState,
                    activeSource: manager.activeSource,
                    duration: track.duration,
                    accentHex: track.source.accentHex,
                    onSeek: { manager.seek(to: $0) }
                )
                controlsRow(for: track)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func headerAndSwitcher(for track: MediaTrack) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if manager.availableSources.count > 1 || manager.tracksBySource.count > 1 {
                sourceSwitcherStrip
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(secondaryMetadata(for: track))
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(NotchTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var sourceSwitcherStrip: some View {
        HStack(spacing: 6) {
            ForEach(MediaSource.allCases) { source in
                let isSelected = manager.activeSource == source
                let isAvailable = manager.availableSources.contains(source) || manager.tracksBySource[source] != nil
                let accent = Color(hex: source.accentHex)

                Button {
                    manager.selectSource(source)
                } label: {
                    HStack(spacing: 5) {
                        MediaSourceIcon(source: source, size: 12)
                            .opacity(isSelected ? 1.0 : (isAvailable ? 0.85 : 0.45))

                        Text(source.displayName)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                            .foregroundColor(
                                isSelected
                                    ? NotchTheme.primaryText
                                    : (isAvailable ? NotchTheme.secondaryText : NotchTheme.tertiaryText)
                            )
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? NotchTheme.hoverSurface : NotchTheme.cardSurface.opacity(isAvailable ? 0.7 : 0.35))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(
                                isSelected ? accent.opacity(0.45) : NotchTheme.hairlineStroke,
                                lineWidth: isSelected ? 1 : 0.5
                            )
                    )
                }
                .buttonStyle(.plain)
                .opacity(isSelected || isAvailable ? 1.0 : 0.58)
                .help(source.displayName)
            }
            Spacer(minLength: 0)
        }
    }

    private func controlsRow(for track: MediaTrack) -> some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)

            Button {
                manager.send(.previous)
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(NotchTheme.cardSurface))
            }
            .buttonStyle(.plain)
            .help("Previous Track")

            Button {
                manager.send(.playPause)
            } label: {
                Image(systemName: track.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(Color.black)
                    .offset(x: track.isPlaying ? 0 : 1)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white))
                    .shadow(color: Color.white.opacity(0.18), radius: 6, x: 0, y: 2)
            }
            .buttonStyle(.plain)
            .help(track.isPlaying ? "Pause" : "Play")

            Button {
                manager.send(.next)
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(NotchTheme.cardSurface))
            }
            .buttonStyle(.plain)
            .help("Next Track")

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .overlay(trailingMascotOverlay(for: track), alignment: .trailing)
    }

    @ViewBuilder
    private func trailingMascotOverlay(for track: MediaTrack) -> some View {
        if let appState = appState {
            MediaMascotStageView(
                appState: appState,
                isPlaying: track.isPlaying,
                accentHex: track.source.accentHex,
                isEmptyState: false,
                canvasSize: 64,
                canvasWidth: 84
            )
            .offset(y: 8)
        }
    }

    // MARK: - Empty State

    private var emptyStateContent: some View {
        VStack(spacing: 12) {
            VStack(spacing: 6) {
                if let appState = appState {
                    MediaEmptyStateHeaderIcon(appState: appState)
                } else {
                    MediaEmptyStateFallbackIcon()
                }

                Text("Nothing Playing")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)

                Text("Start playback in Apple Music, Spotify, or YouTube Music.")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(NotchTheme.secondaryText)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 8) {
                ForEach(MediaSource.allCases) { source in
                    let isAvailable = manager.availableSources.contains(source)

                    Button {
                        if isAvailable {
                            manager.selectSource(source)
                            Task {
                                await manager.refreshAll()
                            }
                        } else {
                            openPlayerShortcut(for: source)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            MediaSourceIcon(source: source, size: 14)

                            Text(source.displayName)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(isAvailable ? NotchTheme.primaryText : NotchTheme.secondaryText)

                            if source == .youtubeMusic && manager.isYTMusicBridgeConnected {
                                Circle()
                                    .fill(NotchTheme.successGreen)
                                    .frame(width: 5, height: 5)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isAvailable ? NotchTheme.hoverSurface : NotchTheme.cardSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(isAvailable ? "Focus \(source.displayName)" : "Open \(source.displayName)")
                }
            }

            if !youtubeMusic.automationDeniedBrowserNames.isEmpty {
                let names = youtubeMusic.automationDeniedBrowserNames.joined(separator: ", ")
                Text("Grant Automation access for \(names) in Settings → Media")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundColor(NotchTheme.warningAmber)
                    .lineLimit(1)
            } else if !manager.isYTMusicBridgeConnected && !youtubeMusic.jsDisabledBrowserNames.isEmpty {
                let names = youtubeMusic.jsDisabledBrowserNames.joined(separator: ", ")
                Text("Enable 'Allow JavaScript from Apple Events' in \(names) or load YT Music Bridge in Settings → Media")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundColor(NotchTheme.tertiaryText)
                    .lineLimit(1)
            } else if !manager.isYTMusicBridgeConnected && youtubeMusic.hasNonScriptableBrowserRunning {
                Text("Playing in Zen/Firefox? Load YT Music Bridge in Settings → Media")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundColor(NotchTheme.tertiaryText)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Helpers

    private func secondaryMetadata(for track: MediaTrack) -> String {
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)

        if !artist.isEmpty && !album.isEmpty {
            return "\(artist) — \(album)"
        }
        if !artist.isEmpty {
            return artist
        }
        if !album.isEmpty {
            return album
        }
        return track.source.displayName
    }

    private func openPlayerShortcut(for source: MediaSource) {
        switch source {
        case .appleMusic:
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AppleMusicProvider.bundleIdentifier) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        case .spotify:
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SpotifyProvider.bundleIdentifier) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        case .youtubeMusic:
            if let url = URL(string: "https://music.youtube.com") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

private struct MediaArtworkView: View {
    let artworkData: Data?
    let source: MediaSource
    let isPlaying: Bool

    @State private var decodedImage: NSImage?

    var body: some View {
        let accent = Color(hex: source.accentHex)

        ZStack {
            if let image = decodedImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(
                    colors: [
                        accent.opacity(0.45),
                        Color.white.opacity(0.08)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay(
                    MediaSourceIcon(source: source, size: 42)
                )
            }
        }
        .frame(width: 102, height: 102)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
        )
        .shadow(
            color: (decodedImage == nil ? accent : Color.black).opacity(isPlaying ? 0.42 : 0.25),
            radius: isPlaying ? 10 : 5,
            x: 0,
            y: 4
        )
        .scaleEffect(isPlaying ? 1.0 : 0.96)
        .animation(NotchTheme.springAnimation, value: isPlaying)
        .onAppear {
            updateDecodedImage(from: artworkData)
        }
        .onChange(of: artworkData) { newData in
            updateDecodedImage(from: newData)
        }
    }

    private func updateDecodedImage(from data: Data?) {
        guard let data = data else {
            decodedImage = nil
            return
        }
        decodedImage = MediaArtworkCache.shared.decodedImage(for: data, maxPixelSize: 204)
    }
}

private struct MediaProgressSectionView: View {
    @ObservedObject var progressState: MediaProgressState
    let activeSource: MediaSource
    let duration: TimeInterval
    let accentHex: String
    let onSeek: (TimeInterval) -> Void

    @State private var isScrubbing: Bool = false
    @State private var scrubPosition: TimeInterval = 0
    @State private var isHoveringProgress: Bool = false

    var body: some View {
        let clampedDuration = max(0, duration)
        let currentPosition = isScrubbing ? scrubPosition : progressState.displayPosition
        let clampedPosition = clampedDuration > 0 ? max(0, min(currentPosition, clampedDuration)) : max(0, currentPosition)
        let fraction: CGFloat = clampedDuration > 0 ? CGFloat(clampedPosition / clampedDuration) : 0
        let accent = Color(hex: accentHex)
        let isActiveTrack = isScrubbing || isHoveringProgress

        VStack(spacing: 4) {
            GeometryReader { proxy in
                let totalWidth = max(1, proxy.size.width)
                let fillWidth = max(0, min(totalWidth, totalWidth * fraction))
                let barHeight: CGFloat = isActiveTrack ? 6 : 4
                let thumbSize: CGFloat = isActiveTrack ? 11 : 0

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(accent)
                        .frame(width: fillWidth, height: barHeight)

                    if thumbSize > 0 && clampedDuration > 0 {
                        Circle()
                            .fill(Color.white)
                            .frame(width: thumbSize, height: thumbSize)
                            .shadow(color: Color.black.opacity(0.4), radius: 2, x: 0, y: 1)
                            .offset(x: max(0, min(totalWidth - thumbSize, fillWidth - thumbSize / 2)))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard clampedDuration > 0 else { return }
                            isScrubbing = true
                            let ratio = max(0, min(1, value.location.x / totalWidth))
                            scrubPosition = Double(ratio) * clampedDuration
                        }
                        .onEnded { value in
                            guard clampedDuration > 0 else {
                                isScrubbing = false
                                return
                            }
                            let ratio = max(0, min(1, value.location.x / totalWidth))
                            let target = Double(ratio) * clampedDuration
                            isScrubbing = false
                            onSeek(target)
                        }
                )
            }
            .frame(height: 14)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.14)) {
                    isHoveringProgress = hovering
                }
            }

            HStack {
                Text(formatTime(clampedPosition))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(NotchTheme.secondaryText)

                Spacer()

                Text(clampedDuration > 0 ? formatTime(clampedDuration) : "--:--")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(NotchTheme.tertiaryText)
            }
        }
        .onChange(of: activeSource) { _ in
            isScrubbing = false
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

private struct MediaMascotStageView: View {
    @ObservedObject var appState: AppState
    let isPlaying: Bool
    let accentHex: String?
    let isEmptyState: Bool
    let canvasSize: CGFloat
    let canvasWidth: CGFloat

    @State private var isHovered: Bool = false
    @State private var slapPulse: Int = 0
    @State private var interactionGlowHex: String? = nil

    var body: some View {
        if appState.showIdleMascot {
            let isActive = MediaControllerView.isExpandedMediaMascotActive(
                notchState: appState.notchState,
                selectedTab: appState.selectedTab,
                isPanelVisible: appState.isPanelVisible,
                isScreenAsleep: appState.isScreenAsleep
            )
            let mood = MediaControllerView.mascotMood(isPlaying: isPlaying)
            let anchor = MediaControllerView.mascotAnchorPoint(
                panelScreenFrame: appState.panelScreenFrame,
                isEmptyState: isEmptyState
            )
            let glow = glowStyle

            Button {
                slapPulse &+= 1
            } label: {
                NotchMascotView(
                    mood: mood,
                    mediaAccentHex: isPlaying ? accentHex : nil,
                    appearance: appState.mascotAppearance,
                    isActive: isActive,
                    isHovered: isHovered,
                    anchorScreenPoint: anchor,
                    canvasSize: canvasSize,
                    canvasWidth: canvasWidth,
                    slapPulse: slapPulse,
                    targetFPS: NotchMascotClock.expandedFPS,
                    onInteractionGlowHexChanged: { hex in
                        Task { @MainActor in
                            if interactionGlowHex != hex {
                                interactionGlowHex = hex
                            }
                        }
                    }
                )
                .shadow(
                    color: glow.color.opacity(glow.opacity),
                    radius: 7,
                    x: 0,
                    y: 2
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHovered = hovering
            }
            .help(isPlaying ? "Tiba · Playing" : "Tiba")
            .accessibilityLabel(isPlaying ? "Mascot dancing to music" : "Mascot")
        }
    }

    private var glowStyle: (color: Color, opacity: Double) {
        if let overrideHex = interactionGlowHex {
            return (Color(hex: overrideHex), 0.48)
        }
        if isPlaying {
            let dancing = NotchMascotEngine.resolveDancingColors(
                appearance: appState.mascotAppearance,
                mediaAccentHex: accentHex
            )
            return (Color(hex: dancing.glowHex), appState.mascotAppearance.useMediaAccentWhenPlaying ? 0.34 : 0.28)
        }
        return (Color(hex: appState.mascotAppearance.glowHex), 0.28)
    }
}

private struct MediaEmptyStateHeaderIcon: View {
    @ObservedObject var appState: AppState

    var body: some View {
        if appState.showIdleMascot {
            MediaMascotStageView(
                appState: appState,
                isPlaying: false,
                accentHex: nil,
                isEmptyState: true,
                canvasSize: 48,
                canvasWidth: 96
            )
        } else {
            MediaEmptyStateFallbackIcon()
        }
    }
}

private struct MediaEmptyStateFallbackIcon: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(NotchTheme.cardSurface)
                .frame(width: 44, height: 44)
                .overlay(
                    Circle()
                        .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                )

            Image(systemName: "music.note.list")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(NotchTheme.secondaryText)
        }
    }
}
