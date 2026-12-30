import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

public struct NotchContainerView<
    AgentsContent: View,
    MediaContent: View,
    DiscordContent: View,
    ConverterContent: View
>: View {
    @ObservedObject var appState: AppState

    private let agentsContent: AgentsContent
    private let mediaContent: MediaContent
    private let discordContent: DiscordContent
    private let converterContent: ConverterContent

    @State private var isDropTargeted: Bool = false
    @State private var isHoveringCompactClose: Bool = false
    @State private var isHoveringSettings: Bool = false
    @State private var isHoveringIdle: Bool = false
    @State private var hoveredTab: NotchTab?
    @State private var cachedArtworkImage: NSImage?

    public init(
        appState: AppState,
        @ViewBuilder agents: () -> AgentsContent,
        @ViewBuilder media: () -> MediaContent,
        @ViewBuilder discord: () -> DiscordContent,
        @ViewBuilder converter: () -> ConverterContent
    ) {
        self.appState = appState
        self.agentsContent = agents()
        self.mediaContent = media()
        self.discordContent = discord()
        self.converterContent = converter()
    }

    private var currentShape: NotchShape {
        switch appState.notchState {
        case .idle:
            return NotchShape(topCornerRadius: NotchTheme.topEarRadius, bottomCornerRadius: 10)
        case .compactPill:
            return NotchShape(topCornerRadius: NotchTheme.topEarRadius, bottomCornerRadius: 14)
        case .expandedStandard, .expandedDiscord:
            return NotchShape(topCornerRadius: NotchTheme.topEarRadius, bottomCornerRadius: NotchTheme.bottomCornerRadius)
        case .dropZone:
            return NotchShape(topCornerRadius: NotchTheme.topEarRadius, bottomCornerRadius: NotchTheme.bottomCornerRadius)
        }
    }

    private var currentOutlineShape: NotchOutlineShape {
        switch appState.notchState {
        case .idle:
            return NotchOutlineShape(topCornerRadius: NotchTheme.topEarRadius, bottomCornerRadius: 10)
        case .compactPill:
            return NotchOutlineShape(topCornerRadius: NotchTheme.topEarRadius, bottomCornerRadius: 14)
        case .expandedStandard, .expandedDiscord:
            return NotchOutlineShape(topCornerRadius: NotchTheme.topEarRadius, bottomCornerRadius: NotchTheme.bottomCornerRadius)
        case .dropZone:
            return NotchOutlineShape(topCornerRadius: NotchTheme.topEarRadius, bottomCornerRadius: NotchTheme.bottomCornerRadius)
        }
    }

    private var outlineStrokeColor: Color {
        if appState.notchState == .dropZone {
            return NotchTheme.accentBlue.opacity(isDropTargeted ? 0.55 : 0.30)
        }
        if appState.notchState == .idle && appState.hasPhysicalNotch {
            return Color.white.opacity(0.14)
        }
        return NotchTheme.hairlineStroke
    }

    public var body: some View {
        ZStack {
            currentShape
                .fill(NotchTheme.background)

            stateContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(currentShape)
        .overlay(
            currentOutlineShape
                .stroke(outlineStrokeColor, lineWidth: 1)
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(NotchTheme.springAnimation, value: appState.notchState)
        .animation(NotchTheme.springAnimation, value: appState.selectedTab)
        .onAppear {
            updateCachedArtwork(from: appState.activeMediaArtworkData)
        }
        .onChange(of: appState.activeMediaArtworkData) { newData in
            updateCachedArtwork(from: newData)
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch appState.notchState {
        case .idle:
            idleView
                .transition(.opacity)

        case .compactPill:
            compactPillView
                .transition(.opacity)

        case .expandedStandard, .expandedDiscord:
            expandedView
                .transition(.opacity)

        case .dropZone:
            dropZoneView
                .transition(.opacity)
        }
    }

    // MARK: - Idle State

    public static func shouldShowMediaThumbnailOverMascot(
        isMediaPlaying: Bool,
        pendingAgentCount: Int,
        hasPhysicalNotch: Bool
    ) -> Bool {
        isMediaPlaying && pendingAgentCount == 0 && hasPhysicalNotch
    }

    private var mascotActive: Bool {
        (appState.notchState == .idle) && appState.isPanelVisible && !appState.isScreenAsleep
    }

    private var mascotMood: NotchMascotMood {
        NotchMascotMood.resolve(
            pendingAgentCount: appState.pendingAgentCount,
            isMediaAudioPlaying: appState.isMediaAudioPlaying
        )
    }

    private var mascotAnchorPoint: CGPoint? {
        guard appState.panelScreenFrame.width > 0 else { return nil }
        let xOffset: CGFloat = appState.hasPhysicalNotch ? 28 : 24
        return CGPoint(x: appState.panelScreenFrame.minX + xOffset, y: appState.panelScreenFrame.midY)
    }

    @ViewBuilder
    private var idleView: some View {
        if appState.showIdleMascot {
            if appState.hasPhysicalNotch {
                HStack(spacing: 0) {
                    Group {
                        if Self.shouldShowMediaThumbnailOverMascot(
                            isMediaPlaying: appState.isMediaPlaying,
                            pendingAgentCount: appState.pendingAgentCount,
                            hasPhysicalNotch: true
                        ) {
                            idleArtworkThumbnail(size: 22)
                        } else {
                            NotchMascotView(
                                mood: mascotMood,
                                mediaAccentHex: appState.activeMediaAccentHex,
                                appearance: appState.mascotAppearance,
                                isActive: mascotActive,
                                isHovered: isHoveringIdle,
                                anchorScreenPoint: mascotAnchorPoint,
                                canvasSize: 22,
                                canvasWidth: 38
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

                    Spacer(minLength: 0)
                        .frame(width: max(0, appState.physicalNotchWidth))

                    mascotRightWingIndicator
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(currentShape)
                .onHover { hovering in
                    isHoveringIdle = hovering
                }
                .onTapGesture {
                    appState.expand()
                }
            } else {
                HStack(spacing: 0) {
                    Group {
                        if appState.isMediaPlaying && appState.pendingAgentCount == 0 {
                            let shiftedAnchorPoint = mascotAnchorPoint.map {
                                CGPoint(x: $0.x + 28, y: $0.y)
                            }
                            HStack(spacing: 6) {
                                idleArtworkThumbnail(size: 20)

                                NotchMascotView(
                                    mood: mascotMood,
                                    mediaAccentHex: appState.activeMediaAccentHex,
                                    appearance: appState.mascotAppearance,
                                    isActive: mascotActive,
                                    isHovered: isHoveringIdle,
                                    anchorScreenPoint: shiftedAnchorPoint,
                                    canvasSize: 22,
                                    canvasWidth: 36
                                )
                            }
                        } else {
                            NotchMascotView(
                                mood: mascotMood,
                                mediaAccentHex: appState.activeMediaAccentHex,
                                appearance: appState.mascotAppearance,
                                isActive: mascotActive,
                                isHovered: isHoveringIdle,
                                anchorScreenPoint: mascotAnchorPoint,
                                canvasSize: 24,
                                canvasWidth: 42
                            )
                        }
                    }
                    .padding(.leading, 8)
                    .frame(maxHeight: .infinity, alignment: .leading)

                    Spacer(minLength: 0)

                    mascotNonNotchedTrailingIndicator
                        .padding(.trailing, 10)
                        .frame(maxHeight: .infinity, alignment: .trailing)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(currentShape)
                .onHover { hovering in
                    isHoveringIdle = hovering
                }
                .onTapGesture {
                    appState.expand()
                }
            }
        } else {
            if appState.hasPhysicalNotch {
                HStack(spacing: 0) {
                    Group {
                        if appState.hasIdleActivity {
                            leftIdleIndicator
                        } else {
                            Circle()
                                .fill(Color.white.opacity(0.32))
                                .frame(width: 4, height: 4)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

                    Spacer(minLength: 0)
                        .frame(width: max(0, appState.physicalNotchWidth))

                    Group {
                        if appState.hasIdleActivity {
                            rightIdleIndicator
                        } else {
                            Color.clear
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(currentShape)
                .onTapGesture {
                    appState.expand()
                }
            } else {
                HStack(spacing: 0) {
                    leftIdleIndicator
                        .frame(width: 44, alignment: .leading)

                    Spacer(minLength: 0)

                    rightIdleIndicator
                        .frame(width: 44, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(currentShape)
                .onTapGesture {
                    appState.expand()
                }
            }
        }
    }

    @ViewBuilder
    private var mascotRightWingIndicator: some View {
        let shouldAnimate = appState.isMediaAudioPlaying
            && appState.isPanelVisible
            && !appState.isScreenAsleep

        if appState.pendingAgentCount > 0 {
            HStack(spacing: 4) {
                Text("\(min(appState.pendingAgentCount, 99))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(NotchTheme.warningAmber)

                if appState.isMediaPlaying {
                    AudioWaveIndicatorView(
                        isAnimating: shouldAnimate,
                        barCount: 4,
                        barWidth: 2.0,
                        barSpacing: 2.0,
                        minHeight: 4,
                        maxHeight: 12
                    )
                }
            }
        } else if appState.isMediaPlaying {
            AudioWaveIndicatorView(
                isAnimating: shouldAnimate,
                barCount: 7,
                barWidth: 2.5,
                barSpacing: 2.5,
                minHeight: 4,
                maxHeight: 15
            )
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var mascotNonNotchedTrailingIndicator: some View {
        let shouldAnimate = appState.isMediaAudioPlaying
            && appState.isPanelVisible
            && !appState.isScreenAsleep

        HStack(spacing: 5) {
            if appState.pendingAgentCount > 0 {
                Text("\(min(appState.pendingAgentCount, 99))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(NotchTheme.warningAmber)
            }

            if appState.isMediaPlaying {
                AudioWaveIndicatorView(
                    isAnimating: shouldAnimate,
                    barCount: 5,
                    barWidth: 2.0,
                    barSpacing: 2.0,
                    minHeight: 4,
                    maxHeight: 11
                )
            }
        }
    }

    @ViewBuilder
    private var leftIdleIndicator: some View {
        if appState.pendingAgentCount > 0 {
            HStack(spacing: 3) {
                Circle()
                    .fill(NotchTheme.warningAmber)
                    .frame(width: 6, height: 6)

                Text("\(min(appState.pendingAgentCount, 99))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(NotchTheme.warningAmber)
            }
        } else if appState.isMediaPlaying && appState.hasPhysicalNotch {
            idleArtworkThumbnail()
        } else if appState.discordMentionCount > 0 {
            Circle()
                .fill(NotchTheme.dangerRed)
                .frame(width: 6, height: 6)
        } else if appState.discordUnreadCount > 0 {
            Circle()
                .fill(Color.white.opacity(0.70))
                .frame(width: 5, height: 5)
        } else {
            Color.clear.frame(width: 6, height: 6)
        }
    }

    @ViewBuilder
    private func idleArtworkThumbnail(size: CGFloat = 22) -> some View {
        let cornerRadius: CGFloat = 5
        if let nsImage = cachedArtworkImage {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.5)
                )
        } else {
            let accent = Color(hex: appState.activeMediaAccentHex ?? "#30D158")
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(accent.opacity(0.24))
                .frame(width: size, height: size)
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: max(9, size * 0.5), weight: .semibold))
                        .foregroundColor(accent)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(accent.opacity(0.35), lineWidth: 0.5)
                )
        }
    }

    @ViewBuilder
    private var rightIdleIndicator: some View {
        HStack(spacing: 4) {
            if appState.pendingAgentCount > 0 {
                if appState.discordMentionCount > 0 {
                    Circle()
                        .fill(NotchTheme.dangerRed)
                        .frame(width: 5, height: 5)
                } else if appState.discordUnreadCount > 0 {
                    Circle()
                        .fill(Color.white.opacity(0.70))
                        .frame(width: 5, height: 5)
                }
            }

            if appState.notchState == .idle && appState.isMediaPlaying {
                let shouldAnimate = appState.isMediaAudioPlaying
                    && appState.isPanelVisible
                    && !appState.isScreenAsleep
                if appState.hasPhysicalNotch {
                    AudioWaveIndicatorView(
                        isAnimating: shouldAnimate,
                        barCount: 7,
                        barWidth: 2.5,
                        barSpacing: 2.5,
                        minHeight: 4,
                        maxHeight: 15
                    )
                } else {
                    AudioWaveIndicatorView(
                        isAnimating: shouldAnimate,
                        barCount: 5,
                        barWidth: 2.0,
                        barSpacing: 2.0,
                        minHeight: 4,
                        maxHeight: 11
                    )
                }
            } else {
                Color.clear.frame(width: 6, height: 6)
            }
        }
    }

    // MARK: - Compact Pill State

    private var compactCloseButton: some View {
        Button {
            isHoveringCompactClose = false
            appState.dismissCompactAlert()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundColor(isHoveringCompactClose ? NotchTheme.primaryText : NotchTheme.secondaryText)
                .frame(width: 18, height: 18)
                .background(
                    Circle()
                        .fill(isHoveringCompactClose ? NotchTheme.hoverSurface : NotchTheme.cardSurface)
                )
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .help("Dismiss")
        .onHover { hovering in
            isHoveringCompactClose = hovering
        }
    }

    @ViewBuilder
    private var compactPillView: some View {
        if let alert = appState.compactAlert {
            let accent = Color(hex: alert.accentHex)

            Group {
                if appState.hasPhysicalNotch {
                    HStack(spacing: 0) {
                        HStack(spacing: 6) {
                            ZStack {
                                Circle()
                                    .fill(accent.opacity(0.18))
                                    .frame(width: 18, height: 18)

                                if alert.targetTab == .discord {
                                    DiscordLogoIcon(size: 11)
                                        .foregroundColor(accent)
                                } else {
                                    Image(systemName: alert.sourceIcon)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundColor(accent)
                                }
                            }

                            Text(alert.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(NotchTheme.primaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            appState.expand(to: alert.targetTab)
                        }

                        Spacer(minLength: 0)
                            .frame(width: max(0, appState.physicalNotchWidth))
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                appState.expand(to: alert.targetTab)
                            }

                        HStack(spacing: 6) {
                            HStack(spacing: 6) {
                                if !alert.subtitle.isEmpty {
                                    Text(alert.subtitle)
                                        .font(.system(size: 10, weight: .regular))
                                        .foregroundColor(NotchTheme.secondaryText)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }

                                if alert.badgeCount > 0 {
                                    Text("\(min(alert.badgeCount, 99))")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundColor(accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule()
                                                .fill(accent.opacity(0.18))
                                        )
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                appState.expand(to: alert.targetTab)
                            }

                            compactCloseButton
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 8) {
                        HStack(spacing: 8) {
                            ZStack {
                                Circle()
                                    .fill(accent.opacity(0.18))
                                    .frame(width: 20, height: 20)

                                if alert.targetTab == .discord {
                                    DiscordLogoIcon(size: 11)
                                        .foregroundColor(accent)
                                } else {
                                    Image(systemName: alert.sourceIcon)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(accent)
                                }
                            }

                            HStack(spacing: 5) {
                                Text(alert.title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(NotchTheme.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                if !alert.subtitle.isEmpty {
                                    Text(alert.subtitle)
                                        .font(.system(size: 10, weight: .regular))
                                        .foregroundColor(NotchTheme.secondaryText)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if alert.badgeCount > 0 {
                                Text("\(min(alert.badgeCount, 99))")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundColor(accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule()
                                            .fill(accent.opacity(0.18))
                                    )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            appState.expand(to: alert.targetTab)
                        }

                        compactCloseButton
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            idleView
        }
    }

    // MARK: - Expanded State

    private var expandedView: some View {
        VStack(spacing: 0) {
            expandedHeaderBar

            Rectangle()
                .fill(NotchTheme.hairlineStroke)
                .frame(height: 1)

            expandedTabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.top, appState.hasPhysicalNotch ? appState.physicalNotchHeight : 0)
    }

    private var expandedHeaderBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(NotchTab.allCases) { tab in
                    tabButton(for: tab)
                }
            }

            Spacer(minLength: 8)

            Button {
                appState.onOpenSettings?()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isHoveringSettings ? NotchTheme.primaryText : NotchTheme.secondaryText)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isHoveringSettings ? NotchTheme.hoverSurface : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
            .onHover { hovering in
                isHoveringSettings = hovering
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 5)
        .frame(height: 38)
    }

    private func tabButton(for tab: NotchTab) -> some View {
        let isSelected = (appState.selectedTab == tab)
        let isHovered = (hoveredTab == tab)
        let badge = badgeInfo(for: tab)

        return Button {
            appState.selectTab(tab)
        } label: {
            HStack(spacing: 5) {
                if tab == .discord {
                    DiscordLogoIcon(size: 12.5)
                        .foregroundColor((isSelected || isHovered) ? NotchTheme.primaryText : NotchTheme.secondaryText)
                } else {
                    Image(systemName: tab.iconName)
                        .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                        .foregroundColor((isSelected || isHovered) ? NotchTheme.primaryText : NotchTheme.secondaryText)
                }

                Text(tab.title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundColor((isSelected || isHovered) ? NotchTheme.primaryText : NotchTheme.secondaryText)
                    .lineLimit(1)

                if let badge = badge {
                    switch badge {
                    case .count(let count, let color):
                        Text("\(min(count, 99))")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundColor(color)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(color.opacity(0.20))
                            )
                    case .dot(let color):
                        Circle()
                            .fill(color)
                            .frame(width: 5, height: 5)
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isSelected
                            ? NotchTheme.hoverSurface
                            : (isHovered ? NotchTheme.cardSurface : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isSelected ? NotchTheme.hairlineStroke : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredTab = tab
            } else if hoveredTab == tab {
                hoveredTab = nil
            }
        }
    }

    private enum TabBadge {
        case count(Int, Color)
        case dot(Color)
    }

    private func badgeInfo(for tab: NotchTab) -> TabBadge? {
        switch tab {
        case .agents:
            return appState.pendingAgentCount > 0 ? .count(appState.pendingAgentCount, NotchTheme.warningAmber) : nil
        case .discord:
            if appState.discordMentionCount > 0 {
                return .count(appState.discordMentionCount, NotchTheme.dangerRed)
            } else if appState.discordUnreadCount > 0 {
                return .dot(Color.white.opacity(0.75))
            }
            return nil
        case .media, .converter:
            return nil
        }
    }

    @ViewBuilder
    private var expandedTabContent: some View {
        switch appState.selectedTab {
        case .agents:
            agentsContent
        case .media:
            mediaContent
        case .discord:
            discordContent
        case .converter:
            converterContent
        }
    }

    // MARK: - Drop Zone State

    private var dropZoneView: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.doc.fill")
                .font(.system(size: 24, weight: .medium))
                .foregroundColor(NotchTheme.accentBlue)
                .scaleEffect(isDropTargeted ? 1.08 : 1.0)

            VStack(spacing: 2) {
                Text("Drop files to convert")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)

                Text("Video, audio, images, documents & archives")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(NotchTheme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(NotchTheme.accentBlue.opacity(isDropTargeted ? 0.16 : 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    NotchTheme.accentBlue.opacity(isDropTargeted ? 0.95 : 0.60),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
        )
        .padding(.horizontal, 16)
        .padding(.top, (appState.hasPhysicalNotch ? appState.physicalNotchHeight : 0) + 12)
        .padding(.bottom, 14)
        .animation(.easeInOut(duration: 0.16), value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDropProviders(providers)
        }
    }

    // MARK: - Helpers

    private func updateCachedArtwork(from data: Data?) {
        guard let data = data, !data.isEmpty else {
            cachedArtworkImage = nil
            return
        }
        cachedArtworkImage = Self.downscaleArtwork(from: data, maxPixelSize: 44)
    }

    private static func downscaleArtwork(from data: Data, maxPixelSize: CGFloat) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return NSImage(data: data)
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        return NSImage(data: data)
    }

    private func handleDropProviders(_ providers: [NSItemProvider]) -> Bool {
        let typeIdentifier = UTType.fileURL.identifier
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(typeIdentifier)
        }
        guard !fileProviders.isEmpty else { return false }

        let group = DispatchGroup()
        let collectedBox = URLCollector()

        for provider in fileProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let url = DropURLParser.extractFileURL(from: item) {
                    collectedBox.append(url)
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            let urls = collectedBox.snapshot()
            if !urls.isEmpty {
                Task { @MainActor in
                    appState.handleDroppedFiles(urls)
                }
            }
        }
        return true
    }
}

private struct AudioWaveIndicatorView: View {
    let isAnimating: Bool
    let barCount: Int
    let barWidth: CGFloat
    let barSpacing: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat

    private static let tickInterval: TimeInterval = 0.16

    init(
        isAnimating: Bool,
        barCount: Int = 5,
        barWidth: CGFloat = 2.0,
        barSpacing: CGFloat = 2.0,
        minHeight: CGFloat = 4,
        maxHeight: CGFloat = 11
    ) {
        self.isAnimating = isAnimating
        self.barCount = barCount
        self.barWidth = barWidth
        self.barSpacing = barSpacing
        self.minHeight = minHeight
        self.maxHeight = maxHeight
    }

    private var idleScale: CGFloat {
        guard maxHeight > 0 else { return 0.25 }
        return min(max(minHeight / maxHeight, 0.15), 1.0)
    }

    var body: some View {
        if isAnimating {
            TimelineView(.periodic(from: .now, by: Self.tickInterval)) { context in
                let step = Int(floor(context.date.timeIntervalSinceReferenceDate / Self.tickInterval))
                HStack(alignment: .bottom, spacing: barSpacing) {
                    ForEach(0..<barCount, id: \.self) { index in
                        Capsule(style: .continuous)
                            .fill(NotchTheme.successGreen)
                            .frame(width: barWidth, height: maxHeight)
                            .scaleEffect(y: barScale(for: index, step: step), anchor: .bottom)
                    }
                }
                .frame(height: maxHeight, alignment: .bottom)
                .animation(.easeInOut(duration: Self.tickInterval), value: step)
            }
        } else {
            HStack(alignment: .bottom, spacing: barSpacing) {
                ForEach(0..<barCount, id: \.self) { _ in
                    Capsule(style: .continuous)
                        .fill(NotchTheme.successGreen.opacity(0.65))
                        .frame(width: barWidth, height: maxHeight)
                        .scaleEffect(y: idleScale, anchor: .bottom)
                }
            }
            .frame(height: maxHeight, alignment: .bottom)
        }
    }

    private func barScale(for index: Int, step: Int) -> CGFloat {
        let basePhase = Double(index) * 0.85
        let primary = sin(Double(step) * 0.9 + basePhase)
        let harmonic = sin(Double(step) * 0.47 - Double(index) * 1.45) * 0.35
        let normalized = min(max((primary + harmonic + 1.35) / 2.7, 0.0), 1.0)
        return idleScale + CGFloat(normalized) * (1.0 - idleScale)
    }
}

private final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func snapshot() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}
