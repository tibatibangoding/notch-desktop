import AppKit
import SwiftUI
import WebKit

private struct DiscordWebViewHost: NSViewRepresentable {
    let webView: WKWebView?

    func makeNSView(context: Context) -> DiscordWebViewContainerView {
        let container = DiscordWebViewContainerView()
        container.attach(webView: webView)
        return container
    }

    func updateNSView(_ nsView: DiscordWebViewContainerView, context: Context) {
        nsView.attach(webView: webView)
    }
}

private final class DiscordWebViewContainerView: NSView {
    private weak var hostedWebView: WKWebView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool {
        true
    }

    func attach(webView: WKWebView?) {
        if hostedWebView === webView {
            if let wv = webView, wv.frame != bounds {
                wv.frame = bounds
            }
            return
        }

        if let previous = hostedWebView, previous.superview === self {
            previous.removeFromSuperview()
        }
        for subview in subviews where subview !== webView {
            subview.removeFromSuperview()
        }

        hostedWebView = webView
        guard let webView = webView else { return }

        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]
        webView.frame = bounds
        addSubview(webView)
    }
}

public struct MiniDiscordView: View {
    private static let blurple = Color(hex: "#5865F2")

    @ObservedObject var webManager: DiscordWebViewManager
    @ObservedObject var manager: DiscordRPCManager
    @ObservedObject var appState: AppState
    @ObservedObject var settingsStore: SettingsStore
    private let onOpenSettings: () -> Void

    public init(
        webManager: DiscordWebViewManager,
        manager: DiscordRPCManager,
        appState: AppState,
        settingsStore: SettingsStore,
        onOpenSettings: @escaping () -> Void
    ) {
        self.webManager = webManager
        self.manager = manager
        self.appState = appState
        self.settingsStore = settingsStore
        self.onOpenSettings = onOpenSettings
    }

    private var isDiscordVisible: Bool {
        appState.notchState == .expandedDiscord && appState.selectedTab == .discord
    }

    public var body: some View {
        VStack(spacing: 0) {
            topMicroBar

            Rectangle()
                .fill(NotchTheme.hairlineStroke)
                .frame(height: 1)

            mainContentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(NotchTheme.background)
        .onAppear {
            webManager.setTabVisible(isDiscordVisible)
            if isDiscordVisible {
                manager.autoConnectIfEligible()
            }
        }
        .onDisappear {
            webManager.setTabVisible(false)
        }
        .onChange(of: appState.notchState) { _ in
            webManager.setTabVisible(isDiscordVisible)
            if isDiscordVisible {
                manager.autoConnectIfEligible()
            }
        }
        .onChange(of: appState.selectedTab) { _ in
            webManager.setTabVisible(isDiscordVisible)
            if isDiscordVisible {
                manager.autoConnectIfEligible()
            }
        }
    }

    // MARK: - Top Micro-Bar (28 pt)

    private var topMicroBar: some View {
        HStack(spacing: 8) {
            if manager.voiceState.isConnected {
                nativeVoicePill
            } else if webManager.isLoading {
                ProgressView()
                    .scaleEffect(0.42)
                    .frame(width: 12, height: 12)
            }

            Spacer(minLength: 6)

            zoomControls

            toolbarIconButton(
                systemName: "arrow.clockwise",
                helpText: "Reload Discord (⌘R)"
            ) {
                webManager.reload()
            }

            openInDesktopButton
        }
        .padding(.horizontal, NotchTheme.topEarRadius + 6)
        .frame(height: 28)
        .background(Color.black)
    }

    private var openInDesktopButton: some View {
        toolbarIconButton(
            systemName: "arrow.up.forward.square",
            helpText: webManager.activeLocation.tooltipText
        ) {
            webManager.openActiveLocationInDiscordDesktop {
                manager.openDiscordDesktopApp()
            }
        }
    }

    private var nativeVoicePill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(NotchTheme.successGreen)
                .frame(width: 6, height: 6)

            Text(manager.voiceState.channelName ?? "Voice")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(NotchTheme.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)

            if !manager.voiceState.participants.isEmpty {
                HStack(spacing: 2) {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text("\(manager.voiceState.participants.count)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                }
                .foregroundColor(NotchTheme.secondaryText)
            }

            Rectangle()
                .fill(NotchTheme.hairlineStroke)
                .frame(width: 1, height: 12)

            voiceControlButton(
                systemName: manager.voiceState.isMuted ? "mic.slash.fill" : "mic.fill",
                isActive: manager.voiceState.isMuted,
                activeColor: NotchTheme.dangerRed,
                helpText: manager.voiceState.isMuted ? "Unmute" : "Mute"
            ) {
                manager.toggleMute()
            }

            voiceControlButton(
                systemName: manager.voiceState.isDeafened ? "speaker.slash.fill" : "headphones",
                isActive: manager.voiceState.isDeafened,
                activeColor: NotchTheme.dangerRed,
                helpText: manager.voiceState.isDeafened ? "Undeafen" : "Deafen"
            ) {
                manager.toggleDeafen()
            }

            voiceControlButton(
                systemName: "phone.down.fill",
                isActive: true,
                activeColor: NotchTheme.dangerRed,
                helpText: "Disconnect Voice"
            ) {
                manager.disconnectVoice()
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(
            Capsule()
                .fill(NotchTheme.cardSurface)
        )
        .overlay(
            Capsule()
                .stroke(NotchTheme.successGreen.opacity(0.32), lineWidth: 1)
        )
    }

    private func voiceControlButton(
        systemName: String,
        isActive: Bool,
        activeColor: Color,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(isActive ? activeColor : NotchTheme.secondaryText)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
        .help(helpText)
    }

    private var zoomControls: some View {
        HStack(spacing: 2) {
            Button {
                webManager.zoomOut()
            } label: {
                Text("−")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(
                        webManager.zoomLevel <= DiscordOLEDStyle.minZoom + 0.001
                            ? NotchTheme.tertiaryText
                            : NotchTheme.secondaryText
                    )
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(webManager.zoomLevel <= DiscordOLEDStyle.minZoom + 0.001)
            .pointingHandCursor(webManager.zoomLevel > DiscordOLEDStyle.minZoom + 0.001)
            .help("Zoom Out (⌘−)")

            Button {
                webManager.resetZoom()
            } label: {
                Text("\(Int((webManager.zoomLevel * 100).rounded()))%")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundColor(NotchTheme.secondaryText)
                    .frame(minWidth: 32, minHeight: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor(true)
            .help("Reset Zoom to \(Int((DiscordOLEDStyle.defaultZoom * 100).rounded()))% (⌘0)")

            Button {
                webManager.zoomIn()
            } label: {
                Text("+")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(
                        webManager.zoomLevel >= DiscordOLEDStyle.maxZoom - 0.001
                            ? NotchTheme.tertiaryText
                            : NotchTheme.secondaryText
                    )
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(webManager.zoomLevel >= DiscordOLEDStyle.maxZoom - 0.001)
            .pointingHandCursor(webManager.zoomLevel < DiscordOLEDStyle.maxZoom - 0.001)
            .help("Zoom In (⌘+)")
        }
        .padding(.horizontal, 3)
        .frame(height: 19)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(NotchTheme.cardSurface)
        )
    }

    private func toolbarIconButton(
        systemName: String,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(NotchTheme.secondaryText)
                .frame(width: 20, height: 19)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(NotchTheme.cardSurface)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
        .help(helpText)
    }

    // MARK: - Main Content Area

    private var mainContentArea: some View {
        ZStack {
            Color.black

            if webManager.webView != nil {
                DiscordWebViewHost(webView: webManager.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if webManager.isSuspended && webManager.webView == nil {
                suspendedOverlay
            } else if let error = webManager.loadError, !webManager.hasLoadedOnce {
                errorOverlay(message: error)
            } else if webManager.isLoading && !webManager.hasLoadedOnce {
                loadingOverlay
            }
        }
    }

    private var loadingOverlay: some View {
        VStack(spacing: 10) {
            DiscordLogoIcon(size: 28)
                .foregroundColor(Self.blurple)

            ProgressView()
                .scaleEffect(0.75)

            Text("Loading Discord…")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(NotchTheme.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 22, weight: .medium))
                .foregroundColor(NotchTheme.warningAmber)

            Text("Unable to load Discord Web")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(NotchTheme.primaryText)

            Text(message)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundColor(NotchTheme.secondaryText)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(maxWidth: 360)

            HStack(spacing: 8) {
                Button {
                    webManager.reload()
                } label: {
                    Text("Retry")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Self.blurple)
                        )
                }
                .buttonStyle(.plain)
                .pointingHandCursor(true)

                Button {
                    onOpenSettings()
                } label: {
                    Text("Settings")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(NotchTheme.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(NotchTheme.cardSurface)
                        )
                }
                .buttonStyle(.plain)
                .pointingHandCursor(true)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    private var suspendedOverlay: some View {
        VStack(spacing: 10) {
            DiscordLogoIcon(size: 24)
                .foregroundColor(NotchTheme.secondaryText)

            Text("Discord Web is suspended to save memory")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(NotchTheme.secondaryText)

            Button {
                webManager.setTabVisible(true)
            } label: {
                Text("Wake Discord")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Self.blurple)
                    )
            }
            .buttonStyle(.plain)
            .pointingHandCursor(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}
