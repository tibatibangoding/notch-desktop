import SwiftUI

private struct ThreadConnectorShape: Shape {
    let isLast: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let stemX = rect.minX + 3
        let midY = rect.midY
        let radius: CGFloat = 4

        path.move(to: CGPoint(x: stemX, y: rect.minY))
        path.addLine(to: CGPoint(x: stemX, y: midY - radius))
        path.addQuadCurve(
            to: CGPoint(x: stemX + radius, y: midY),
            control: CGPoint(x: stemX, y: midY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: midY))

        if !isLast {
            path.move(to: CGPoint(x: stemX, y: midY - radius))
            path.addLine(to: CGPoint(x: stemX, y: rect.maxY))
        }

        return path
    }
}

private struct HoverableEmbedTitleLink: View {
    let title: String
    let url: URL
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(NotchTheme.accentBlue)
                .underline(isHovering)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .pointingHandCursor(true)
        .help(url.absoluteString)
    }
}

public struct MiniDiscordView: View {
    private static let blurple = Color(hex: "#5865F2")
    private static let serverRailBackground = Color(hex: "#09090B")
    private static let sidebarBackground = Color(hex: "#0F0F12")
    private static let paneBackground = Color(hex: "#000000")

    private static let guildPalette: [String] = [
        "#5865F2",
        "#3B82F6",
        "#0EA5E9",
        "#10B981",
        "#F59E0B",
        "#EC4899",
        "#8B5CF6",
        "#14B8A6"
    ]

    @ObservedObject var manager: DiscordRPCManager
    @ObservedObject var appState: AppState
    @ObservedObject var settingsStore: SettingsStore
    private let onOpenSettings: (() -> Void)?

    @State private var showingParticipants: Bool = false
    @State private var draftMessage: String = ""
    @State private var selectedMentionReplacements: [String: String] = [:]
    @State private var hoveredMentionId: String? = nil
    @State private var dismissedNotificationReauthBanner: Bool = false
    @FocusState private var isComposerFocused: Bool

    public init(
        manager: DiscordRPCManager,
        appState: AppState,
        settingsStore: SettingsStore,
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.manager = manager
        self.appState = appState
        self.settingsStore = settingsStore
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        VStack(spacing: 0) {
            if manager.connectionState != .connected {
                disconnectedTopBar

                Rectangle()
                    .fill(NotchTheme.hairlineStroke)
                    .frame(height: 1)
            }

            if let errorMessage = manager.lastError {
                errorBanner(message: errorMessage)
            }

            mainContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Self.paneBackground)
        .onAppear {
            manager.refreshAccessibilityPermission()
            if appState.selectedTab == .discord && appState.notchState == .expandedDiscord {
                manager.probeDesktopRPC()
                manager.autoConnectIfEligible()
                manager.markActiveChannelAsRead()
            }
        }
        .onDisappear {
            if isComposerFocused {
                isComposerFocused = false
            }
            if appState.isTextInputActive {
                appState.isTextInputActive = false
            }
        }
        .onChange(of: appState.notchState) { newState in
            if newState == .expandedDiscord {
                manager.refreshAccessibilityPermission()
                if appState.selectedTab == .discord {
                    manager.probeDesktopRPC()
                    manager.autoConnectIfEligible()
                    manager.markActiveChannelAsRead()
                }
            }
        }
        .onChange(of: isComposerFocused) { focused in
            if appState.isTextInputActive != focused {
                appState.isTextInputActive = focused
            }
        }
        .onChange(of: appState.isTextInputActive) { active in
            if !active && isComposerFocused {
                isComposerFocused = false
            }
        }
        .onChange(of: appState.selectedTab) { tab in
            if tab != .discord {
                if isComposerFocused {
                    isComposerFocused = false
                }
                if appState.isTextInputActive {
                    appState.isTextInputActive = false
                }
            }
        }
        .onChange(of: manager.voiceState.isConnected) { isConnected in
            if !isConnected {
                showingParticipants = false
            }
        }
        .onChange(of: manager.selectedChannelId) { _ in
            selectedMentionReplacements = [:]
            hoveredMentionId = nil
        }
    }

    // MARK: - Compact Disconnected Status Bar (28 pt)

    private var disconnectedTopBar: some View {
        HStack(spacing: 7) {
            DiscordLogoIcon(size: 12)
                .foregroundColor(Self.blurple)
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Self.blurple.opacity(0.18))
                )

            statusPill

            Spacer(minLength: 6)

            toolbarIconButton(
                systemName: "arrow.clockwise",
                helpText: "Reconnect Discord RPC",
                tint: NotchTheme.secondaryText,
                isDisabled: manager.isBusy
            ) {
                manager.probeDesktopRPC()
                if manager.hasCredentialsConfigured {
                    manager.connectAndAuthorize()
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Color.black)
    }

    private var connectedUserLabel: String {
        if let username = manager.currentUser?.username, !username.isEmpty {
            return "@\(username)"
        }
        return "Connected"
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            if manager.connectionState == .connecting || manager.connectionState == .authorizing {
                ProgressView()
                    .scaleEffect(0.42)
                    .frame(width: 9, height: 9)
            } else {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 6, height: 6)
            }

            Text(statusPillText)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(NotchTheme.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(
            Capsule()
                .fill(NotchTheme.cardSurface)
        )
        .overlay(
            Capsule()
                .stroke(statusDotColor.opacity(0.28), lineWidth: 1)
        )
    }

    private var statusDotColor: Color {
        switch manager.connectionState {
        case .connected:
            return NotchTheme.successGreen
        case .authorizing:
            return Self.blurple
        case .connecting, .needsConfiguration:
            return NotchTheme.warningAmber
        case .error:
            return NotchTheme.dangerRed
        case .desktopNotRunning:
            return NotchTheme.tertiaryText
        case .disconnected:
            return manager.rpcStatus?.isDesktopAppAvailable == true
                ? NotchTheme.successGreen
                : NotchTheme.tertiaryText
        }
    }

    private var statusPillText: String {
        switch manager.connectionState {
        case .connected:
            return connectedUserLabel
        case .authorizing:
            return "Authorizing in Discord…"
        case .connecting:
            return "Connecting…"
        case .needsConfiguration:
            return "Setup Required"
        case .desktopNotRunning:
            return "Desktop App Not Running"
        case .error:
            return "Connection Error"
        case .disconnected:
            return manager.rpcStatus?.isDesktopAppAvailable == true
                ? "Ready to Connect"
                : "Desktop App Not Running"
        }
    }

    // MARK: - Error Banner

    private func errorBanner(message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(NotchTheme.warningAmber)

            Text(message)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchTheme.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                manager.dismissError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(NotchTheme.secondaryText)
                    .frame(width: 16, height: 16)
                    .background(
                        Circle()
                            .fill(NotchTheme.hoverSurface)
                    )
            }
            .buttonStyle(.plain)
            .help("Dismiss error")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(NotchTheme.dangerRed.opacity(0.22))
    }

    // MARK: - Main Content

    @ViewBuilder
    private var mainContent: some View {
        if manager.connectionState == .connected {
            connectedThreePaneBody
        } else {
            setupAndDisconnectedBody
        }
    }

    // MARK: - Connected 3-Pane Mini-Discord

    private var connectedThreePaneBody: some View {
        HStack(spacing: 0) {
            serverRail
                .frame(width: 62)
                .frame(maxHeight: .infinity)

            Rectangle()
                .fill(NotchTheme.hairlineStroke)
                .frame(width: 1)

            if !manager.isSidebarCollapsed {
                channelSidebar
                    .frame(width: 168)
                    .frame(maxHeight: .infinity)

                Rectangle()
                    .fill(NotchTheme.hairlineStroke)
                    .frame(width: 1)
            }

            mainPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Self.paneBackground)
    }

    // MARK: - Pane 1: Server Rail (62 pt)

    private var serverRail: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 8) {
                if manager.guilds.isEmpty {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(NotchTheme.cardSurface)
                            .frame(width: 32, height: 32)
                        Image(systemName: "server.rack")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(NotchTheme.tertiaryText)
                    }
                    .padding(.top, 2)
                } else {
                    ForEach(manager.guilds) { guild in
                        serverRailItem(guild)
                    }
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .padding(.leading, NotchTheme.topEarRadius)
        .background(Self.serverRailBackground)
    }

    private func serverRailItem(_ guild: DiscordGuildSummary) -> some View {
        let isSelected = manager.selectedGuildId == guild.id
        let isInVoiceGuild = manager.voiceState.isConnected && manager.voiceState.guildId == guild.id
        let unreadCount = manager.unreadCount(forGuildId: guild.id)
        let mentionCount = manager.mentionCount(forGuildId: guild.id)
        let tint = guildTintColor(for: guild.id)
        let cornerRadius: CGFloat = isSelected ? 10 : 16

        return Button {
            showingParticipants = false
            manager.selectGuild(guild.id)
        } label: {
            ZStack(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 3, height: 18)
                        .padding(.leading, 2)
                } else if unreadCount > 0 || mentionCount > 0 {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 3, height: 8)
                        .padding(.leading, 2)
                }

                HStack {
                    Spacer(minLength: 0)
                    ZStack {
                        if let image = manager.guildIcons[guild.id] {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 32, height: 32)
                                .clipShape(
                                    RoundedRectangle(
                                        cornerRadius: cornerRadius,
                                        style: .continuous
                                    )
                                )
                                .overlay(
                                    RoundedRectangle(
                                        cornerRadius: cornerRadius,
                                        style: .continuous
                                    )
                                    .stroke(
                                        Color.white.opacity(isSelected ? 0.28 : 0.10),
                                        lineWidth: 1
                                    )
                                )
                        } else {
                            RoundedRectangle(
                                cornerRadius: cornerRadius,
                                style: .continuous
                            )
                            .fill(tint.opacity(isSelected ? 0.90 : 0.28))
                            .frame(width: 32, height: 32)
                            .overlay(
                                RoundedRectangle(
                                    cornerRadius: cornerRadius,
                                    style: .continuous
                                )
                                .stroke(
                                    isSelected ? Color.white.opacity(0.24) : tint.opacity(0.28),
                                    lineWidth: 1
                                )
                            )

                            Text(guild.initials)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                        }
                    }
                    .overlay(
                        Group {
                            if mentionCount > 0 {
                                Text("\(min(mentionCount, 99))")
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, mentionCount > 9 ? 3.5 : 0)
                                    .frame(minWidth: 14)
                                    .frame(height: 14)
                                    .background(
                                        Capsule()
                                            .fill(NotchTheme.dangerRed)
                                    )
                                    .overlay(
                                        Capsule()
                                            .stroke(Self.serverRailBackground, lineWidth: 1.5)
                                    )
                                    .offset(x: 3, y: -3)
                            }
                        },
                        alignment: .topTrailing
                    )
                    .overlay(
                        Group {
                            if isInVoiceGuild {
                                Circle()
                                    .fill(NotchTheme.successGreen)
                                    .frame(width: 9, height: 9)
                                    .overlay(
                                        Circle()
                                            .stroke(Self.serverRailBackground, lineWidth: 1.5)
                                    )
                                    .offset(x: 1, y: 1)
                            }
                        },
                        alignment: .bottomTrailing
                    )
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(guild.name)
    }

    private func guildTintColor(for guildId: String) -> Color {
        var hash: UInt64 = 5381
        for byte in guildId.utf8 {
            hash = ((hash &<< 5) &+ hash) &+ UInt64(byte)
        }
        let index = Int(hash % UInt64(Self.guildPalette.count))
        return Color(hex: Self.guildPalette[index])
    }

    // MARK: - Pane 2: Collapsible Channel Sidebar (168 pt)

    private var channelSidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(selectedGuild?.name ?? "Servers")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)

            Rectangle()
                .fill(NotchTheme.hairlineStroke)
                .frame(height: 1)

            if let guildId = manager.selectedGuildId,
               manager.mentionCount(forGuildId: guildId) > 0,
               let target = manager.firstMentionedChannel(inGuildId: guildId),
               target.id != manager.selectedChannelId {
                mentionJumpPill(
                    count: manager.mentionCount(forGuildId: guildId),
                    target: target
                )
                .padding(.horizontal, 8)
                .padding(.top, 6)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if manager.isLoadingChannels && manager.channels.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView()
                                .scaleEffect(0.48)
                                .frame(width: 12, height: 12)
                            Text("Loading channels…")
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundColor(NotchTheme.tertiaryText)
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                    } else if manager.channels.isEmpty {
                        Text("No channels available")
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundColor(NotchTheme.tertiaryText)
                            .padding(.horizontal, 8)
                            .padding(.top, 8)
                    } else if !manager.channelSections.isEmpty {
                        ForEach(manager.channelSections) { section in
                            channelSectionView(section)
                        }
                    } else {
                        if !textChannels.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                channelSectionHeader("TEXT CHANNELS")
                                ForEach(textChannels) { channel in
                                    textChannelRow(channel)
                                }
                            }
                        }

                        if !voiceChannels.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                channelSectionHeader("VOICE CHANNELS")
                                ForEach(voiceChannels) { channel in
                                    voiceChannelRow(channel)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, manager.voiceState.isConnected ? 10 : 16)
                .padding(.horizontal, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if manager.voiceState.isConnected {
                Rectangle()
                    .fill(NotchTheme.hairlineStroke)
                    .frame(height: 1)

                compactVoiceDock
            }
        }
        .background(Self.sidebarBackground)
    }

    private func channelSectionView(_ section: DiscordChannelSection) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let title = section.title, !title.isEmpty {
                channelSectionHeader(title)
            }
            ForEach(section.channels) { channel in
                if channel.isText {
                    let childThreads = manager.threadsByParentId[channel.id] ?? []
                    VStack(alignment: .leading, spacing: 0) {
                        textChannelRow(channel)
                        if !childThreads.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(childThreads.enumerated()), id: \.element.id) { index, thread in
                                    threadChannelRow(thread, isLast: index == childThreads.count - 1)
                                }
                            }
                        }
                    }
                } else if channel.isVoice {
                    voiceChannelRow(channel)
                } else if channel.isThread {
                    orphanThreadRow(channel)
                }
            }
        }
    }

    private func threadChannelRow(_ thread: DiscordChannelSummary, isLast: Bool) -> some View {
        let isSelected = manager.selectedChannelId == thread.id && !showingParticipants
        let unreadCount = manager.unreadCount(forChannelId: thread.id)
        let mentionCount = manager.mentionCount(forChannelId: thread.id)
        let hasUnread = (unreadCount > 0 || mentionCount > 0) && !isSelected

        return Button {
            showingParticipants = false
            manager.openThread(thread)
        } label: {
            HStack(spacing: 4) {
                ThreadConnectorShape(isLast: isLast)
                    .stroke(
                        Color.white.opacity(0.22),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                    )
                    .frame(width: 14, height: 24)
                    .padding(.leading, 10)

                HStack(spacing: 4) {
                    Text(thread.name)
                        .font(.system(size: 11, weight: (isSelected || hasUnread) ? .semibold : .regular))
                        .foregroundColor((isSelected || hasUnread) ? NotchTheme.primaryText : NotchTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if mentionCount > 0 && !isSelected {
                        mentionBadgePill(mentionCount)
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isSelected ? Color.white.opacity(0.11) : Color.clear)
                )
            }
            .frame(height: 24)
            .overlay(
                Group {
                    if hasUnread {
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 3, height: 8)
                            .offset(x: -5)
                    }
                },
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(thread.name)
    }

    private func orphanThreadRow(_ thread: DiscordChannelSummary) -> some View {
        let isSelected = manager.selectedChannelId == thread.id && !showingParticipants
        let unreadCount = manager.unreadCount(forChannelId: thread.id)
        let mentionCount = manager.mentionCount(forChannelId: thread.id)
        let hasUnread = (unreadCount > 0 || mentionCount > 0) && !isSelected

        return Button {
            showingParticipants = false
            manager.openThread(thread)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor((isSelected || hasUnread) ? NotchTheme.primaryText : NotchTheme.tertiaryText)
                    .frame(width: 12)
                Text(thread.name)
                    .font(.system(size: 11, weight: (isSelected || hasUnread) ? .semibold : .regular))
                    .foregroundColor((isSelected || hasUnread) ? NotchTheme.primaryText : NotchTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if mentionCount > 0 && !isSelected {
                    mentionBadgePill(mentionCount)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.11) : Color.clear)
            )
            .overlay(
                Group {
                    if hasUnread {
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 3, height: 8)
                            .offset(x: -5)
                    }
                },
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(thread.name)
    }

    private func channelSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 9, weight: .semibold))
            .kerning(0.5)
            .foregroundColor(NotchTheme.tertiaryText)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .padding(.bottom, 2)
    }

    private func textChannelRow(_ channel: DiscordChannelSummary) -> some View {
        let isSelected = manager.selectedChannelId == channel.id && !showingParticipants
        let unreadCount = manager.unreadCount(forChannelId: channel.id)
        let mentionCount = manager.mentionCount(forChannelId: channel.id)
        let hasUnread = (unreadCount > 0 || mentionCount > 0) && !isSelected

        return Button {
            showingParticipants = false
            manager.selectTextChannel(channel)
        } label: {
            HStack(spacing: 5) {
                Text("#")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundColor((isSelected || hasUnread) ? NotchTheme.primaryText : NotchTheme.tertiaryText)
                Text(channel.name)
                    .font(.system(size: 11, weight: (isSelected || hasUnread) ? .semibold : .regular))
                    .foregroundColor((isSelected || hasUnread) ? NotchTheme.primaryText : NotchTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if mentionCount > 0 && !isSelected {
                    mentionBadgePill(mentionCount)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.11) : Color.clear)
            )
            .overlay(
                Group {
                    if hasUnread {
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 3, height: 8)
                            .offset(x: -5)
                    }
                },
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("#\(channel.name)")
    }

    private func mentionJumpPill(count: Int, target: DiscordChannelSummary) -> some View {
        Button {
            showingParticipants = false
            if target.isThread {
                manager.openThread(target)
            } else {
                manager.selectTextChannel(target)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.white)
                Text("\(count) \(count == 1 ? "mention" : "mentions") · \(target.name)")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(NotchTheme.dangerRed.opacity(0.92))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
        .help("Jump to \(target.isThread ? target.name : "#\(target.name)")")
    }

    private func mentionBadgePill(_ count: Int) -> some View {
        Text("\(min(count, 99))")
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundColor(.white)
            .padding(.horizontal, count > 9 ? 4 : 0)
            .frame(minWidth: 15)
            .frame(height: 14)
            .background(
                Capsule()
                    .fill(NotchTheme.dangerRed.opacity(0.92))
            )
    }

    private func voiceChannelRow(_ channel: DiscordChannelSummary) -> some View {
        let isActive = manager.voiceState.isConnected && manager.voiceState.channelId == channel.id

        return Button {
            if isActive {
                showingParticipants = true
            } else {
                manager.joinVoiceChannel(channel)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(isActive ? NotchTheme.successGreen : NotchTheme.tertiaryText)
                    .frame(width: 12)
                Text(channel.name)
                    .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                    .foregroundColor(isActive ? NotchTheme.successGreen : NotchTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if isActive {
                    Circle()
                        .fill(NotchTheme.successGreen)
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isActive ? NotchTheme.successGreen.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isActive ? "Show voice participants" : "Join \(channel.name)")
    }

    // MARK: - Compact Voice Dock

    private var compactVoiceDock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 5) {
                Circle()
                    .fill(manager.voiceState.isConnected ? NotchTheme.successGreen : NotchTheme.tertiaryText)
                    .frame(width: 6, height: 6)
                    .padding(.top, 3)

                VStack(alignment: .leading, spacing: 1) {
                    Text(voiceDockTitle)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(manager.voiceState.isConnected ? NotchTheme.successGreen : NotchTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(voiceDockSubtitle)
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundColor(NotchTheme.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                dockIconButton(
                    systemName: manager.voiceState.isMuted ? "mic.slash.fill" : "mic.fill",
                    helpText: manager.voiceState.isMuted ? "Unmute microphone" : "Mute microphone",
                    isActiveDanger: manager.voiceState.isMuted,
                    isDestructiveTint: false,
                    isDisabled: false
                ) {
                    manager.toggleMute()
                }

                dockIconButton(
                    systemName: manager.voiceState.isDeafened ? "speaker.slash.fill" : "headphones",
                    helpText: manager.voiceState.isDeafened ? "Undeafen audio" : "Deafen audio",
                    isActiveDanger: manager.voiceState.isDeafened,
                    isDestructiveTint: false,
                    isDisabled: false
                ) {
                    manager.toggleDeafen()
                }

                dockIconButton(
                    systemName: "phone.down.fill",
                    helpText: manager.voiceState.isConnected ? "Disconnect from voice" : "Not in voice",
                    isActiveDanger: false,
                    isDestructiveTint: manager.voiceState.isConnected,
                    isDisabled: !manager.voiceState.isConnected
                ) {
                    manager.disconnectVoice()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.45))
    }

    private func dockIconButton(
        systemName: String,
        helpText: String,
        isActiveDanger: Bool,
        isDestructiveTint: Bool,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let iconColor: Color
        let bgColor: Color

        if isActiveDanger {
            iconColor = .white
            bgColor = NotchTheme.dangerRed
        } else if isDestructiveTint {
            iconColor = NotchTheme.dangerRed
            bgColor = NotchTheme.dangerRed.opacity(0.16)
        } else {
            iconColor = isDisabled ? NotchTheme.tertiaryText : NotchTheme.secondaryText
            bgColor = NotchTheme.cardSurface
        }

        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(iconColor)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(bgColor.opacity(isDisabled ? 0.45 : 1.0))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            isActiveDanger
                                ? NotchTheme.dangerRed.opacity(0.6)
                                : (isDestructiveTint ? NotchTheme.dangerRed.opacity(0.32) : NotchTheme.hairlineStroke),
                            lineWidth: 1
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(helpText)
    }

    private var voiceDockTitle: String {
        if manager.voiceState.isConnected {
            return manager.voiceState.channelName ?? "Voice Connected"
        }
        return "Voice Idle"
    }

    private var voiceDockSubtitle: String {
        if manager.voiceState.isConnected {
            if let guildName = manager.voiceState.guildName, !guildName.isEmpty {
                return guildName
            }
            return "\(manager.voiceState.participants.count) connected"
        }
        return "Click a channel to join"
    }

    // MARK: - Pane 3: Main Messages / Participants Pane

    private var mainPane: some View {
        VStack(spacing: 0) {
            mainPaneHeader

            Rectangle()
                .fill(NotchTheme.hairlineStroke)
                .frame(height: 1)

            mainPaneContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let notice = manager.statusNotice {
                statusNoticeStrip(message: notice)
            } else if manager.needsNotificationScopeReauth
                && !manager.needsMessageScopeReauth
                && !dismissedNotificationReauthBanner {
                notificationScopeReauthBanner
            }

            if let mentionCtx = activeMentionContext {
                mentionAutocompletePopup(
                    query: mentionCtx.query,
                    candidates: mentionCtx.candidates,
                    replaceRange: mentionCtx.range
                )
            }

            Rectangle()
                .fill(NotchTheme.hairlineStroke)
                .frame(height: 1)

            bottomComposerBar
        }
        .padding(.trailing, NotchTheme.topEarRadius)
        .background(Self.paneBackground)
    }

    private var mainPaneHeader: some View {
        HStack(spacing: 7) {
            if showingParticipants {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(NotchTheme.successGreen)
                Text(manager.voiceState.channelName ?? "Voice Participants")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let channel = selectedChannel {
                if channel.isThread {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(NotchTheme.tertiaryText)
                    Text(channel.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(NotchTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let parent = manager.parentChannel(for: channel) {
                        Button {
                            showingParticipants = false
                            manager.selectTextChannel(parent)
                        } label: {
                            Text("# \(parent.name)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(NotchTheme.tertiaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, 6)
                                .frame(height: 18)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color.white.opacity(0.06))
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Jump to #\(parent.name)")
                    }
                } else {
                    Text("#")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(NotchTheme.tertiaryText)
                    Text(channel.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(NotchTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                Text(selectedGuild?.name ?? "Messages")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 6)

            if manager.voiceState.isConnected {
                Button {
                    showingParticipants.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "person.2.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("\(manager.voiceState.participants.count)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    }
                    .foregroundColor(showingParticipants ? .white : NotchTheme.secondaryText)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(
                        Capsule()
                            .fill(showingParticipants ? Self.blurple : NotchTheme.cardSurface)
                    )
                    .overlay(
                        Capsule()
                            .stroke(showingParticipants ? Self.blurple.opacity(0.6) : NotchTheme.hairlineStroke, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help(showingParticipants ? "Show messages" : "Show voice participants")
            }

            Button {
                if showingParticipants {
                    manager.refreshVoiceState()
                } else {
                    manager.refreshMessages()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(NotchTheme.secondaryText)
                    .frame(width: 20, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(NotchTheme.cardSurface)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showingParticipants ? "Refresh participants" : "Refresh messages")
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color.black)
    }

    @ViewBuilder
    private var mainPaneContent: some View {
        if showingParticipants {
            participantsFeedView
        } else if manager.needsMessageScopeReauth {
            reauthorizeMessagesCard
        } else if manager.isLoadingMessages && manager.messages.isEmpty {
            VStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.65)
                Text("Loading messages…")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(NotchTheme.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if manager.messages.isEmpty {
            emptyMessagesState
        } else {
            messagesFeedView
        }
    }

    private var participantsFeedView: some View {
        Group {
            if manager.voiceState.isConnected && !manager.voiceState.participants.isEmpty {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 5) {
                        ForEach(manager.voiceState.participants) { participant in
                            participantRow(participant)
                        }
                    }
                    .padding(10)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "person.2.slash")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundColor(NotchTheme.tertiaryText)
                    Text(manager.voiceState.isConnected ? "No participants reported" : "Not in a voice channel")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(NotchTheme.primaryText)
                    Text(
                        manager.voiceState.isConnected
                            ? "Live voice updates appear here automatically."
                            : "Select a voice channel in the sidebar to join."
                    )
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundColor(NotchTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 240)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func participantRow(_ participant: DiscordVoiceParticipant) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(guildTintColor(for: participant.id).opacity(0.32))
                    .frame(width: 24, height: 24)
                Text(participant.initials)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(participant.displayName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(NotchTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if participant.username != participant.displayName {
                    Text("@\(participant.username)")
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundColor(NotchTheme.tertiaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if participant.effectiveDeafened {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(NotchTheme.dangerRed)
                    .help("Deafened")
            } else if participant.effectiveMuted {
                Image(systemName: "mic.slash.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(NotchTheme.dangerRed)
                    .help("Muted")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(NotchTheme.cardSurface)
        )
    }

    private var reauthorizeMessagesCard: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Self.blurple.opacity(0.16))
                    .frame(width: 36, height: 36)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Self.blurple)
            }

            VStack(spacing: 4) {
                Text("Message access required")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)

                Text("Your saved Discord token only granted voice access. Re-authorize with messages.read to view live channel messages.")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundColor(NotchTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 290)
            }

            Button {
                manager.reauthorizeWithMessageAccess()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Re-authorize for Messages")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Self.blurple)
                )
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: 340)
        .background(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .fill(NotchTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyMessagesState: some View {
        VStack(spacing: 8) {
            Image(systemName: "text.bubble")
                .font(.system(size: 20, weight: .regular))
                .foregroundColor(NotchTheme.tertiaryText)

            VStack(spacing: 3) {
                Text(
                    selectedChannel.map {
                        $0.isThread
                            ? "No recent messages in \($0.name)"
                            : "No recent messages in #\($0.name)"
                    }
                        ?? "Select a text channel"
                )
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(NotchTheme.primaryText)

                Text(
                    selectedChannel != nil
                        ? "Discord only exposes recent cached messages over Local RPC. New messages arrive live."
                        : "Choose a server and channel from the left sidebar."
                )
                .font(.system(size: 10.5, weight: .regular))
                .foregroundColor(NotchTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 270)
            }

            if selectedChannel != nil {
                Button {
                    manager.refreshMessages()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Retry")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(NotchTheme.primaryText)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(NotchTheme.cardSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var messagesFeedView: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(manager.messages.enumerated()), id: \.element.id) { index, message in
                        let previous = index > 0 ? manager.messages[index - 1] : nil
                        let isContinuation = isGroupedContinuation(previous: previous, current: message)
                        let hasCardBoundary = !message.componentCards.isEmpty
                            || !message.embeds.isEmpty
                            || !(previous?.componentCards.isEmpty ?? true)
                            || !(previous?.embeds.isEmpty ?? true)
                        messageRow(message, isContinuation: isContinuation)
                            .padding(.top, index == 0 ? 0 : (isContinuation ? (hasCardBoundary ? 8 : 3.5) : 11))
                            .id(message.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                scrollToLatestMessage(proxy: proxy, animated: false)
            }
            .onChange(of: manager.messages.count) { _ in
                scrollToLatestMessage(proxy: proxy, animated: true)
            }
            .onChange(of: manager.selectedChannelId) { _ in
                scrollToLatestMessage(proxy: proxy, animated: false)
            }
        }
    }

    private func isGroupedContinuation(
        previous: DiscordMessageItem?,
        current: DiscordMessageItem
    ) -> Bool {
        guard let previous = previous else { return false }
        guard previous.authorName == current.authorName else { return false }

        if let prevId = previous.authorId, let currId = current.authorId {
            guard prevId == currId else { return false }
        } else {
            guard previous.authorUsername == current.authorUsername else { return false }
        }

        guard let prevTime = previous.timestamp, let currTime = current.timestamp else {
            return false
        }
        let delta = currTime.timeIntervalSince(prevTime)
        return delta >= 0 && delta <= 300
    }

    private func scrollToLatestMessage(proxy: ScrollViewProxy, animated: Bool) {
        guard let lastId = manager.messages.last?.id else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.16)) {
                proxy.scrollTo(lastId, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(lastId, anchor: .bottom)
        }
    }

    private func messageRow(_ message: DiscordMessageItem, isContinuation: Bool) -> some View {
        HStack(alignment: .top, spacing: 9) {
            if isContinuation {
                Color.clear
                    .frame(width: 24, height: 1)
            } else {
                messageAvatarView(message)
                    .padding(.top, 1)
            }

            VStack(alignment: .leading, spacing: 3) {
                if !isContinuation {
                    HStack(spacing: 6) {
                        Text(message.authorName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(NotchTheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if message.isBot {
                            Text("APP")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                        .fill(Self.blurple)
                                )
                        }

                        if let timeString = formatMessageTime(message.timestamp) {
                            Text(timeString)
                                .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                                .foregroundColor(NotchTheme.tertiaryText)
                        }
                    }
                }

                let mentionNames = message.mentionedUsers.flatMap { [$0.displayName, $0.username] }
                let shouldShowMessageContent = !message.content.isEmpty
                    && !(message.isComponentsFallbackContent && !message.componentCards.isEmpty)

                if shouldShowMessageContent {
                    DiscordMarkdownView(
                        text: message.content,
                        mentionNames: mentionNames,
                        baseFontSize: 11.5,
                        baseTextColor: Color.white.opacity(0.88),
                        onOpenURL: { manager.openAttachmentURL($0) }
                    )
                }

                if !message.componentCards.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(message.componentCards) { card in
                            componentCardView(
                                card,
                                messageId: message.id,
                                mentionNames: mentionNames
                            )
                        }
                    }
                    .padding(.top, shouldShowMessageContent ? 2 : 0)
                }

                let imageAttachments = message.attachments.filter(\.isImage)
                let fileAttachments = message.attachments.filter { !$0.isImage }
                let hasRenderedEmbedCard = !message.embeds.isEmpty
                    || message.embedTitle != nil
                    || message.embedDescription != nil

                if !message.embeds.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(message.embeds.enumerated()), id: \.element.id) { embedIndex, embed in
                            messageEmbedCard(
                                embed,
                                messageId: message.id,
                                isFirstEmbed: embedIndex == 0,
                                mentionNames: mentionNames
                            )
                        }
                    }
                    .padding(.top, 2)
                } else if message.embedTitle != nil || message.embedDescription != nil {
                    let legacyEmbed = DiscordMessageEmbed(
                        id: "legacy-\(message.id)",
                        title: message.embedTitle,
                        description: message.embedDescription,
                        imageURL: message.embedImageURL
                    )
                    messageEmbedCard(
                        legacyEmbed,
                        messageId: message.id,
                        isFirstEmbed: true,
                        mentionNames: mentionNames
                    )
                    .padding(.top, 2)
                }

                if !message.actionButtons.isEmpty {
                    actionButtonRow(message.actionButtons)
                        .padding(.top, 2)
                }

                if !hasRenderedEmbedCard,
                   let embedImageURL = message.embedImageURL,
                   imageAttachments.isEmpty,
                   let embedImage = manager.attachmentImages["embed:\(message.id)"] {
                    embedImagePreview(image: embedImage, url: embedImageURL)
                        .padding(.top, 2)
                }

                if !message.stickerNames.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(message.stickerNames.enumerated()), id: \.offset) { _, stickerName in
                            HStack(spacing: 4) {
                                Image(systemName: "face.smiling")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(stickerName)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundColor(NotchTheme.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Self.blurple.opacity(0.14))
                            )
                            .overlay(
                                Capsule()
                                    .stroke(Self.blurple.opacity(0.28), lineWidth: 1)
                            )
                        }
                    }
                    .padding(.top, 2)
                }

                if !message.attachments.isEmpty {
                    if imageAttachments.count == 1, let singleImage = imageAttachments.first {
                        singleImageAttachmentView(singleImage)
                            .padding(.top, 2)
                    } else if imageAttachments.count >= 2 {
                        imageAttachmentGridView(imageAttachments)
                            .padding(.top, 2)
                    }

                    if !fileAttachments.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(fileAttachments) { attachment in
                                fileAttachmentCard(attachment)
                            }
                        }
                        .padding(.top, 2)
                    }
                } else if message.attachmentCount > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "paperclip")
                            .font(.system(size: 9, weight: .semibold))
                        Text(
                            message.attachmentCount == 1
                                ? "1 attachment"
                                : "\(message.attachmentCount) attachments"
                        )
                        .font(.system(size: 9.5, weight: .medium))
                    }
                    .foregroundColor(NotchTheme.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(NotchTheme.cardSurface)
                    )
                    .overlay(
                        Capsule()
                            .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                    )
                    .padding(.top, 2)
                }

                if let thread = message.thread {
                    threadPreviewCard(thread)
                        .padding(.top, 2)
                }

                if message.isEdited {
                    Text("(edited)")
                        .font(.system(size: 9, weight: .regular))
                        .foregroundColor(NotchTheme.tertiaryText)
                        .padding(.top, 1)
                }
            }

            Spacer(minLength: 0)
        }
    }

    private func threadPreviewCard(_ thread: DiscordChannelSummary) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        return Button {
            showingParticipants = false
            manager.openThread(thread)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Self.blurple)

                Text(thread.name)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let count = thread.messageCount, count > 0 {
                    Text(count == 1 ? "1 message" : "\(count) messages")
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundColor(NotchTheme.tertiaryText)
                        .lineLimit(1)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(NotchTheme.tertiaryText)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(shape.fill(Color.white.opacity(0.06)))
            .overlay(shape.stroke(NotchTheme.hairlineStroke, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
        .help("Open thread \(thread.name)")
    }

    @ViewBuilder
    private func messageAvatarView(_ message: DiscordMessageItem) -> some View {
        if let authorId = message.authorId,
           let avatarImage = manager.userAvatars[authorId] {
            Image(nsImage: avatarImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 24, height: 24)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )
        } else {
            ZStack {
                Circle()
                    .fill(guildTintColor(for: message.authorUsername).opacity(0.30))
                    .frame(width: 24, height: 24)
                Text(authorInitial(from: message.authorName, fallback: message.authorUsername))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
    }

    private func componentCardView(
        _ card: DiscordComponentCard,
        messageId: String,
        mentionNames: [String]
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return HStack(spacing: 0) {
            if let accentHex = card.accentColorHex {
                Rectangle()
                    .fill(Color(hex: accentHex))
                    .frame(width: 3.5)
            }

            VStack(alignment: .leading, spacing: 5) {
                ForEach(card.blocks) { block in
                    switch block {
                    case .text(_, let text):
                        DiscordMarkdownView(
                            text: text,
                            mentionNames: mentionNames,
                            baseFontSize: 10.5,
                            baseTextColor: Color.white.opacity(0.88),
                            onOpenURL: { manager.openAttachmentURL($0) }
                        )

                    case .separator(_, let showDivider, let largeSpacing):
                        if showDivider {
                            Rectangle()
                                .fill(Color.white.opacity(0.10))
                                .frame(height: 1)
                                .padding(.vertical, largeSpacing ? 5 : 2)
                        } else {
                            Spacer()
                                .frame(height: largeSpacing ? 8 : 3)
                        }

                    case .buttons(_, let buttons):
                        actionButtonRow(buttons)
                            .padding(.top, 2)

                    case .media(let blockId, let urls):
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(urls.enumerated()), id: \.offset) { idx, url in
                                let key = "comp:\(messageId):\(card.id):\(blockId):\(idx)"
                                if let image = manager.attachmentImages[key] {
                                    embedImagePreview(image: image, url: url)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(shape.fill(Color(hex: "#16171B")))
        .clipShape(shape)
        .overlay(shape.stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    private func actionButtonRow(_ buttons: [DiscordComponentButton]) -> some View {
        let rows = stride(from: 0, to: buttons.count, by: 3).map { start in
            Array(buttons[start..<min(start + 3, buttons.count)])
        }

        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, rowButtons in
                HStack(spacing: 6) {
                    ForEach(rowButtons) { button in
                        discordActionButton(button)
                    }
                }
            }
        }
    }

    private func discordActionButton(_ button: DiscordComponentButton) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let fillColor: Color
        let borderColor: Color?

        switch button.style {
        case 1:
            fillColor = Self.blurple
            borderColor = nil
        case 3:
            fillColor = Color(hex: "#23A55A")
            borderColor = nil
        case 4:
            fillColor = NotchTheme.dangerRed
            borderColor = nil
        default:
            fillColor = Color.white.opacity(0.09)
            borderColor = Color.white.opacity(0.14)
        }

        return Button {
            if let url = button.url {
                manager.openAttachmentURL(url)
            } else if !button.isDisabled {
                manager.openSelectedChannelInDiscord()
            }
        } label: {
            HStack(spacing: 4) {
                if let emoji = button.emoji, !emoji.isEmpty {
                    Text(emoji)
                        .font(.system(size: 10.5))
                }
                if !button.label.isEmpty {
                    Text(button.label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                if button.isLink {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.82))
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 25)
            .background(shape.fill(fillColor))
            .overlay(
                Group {
                    if let borderColor = borderColor {
                        shape.stroke(borderColor, lineWidth: 1)
                    }
                }
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(button.isDisabled)
        .opacity(button.isDisabled ? 0.5 : 1.0)
        .pointingHandCursor(!button.isDisabled)
        .help(button.url?.absoluteString ?? (button.isDisabled ? button.label : "Open in Discord Desktop to interact"))
    }

    private func messageEmbedCard(
        _ embed: DiscordMessageEmbed,
        messageId: String,
        isFirstEmbed: Bool,
        mentionNames: [String] = []
    ) -> some View {
        let accentColor = embed.colorHex.map { Color(hex: $0) } ?? Self.blurple
        let embedMediaURL = embed.imageURL ?? embed.thumbnailURL
        let embedImage = manager.attachmentImages["embed:\(messageId):\(embed.id)"]
            ?? (isFirstEmbed ? manager.attachmentImages["embed:\(messageId)"] : nil)

        return HStack(spacing: 0) {
            Rectangle()
                .fill(accentColor)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 4) {
                if let authorName = embed.authorName {
                    Text(authorName)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(NotchTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let title = embed.title {
                    if let url = embed.url {
                        HoverableEmbedTitleLink(title: title, url: url) {
                            manager.openAttachmentURL(url)
                        }
                    } else {
                        Text(title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(NotchTheme.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }

                if let description = embed.description {
                    DiscordMarkdownView(
                        text: description,
                        mentionNames: mentionNames,
                        baseFontSize: 10.5,
                        baseTextColor: Color.white.opacity(0.86),
                        onOpenURL: { manager.openAttachmentURL($0) }
                    )
                }

                if !embed.fields.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(embed.fields) { field in
                            VStack(alignment: .leading, spacing: 1) {
                                if !field.name.isEmpty {
                                    Text(field.name)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(NotchTheme.primaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                                if !field.value.isEmpty {
                                    DiscordMarkdownView(
                                        text: field.value,
                                        mentionNames: mentionNames,
                                        baseFontSize: 10,
                                        baseTextColor: NotchTheme.secondaryText,
                                        onOpenURL: { manager.openAttachmentURL($0) }
                                    )
                                }
                            }
                        }
                    }
                    .padding(.top, 1)
                }

                if let embedMediaURL = embedMediaURL, let embedImage = embedImage {
                    embedImagePreview(image: embedImage, url: embedMediaURL)
                        .padding(.top, 2)
                }

                if let footerText = embed.footerText {
                    Text(footerText)
                        .font(.system(size: 9, weight: .regular))
                        .foregroundColor(NotchTheme.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
        )
    }

    private func embedImagePreview(image: NSImage, url: URL) -> some View {
        Button {
            manager.openAttachmentURL(url)
        } label: {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 224, maxHeight: 120, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
        .help(url.lastPathComponent.isEmpty ? "Open image" : url.lastPathComponent)
    }

    private func singleImageAttachmentView(_ attachment: DiscordMessageAttachment) -> some View {
        let loadedImage = manager.attachmentImages[attachment.id]
        let fitted = singleAttachmentSize(for: attachment, loadedImage: loadedImage)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return Button {
            manager.openAttachmentURL(attachment.url)
        } label: {
            Group {
                if let image = loadedImage {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: fitted.width, height: fitted.height)
                        .clipped()
                } else {
                    attachmentPlaceholderView(width: fitted.width, height: fitted.height)
                }
            }
            .frame(width: fitted.width, height: fitted.height)
            .clipShape(shape)
            .overlay(
                shape.stroke(NotchTheme.hairlineStroke, lineWidth: 1)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
        .help(attachment.filename)
    }

    private func imageAttachmentGridView(_ attachments: [DiscordMessageAttachment]) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 5),
            GridItem(.flexible(), spacing: 5)
        ]
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return LazyVGrid(columns: columns, spacing: 5) {
            ForEach(attachments) { attachment in
                Button {
                    manager.openAttachmentURL(attachment.url)
                } label: {
                    Group {
                        if let image = manager.attachmentImages[attachment.id] {
                            Color.clear
                                .frame(height: 88)
                                .overlay(
                                    Image(nsImage: image)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                )
                                .clipped()
                        } else {
                            attachmentPlaceholderView(width: nil, height: 88)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 88)
                    .clipShape(shape)
                    .overlay(
                        shape.stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                    )
                    .contentShape(shape)
                }
                .buttonStyle(.plain)
                .pointingHandCursor(true)
                .help(attachment.filename)
            }
        }
        .frame(maxWidth: 264, alignment: .leading)
    }

    private func attachmentPlaceholderView(width: CGFloat?, height: CGFloat) -> some View {
        ZStack {
            NotchTheme.cardSurface
            HStack(spacing: 5) {
                Image(systemName: "photo")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(NotchTheme.tertiaryText)
                ProgressView()
                    .scaleEffect(0.45)
                    .frame(width: 12, height: 12)
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil)
    }

    private func singleAttachmentSize(
        for attachment: DiscordMessageAttachment,
        loadedImage: NSImage? = nil
    ) -> CGSize {
        let maxWidth: CGFloat = 232
        let maxHeight: CGFloat = 148
        let minWidth: CGFloat = 64
        let minHeight: CGFloat = 48

        let rawWidth: CGFloat
        let rawHeight: CGFloat
        if let imageSize = loadedImage?.size, imageSize.width > 0, imageSize.height > 0 {
            rawWidth = imageSize.width
            rawHeight = imageSize.height
        } else if let w = attachment.width, let h = attachment.height, w > 0, h > 0 {
            rawWidth = CGFloat(w)
            rawHeight = CGFloat(h)
        } else {
            return CGSize(width: 200, height: 124)
        }

        let scale = min(maxWidth / rawWidth, maxHeight / rawHeight)
        let fittedWidth = max(minWidth, min(maxWidth, round(rawWidth * scale)))
        let fittedHeight = max(minHeight, min(maxHeight, round(rawHeight * scale)))
        return CGSize(width: fittedWidth, height: fittedHeight)
    }

    private func fileAttachmentCard(_ attachment: DiscordMessageAttachment) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let iconName: String
        if attachment.isVideo {
            iconName = "film.fill"
        } else if attachment.isAudio {
            iconName = "waveform"
        } else {
            iconName = "doc.fill"
        }

        return Button {
            manager.openAttachmentURL(attachment.url)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Self.blurple)
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(attachment.filename)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(NotchTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let sizeText = attachment.formattedSize {
                        Text(sizeText)
                            .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                            .foregroundColor(NotchTheme.tertiaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(NotchTheme.tertiaryText)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: 264, alignment: .leading)
            .background(shape.fill(NotchTheme.cardSurface))
            .overlay(shape.stroke(NotchTheme.hairlineStroke, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
        .help(attachment.filename)
    }

    private func authorInitial(from displayName: String, fallback: String) -> String {
        let source = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = source.first {
            return String(first).uppercased()
        }
        let alt = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = alt.first {
            return String(first).uppercased()
        }
        return "?"
    }

    private func formatMessageTime(_ date: Date?) -> String? {
        guard let date = date else { return nil }
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else { return nil }
        return String(format: "%02d:%02d", hour, minute)
    }

    // MARK: - Status Notice Strip

    private func statusNoticeStrip(message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Self.blurple)

            Text(message)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchTheme.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !manager.hasAccessibilityPermission {
                Button {
                    manager.requestAccessibilityPermission()
                } label: {
                    Text("Enable Auto-Send")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(
                            Capsule()
                                .fill(Self.blurple)
                        )
                }
                .buttonStyle(.plain)
            }

            Button {
                manager.dismissNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(NotchTheme.secondaryText)
                    .frame(width: 16, height: 16)
                    .background(
                        Circle()
                            .fill(NotchTheme.hoverSurface)
                    )
            }
            .buttonStyle(.plain)
            .help("Dismiss notice")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Self.blurple.opacity(0.14))
    }

    private var notificationScopeReauthBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Self.blurple)

            Text("Enable live unread indicators")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchTheme.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                manager.reauthorizeWithMessageAccess()
            } label: {
                Text("Enable")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
                    .frame(height: 18)
                    .background(
                        Capsule()
                            .fill(Self.blurple)
                    )
            }
            .buttonStyle(.plain)

            Button {
                dismissedNotificationReauthBanner = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(NotchTheme.secondaryText)
                    .frame(width: 16, height: 16)
                    .background(
                        Circle()
                            .fill(NotchTheme.hoverSurface)
                    )
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Self.blurple.opacity(0.14))
    }

    // MARK: - Mention Autocomplete Popup

    private var activeMentionContext: (range: Range<String.Index>, query: String, candidates: [DiscordMentionCandidate])? {
        guard isComposerFocused,
              manager.selectedChannelId != nil,
              !manager.isSendingMessage,
              let match = DiscordRPCClient.activeMentionQuery(in: draftMessage) else {
            return nil
        }
        let filtered = DiscordRPCClient.filterMentionCandidates(
            manager.mentionCandidates,
            query: match.query
        )
        guard !filtered.isEmpty else {
            return nil
        }
        return (range: match.range, query: match.query, candidates: filtered)
    }

    private func mentionAutocompletePopup(
        query: String,
        candidates: [DiscordMentionCandidate],
        replaceRange: Range<String.Index>
    ) -> some View {
        let scrollHeight = min(CGFloat(candidates.count) * 30 - 2, 144)
        let hasNoOtherDiscoveredMembers = candidates.filter {
            !$0.isSpecial && $0.id != manager.currentUser?.id
        }.isEmpty

        return VStack(alignment: .leading, spacing: 4) {
            Text(query.isEmpty ? "MENTION SOMEONE" : "MEMBERS MATCHING @\(query.uppercased())")
                .font(.system(size: 9, weight: .semibold))
                .kerning(0.5)
                .foregroundColor(NotchTheme.tertiaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 6)
                .padding(.top, 2)

            ScrollView(.vertical, showsIndicators: candidates.count > 4) {
                LazyVStack(spacing: 2) {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                        mentionCandidateRow(
                            candidate,
                            isFirst: index == 0,
                            replaceRange: replaceRange
                        )
                    }
                }
            }
            .frame(height: scrollHeight)

            if hasNoOtherDiscoveredMembers {
                Text("Discord RPC only lists members active in this server's channels or voice")
                    .font(.system(size: 9, weight: .regular))
                    .foregroundColor(NotchTheme.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 1)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(hex: "#141418"))
                .shadow(color: Color.black.opacity(0.45), radius: 8, x: 0, y: -2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    private func mentionCandidateRow(
        _ candidate: DiscordMentionCandidate,
        isFirst: Bool,
        replaceRange: Range<String.Index>
    ) -> some View {
        let isHovered = hoveredMentionId == candidate.id
        let rowBackground: Color
        if isHovered {
            rowBackground = Color.white.opacity(0.11)
        } else if isFirst {
            rowBackground = Self.blurple.opacity(0.16)
        } else {
            rowBackground = Color.clear
        }

        return Button {
            insertMention(candidate, replacing: replaceRange)
        } label: {
            HStack(spacing: 7) {
                mentionCandidateAvatar(candidate)

                HStack(spacing: 5) {
                    Text(candidate.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(NotchTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if candidate.isRole {
                        let roleColor = candidate.roleColorHex.map { Color(hex: $0) } ?? Self.blurple
                        Text("ROLE")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 3.5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(roleColor.opacity(0.85))
                            )
                    } else if candidate.isBot {
                        Text("APP")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 3.5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Self.blurple)
                            )
                    }
                }

                Spacer(minLength: 6)

                Text(candidate.subtitle)
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(NotchTheme.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(rowBackground)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredMentionId = candidate.id
            } else if hoveredMentionId == candidate.id {
                hoveredMentionId = nil
            }
        }
    }

    @ViewBuilder
    private func mentionCandidateAvatar(_ candidate: DiscordMentionCandidate) -> some View {
        if candidate.isSpecial {
            ZStack {
                Circle()
                    .fill(Self.blurple.opacity(0.24))
                    .frame(width: 20, height: 20)
                Text("@")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Self.blurple)
            }
        } else if candidate.isRole {
            let roleColor = candidate.roleColorHex.map { Color(hex: $0) } ?? Self.blurple
            ZStack {
                Circle()
                    .fill(roleColor.opacity(0.24))
                    .frame(width: 20, height: 20)
                Text("@")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(roleColor)
            }
        } else if let avatarImage = manager.userAvatars[candidate.id] {
            Image(nsImage: avatarImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 20, height: 20)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )
        } else {
            ZStack {
                Circle()
                    .fill(guildTintColor(for: candidate.id).opacity(0.32))
                    .frame(width: 20, height: 20)
                Text(authorInitial(from: candidate.displayName, fallback: candidate.username))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
    }

    private func insertMention(
        _ candidate: DiscordMentionCandidate,
        replacing range: Range<String.Index>
    ) {
        draftMessage.replaceSubrange(range, with: "\(candidate.insertText) ")
        if !candidate.isSpecial {
            selectedMentionReplacements[candidate.insertText] = candidate.wireToken
        }
        hoveredMentionId = nil
        appState.isTextInputActive = true
        isComposerFocused = true
    }

    // MARK: - Bottom Message Composer Bar (44 pt)

    private var bottomComposerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                TextField(composerPlaceholder, text: $draftMessage)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(NotchTheme.primaryText)
                    .focused($isComposerFocused)
                    .onSubmit {
                        if let ctx = activeMentionContext, let first = ctx.candidates.first {
                            insertMention(first, replacing: ctx.range)
                        } else {
                            submitDraftMessage()
                        }
                    }
                    .disabled(manager.selectedChannelId == nil || manager.isSendingMessage)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard manager.selectedChannelId != nil, !manager.isSendingMessage else { return }
                        appState.isTextInputActive = true
                        isComposerFocused = true
                    }

                Button {
                    submitDraftMessage()
                } label: {
                    Group {
                        if manager.isSendingMessage {
                            ProgressView()
                                .scaleEffect(0.42)
                                .frame(width: 12, height: 12)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(canSendDraft ? .white : NotchTheme.tertiaryText)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(canSendDraft ? Self.blurple : Color.white.opacity(0.08))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSendDraft)
                .help("Send message")
            }
            .padding(.leading, 9)
            .padding(.trailing, 3)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        isComposerFocused ? Self.blurple.opacity(0.65) : NotchTheme.hairlineStroke,
                        lineWidth: 1
                    )
            )

            Button {
                if manager.selectedChannelId != nil {
                    manager.openSelectedChannelInDiscord()
                } else {
                    manager.openDiscordDesktopApp()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Open Discord")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundColor(NotchTheme.primaryText)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(NotchTheme.cardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("Open or focus Discord Desktop")
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
        .frame(height: 44)
        .background(Color.black)
    }

    private var composerPlaceholder: String {
        if let channel = selectedChannel {
            return channel.isThread ? "Message \(channel.name)" : "Message #\(channel.name)"
        }
        return "Select a text channel"
    }

    private var canSendDraft: Bool {
        manager.selectedChannelId != nil
            && !manager.isSendingMessage
            && DiscordRPCManager.normalizedOutgoingMessage(draftMessage) != nil
    }

    private func submitDraftMessage() {
        guard canSendDraft else { return }
        let textToSend = draftMessage
        let replacements = selectedMentionReplacements
        Task { @MainActor in
            let sent = await manager.sendMessage(textToSend, mentionReplacements: replacements)
            if sent {
                draftMessage = ""
                selectedMentionReplacements = [:]
            }
        }
    }

    // MARK: - Disconnected / Setup Body

    private var setupAndDisconnectedBody: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Self.blurple.opacity(0.16))
                        .frame(width: 44, height: 44)
                    DiscordLogoIcon(size: 22)
                        .foregroundColor(Self.blurple)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Native Discord Local RPC")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(NotchTheme.primaryText)

                    Text("Browse servers, join voice, and read live channel messages directly over local IPC — zero WebView.")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(NotchTheme.secondaryText)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 7) {
                setupStepRow(
                    number: "1",
                    text: "Create an app in the Discord Developer Portal."
                )
                setupStepRow(
                    number: "2",
                    text: "Under OAuth2 → Redirects, add http://127.0.0.1."
                )
                setupStepRow(
                    number: "3",
                    text: "Paste your Client ID & Client Secret in Settings → Discord."
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                    .fill(Color.white.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                    .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
            )

            HStack(spacing: 8) {
                Button {
                    manager.openDiscordDesktopApp()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "macwindow")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Open Discord Desktop")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(NotchTheme.primaryText)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(NotchTheme.cardSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                if let onOpenSettings = onOpenSettings {
                    Button {
                        onOpenSettings()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Open Discord Settings")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundColor(NotchTheme.primaryText)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(NotchTheme.cardSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                Button {
                    manager.connectAndAuthorize()
                } label: {
                    HStack(spacing: 6) {
                        if manager.isBusy {
                            ProgressView()
                                .scaleEffect(0.5)
                                .frame(width: 12, height: 12)
                        } else {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 10, weight: .bold))
                        }
                        Text(connectButtonTitle)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(canTriggerConnect ? NotchTheme.primaryText : NotchTheme.tertiaryText)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(canTriggerConnect ? Self.blurple : NotchTheme.cardSurface)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canTriggerConnect)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .fill(NotchTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
        )
        .padding(12)
    }

    private var canTriggerConnect: Bool {
        let clientId = settingsStore.settings.discordClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = settingsStore.settings.discordClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        return !clientId.isEmpty && !clientSecret.isEmpty && !manager.isBusy
    }

    private var connectButtonTitle: String {
        if manager.connectionState == .authorizing {
            return "Authorizing…"
        }
        if manager.connectionState == .connecting {
            return "Connecting…"
        }
        return "Connect & Authorize"
    }

    private func setupStepRow(number: String, text: String) -> some View {
        HStack(spacing: 9) {
            Text(number)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(NotchTheme.primaryText)
                .frame(width: 18, height: 18)
                .background(
                    Circle()
                        .fill(Self.blurple.opacity(0.32))
                )

            Text(text)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundColor(NotchTheme.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    // MARK: - Computed Selections

    private var selectedGuild: DiscordGuildSummary? {
        guard let id = manager.selectedGuildId else { return manager.guilds.first }
        return manager.guilds.first(where: { $0.id == id })
    }

    private var selectedChannel: DiscordChannelSummary? {
        guard let id = manager.selectedChannelId else { return nil }
        return manager.channel(withId: id)
    }

    private var textChannels: [DiscordChannelSummary] {
        manager.channels.filter { $0.isText }
    }

    private var voiceChannels: [DiscordChannelSummary] {
        manager.channels.filter { $0.isVoice }
    }

    // MARK: - Helpers

    private func toolbarIconButton(
        systemName: String,
        helpText: String,
        tint: Color,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(isDisabled ? NotchTheme.tertiaryText : tint)
                .frame(width: 22, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(NotchTheme.cardSurface)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(helpText)
    }
}
