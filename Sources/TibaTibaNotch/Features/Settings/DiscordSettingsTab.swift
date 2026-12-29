import SwiftUI

struct DiscordSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var discordWebManager: DiscordWebViewManager
    @ObservedObject var discordManager: DiscordRPCManager

    @State private var revealClientSecret = false
    @State private var showClearRPCConfirmation = false
    @State private var showClearWebSessionConfirmation = false
    @State private var actionFeedback: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            discordWebCard
            desktopVoiceRPCCard
        }
        .onAppear {
            discordWebManager.refreshMicrophoneAuthorizationStatus()
        }
        .alert("Sign Out & Clear Discord Web Session?", isPresented: $showClearWebSessionConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out & Clear", role: .destructive) {
                discordWebManager.clearWebSession()
                actionFeedback = "Cleared Discord Web cookies and session storage."
            }
        } message: {
            Text("This removes stored Discord cookies and web session data from Tiba Tiba Notch. You will need to sign in to Discord again inside the notch.")
        }
        .alert("Clear Saved RPC Token?", isPresented: $showClearRPCConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear & Disconnect", role: .destructive) {
                discordManager.clearCredentialsAndDisconnect()
                actionFeedback = "Cleared saved Discord RPC OAuth tokens and disconnected."
            }
        } message: {
            Text("This removes your saved Discord RPC access and refresh tokens and disconnects from Discord Desktop. Your Client ID and Client Secret will remain saved.")
        }
    }

    // MARK: - Card 1: Discord Web

    private var discordWebCard: some View {
        SettingsSectionCard(
            "Discord Web (Full Desktop Interface)",
            footer: "Displays the full official Discord Desktop web client with OLED black styling inside the notch — supports all servers, DMs, categories, threads, mentions, and attachments with zero per-server bot setup."
        ) {
            HStack(spacing: 12) {
                statusColumn(
                    title: "Web Session",
                    badgeText: webStatusLabel,
                    badgeColor: webStatusColor
                )

                Spacer()
            }

            Divider()

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Zoom Level")
                        .font(.system(size: 12, weight: .medium))
                    Text("Adjust text density inside the notch Discord view.")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundColor(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    Button("−") {
                        discordWebManager.zoomOut()
                    }
                    .buttonStyle(.bordered)
                    .disabled(settingsStore.settings.discordWebZoom <= DiscordOLEDStyle.minZoom + 0.001)

                    Text("\(Int((settingsStore.settings.discordWebZoom * 100).rounded()))%")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .frame(minWidth: 42)

                    Button("+") {
                        discordWebManager.zoomIn()
                    }
                    .buttonStyle(.bordered)
                    .disabled(settingsStore.settings.discordWebZoom >= DiscordOLEDStyle.maxZoom - 0.001)

                    Button("Reset") {
                        discordWebManager.resetZoom()
                    }
                    .buttonStyle(.bordered)
                    .disabled(abs(settingsStore.settings.discordWebZoom - DiscordOLEDStyle.defaultZoom) < 0.005)
                }
            }

            Divider()

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Idle Memory Suspension")
                        .font(.system(size: 12, weight: .medium))
                    Text("Unloads the embedded browser process after being hidden to save RAM.")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundColor(.secondary)
                }

                Spacer()

                Picker("Idle Suspension", selection: $settingsStore.settings.discordIdleSuspendMinutes) {
                    Text("Never").tag(0)
                    Text("5 minutes").tag(5)
                    Text("10 minutes").tag(10)
                    Text("30 minutes").tag(30)
                }
                .labelsHidden()
                .frame(width: 130)
            }

            Divider()

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Microphone Access")
                        .font(.system(size: 12, weight: .medium))
                    Text("Allows talking in Discord voice channels directly inside the notch.")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundColor(.secondary)
                }

                Spacer()

                switch discordWebManager.microphoneAuthorizationStatus {
                case .authorized:
                    SettingsStatusBadge(text: "Enabled", color: NotchTheme.successGreen)
                case .denied, .restricted:
                    Button("Open Mic Settings") {
                        discordWebManager.requestMicrophonePermission()
                    }
                    .buttonStyle(.bordered)
                default:
                    Button("Grant Microphone") {
                        discordWebManager.requestMicrophonePermission()
                    }
                    .buttonStyle(.bordered)
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button("Reload Discord") {
                    discordWebManager.reload()
                    actionFeedback = "Reloaded Discord Web."
                }
                .buttonStyle(.bordered)

                if discordWebManager.isWebViewActive {
                    Button("Suspend Now") {
                        discordWebManager.suspendNow()
                        actionFeedback = "Suspended Discord Web to free memory."
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button("Sign Out / Clear Web Session…") {
                    showClearWebSessionConfirmation = true
                }
                .buttonStyle(.bordered)
                .foregroundColor(NotchTheme.dangerRed)
            }
        }
    }

    // MARK: - Card 2: Desktop Voice Controls (Optional Local RPC)

    private var desktopVoiceRPCCard: some View {
        SettingsSectionCard(
            "Desktop Voice Controls (Optional Local RPC)",
            footer: "Optional connection to Discord Desktop over local IPC for native Mute / Deafen / Disconnect controls in the top bar. Messages are sent directly inside Discord Web without needing Accessibility permission."
        ) {
            HStack(spacing: 12) {
                statusColumn(
                    title: "Desktop App",
                    badgeText: desktopRPCLabel,
                    badgeColor: desktopRPCColor
                )

                Divider()
                    .frame(height: 30)

                statusColumn(
                    title: "Connection",
                    badgeText: connectionLabel,
                    badgeColor: connectionColor
                )

                Divider()
                    .frame(height: 30)

                statusColumn(
                    title: "User",
                    badgeText: userLabel,
                    badgeColor: discordManager.currentUser != nil ? NotchTheme.successGreen : .secondary
                )

                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                Toggle("Join Voice Channels in Discord Desktop", isOn: $settingsStore.settings.discordRouteVoiceToDesktop)
                    .font(.system(size: 12, weight: .medium))
                Text(
                    discordWebManager.isRoutingVoiceToDesktop
                        ? "Active — clicking a voice channel in the notch joins directly in Discord Desktop."
                        : "When Local RPC is connected below, clicking a voice channel in the notch joins in Discord Desktop instead of WebView."
                )
                .font(.system(size: 10.5, weight: .regular))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack(spacing: 10) {
                Button("Probe Desktop RPC") {
                    discordManager.probeDesktopRPC()
                    actionFeedback = "Probed local Discord IPC sockets."
                }
                .buttonStyle(.bordered)
                .disabled(discordManager.isBusy)

                Spacer()

                if discordManager.connectionState == .connected {
                    Button("Disconnect") {
                        discordManager.disconnect()
                        actionFeedback = "Disconnected from Discord Desktop RPC."
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button(discordManager.isBusy ? "Connecting…" : "Connect & Authorize") {
                        discordManager.connectAndAuthorize()
                        actionFeedback = "Starting local Discord RPC authorization…"
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(discordManager.isBusy || !discordManager.hasCredentialsConfigured)
                }
            }

            if let socketPath = discordManager.rpcStatus?.socketPath,
               discordManager.rpcStatus?.isDesktopAppAvailable == true {
                Text("Socket: \(socketPath)")
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Client ID")
                        .font(.system(size: 12, weight: .medium))
                    TextField("123456789012345678", text: $settingsStore.settings.discordClientId)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Client Secret")
                        .font(.system(size: 12, weight: .medium))
                    HStack(spacing: 6) {
                        Group {
                            if revealClientSecret {
                                TextField("Enter Client Secret", text: $settingsStore.settings.discordClientSecret)
                            } else {
                                SecureField("Enter Client Secret", text: $settingsStore.settings.discordClientSecret)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))

                        Button {
                            revealClientSecret.toggle()
                        } label: {
                            Image(systemName: revealClientSecret ? "eye.slash" : "eye")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.secondary)
                                .frame(width: 26, height: 22)
                        }
                        .buttonStyle(.bordered)
                        .help(revealClientSecret ? "Hide Client Secret" : "Show Client Secret")
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Redirect URI")
                        .font(.system(size: 12, weight: .medium))
                    TextField("http://127.0.0.1", text: $settingsStore.settings.discordRedirectURI)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                }

                HStack {
                    Button("Open Developer Portal") {
                        discordManager.openDeveloperPortal()
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("Clear Saved RPC Token…") {
                        showClearRPCConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    .foregroundColor(NotchTheme.dangerRed)
                    .disabled(!discordManager.hasSavedToken && discordManager.connectionState != .connected)
                }
            }

            if let error = discordManager.lastError, !error.isEmpty {
                Text(error)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(NotchTheme.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let feedback = actionFeedback, !feedback.isEmpty {
                Text(feedback)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Helpers

    private func statusColumn(title: String, badgeText: String, badgeColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            SettingsStatusBadge(text: badgeText, color: badgeColor)
        }
    }

    private var webStatusLabel: String {
        if discordWebManager.isWebViewActive {
            return "Active"
        } else if discordWebManager.isSuspended {
            return "Suspended"
        } else {
            return "Not Loaded"
        }
    }

    private var webStatusColor: Color {
        if discordWebManager.isWebViewActive {
            return NotchTheme.successGreen
        } else if discordWebManager.isSuspended {
            return NotchTheme.warningAmber
        } else {
            return .secondary
        }
    }

    private var desktopRPCLabel: String {
        guard let status = discordManager.rpcStatus else {
            return "Checking"
        }
        return status.isDesktopAppAvailable ? "Running" : "Not Running"
    }

    private var desktopRPCColor: Color {
        guard let status = discordManager.rpcStatus else {
            return .secondary
        }
        return status.isDesktopAppAvailable ? NotchTheme.successGreen : .secondary
    }

    private var connectionLabel: String {
        switch discordManager.connectionState {
        case .connected:
            return "Connected"
        case .authorizing:
            return "Authorizing"
        case .connecting:
            return "Connecting"
        case .needsConfiguration:
            return "Needs Setup"
        case .desktopNotRunning:
            return "Offline"
        case .error:
            return "Error"
        case .disconnected:
            return "Disconnected"
        }
    }

    private var connectionColor: Color {
        switch discordManager.connectionState {
        case .connected:
            return NotchTheme.successGreen
        case .authorizing, .connecting, .needsConfiguration:
            return NotchTheme.warningAmber
        case .error:
            return NotchTheme.dangerRed
        case .desktopNotRunning, .disconnected:
            return .secondary
        }
    }

    private var userLabel: String {
        guard let user = discordManager.currentUser else {
            return "None"
        }
        return "@\(user.username)"
    }
}
