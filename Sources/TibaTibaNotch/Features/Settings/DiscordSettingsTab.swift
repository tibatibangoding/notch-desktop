import SwiftUI

struct DiscordSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var discordManager: DiscordRPCManager

    @State private var revealClientSecret = false
    @State private var showClearConfirmation = false
    @State private var actionFeedback: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSectionCard(
                "Local RPC Connection",
                footer: "Connects directly to the Discord Desktop app over a local Unix domain socket — no embedded browser or WebView."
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

                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Direct Message Send (Accessibility)")
                            .font(.system(size: 12, weight: .medium))
                        Text("Allows Tiba Tiba Notch to deliver messages directly through Discord Desktop.")
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if discordManager.hasAccessibilityPermission {
                        SettingsStatusBadge(text: "Enabled", color: NotchTheme.successGreen)
                    } else {
                        Button("Grant Accessibility") {
                            discordManager.requestAccessibilityPermission()
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    Button {
                        discordManager.probeDesktopRPC()
                        actionFeedback = "Probed local Discord IPC sockets."
                    } label: {
                        Text("Probe Desktop RPC")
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

            SettingsSectionCard(
                "Developer App Credentials",
                footer: "In the Discord Developer Portal, open your app → OAuth2 → Redirects and add the Redirect URI below (default: http://127.0.0.1)."
            ) {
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

                    Divider()

                    HStack {
                        Text("Need an application? Create one in the Developer Portal.")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Open Developer Portal") {
                            discordManager.openDeveloperPortal()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            SettingsSectionCard(
                "Session",
                footer: "Removes the saved OAuth access & refresh tokens from Tiba Tiba Notch and disconnects the local RPC session."
            ) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Clear Saved Token & Disconnect")
                            .font(.system(size: 13, weight: .medium))
                        Text(discordManager.hasSavedToken ? "A Discord OAuth token is currently saved locally." : "No Discord OAuth token is currently saved.")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    Button("Clear Saved Token & Disconnect…") {
                        showClearConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    .foregroundColor(NotchTheme.dangerRed)
                    .disabled(!discordManager.hasSavedToken && discordManager.connectionState != .connected)
                }
            }
        }
        .onAppear {
            discordManager.refreshAccessibilityPermission()
        }
        .alert("Clear Saved Discord Token?", isPresented: $showClearConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear & Disconnect", role: .destructive) {
                discordManager.clearCredentialsAndDisconnect()
                actionFeedback = "Cleared saved Discord OAuth tokens and disconnected."
            }
        } message: {
            Text("This removes your saved Discord access and refresh tokens and disconnects from Discord Desktop. Your Client ID and Client Secret will remain saved.")
        }
    }

    private func statusColumn(title: String, badgeText: String, badgeColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            SettingsStatusBadge(text: badgeText, color: badgeColor)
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
        case .authorizing, .connecting:
            return NotchTheme.warningAmber
        case .needsConfiguration:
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
