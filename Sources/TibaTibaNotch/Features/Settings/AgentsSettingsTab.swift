import SwiftUI

struct AgentsSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var queueManager: AgentQueueManager
    @ObservedObject var hookInstaller: HookInstallerService

    @State private var portText: String = ""
    @State private var portError: String? = nil
    @State private var showBearerToken: Bool = false
    @State private var copiedAgent: AgentKind? = nil
    @State private var installFeedback: String? = nil
    @State private var installIsError: Bool = false
    @State private var sessionRuleCleared: Bool = false
    @State private var isInstallingHooks: Bool = false
    @State private var sessionRuleResetTask: Task<Void, Never>? = nil
    @State private var copiedAgentResetTask: Task<Void, Never>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionCard(
                "Local Hook Server",
                footer: "Listens strictly on loopback (127.0.0.1). Restart the server after changing the port or bearer token."
            ) {
                SettingsRow(title: "Server Status") {
                    HStack(spacing: 10) {
                        if queueManager.serverIsRunning {
                            SettingsStatusBadge(
                                text: "Running · 127.0.0.1:\(queueManager.serverBoundPort)",
                                color: NotchTheme.successGreen
                            )
                        } else {
                            SettingsStatusBadge(
                                text: "Stopped",
                                color: NotchTheme.dangerRed
                            )
                        }

                        Button("Restart Server") {
                            commitPortIfValid()
                            queueManager.restartServer()
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if let serverError = queueManager.lastServerError, !serverError.isEmpty {
                    Text(serverError)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(NotchTheme.dangerRed)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "Server Port",
                    subtitle: "Loopback interface 127.0.0.1"
                ) {
                    HStack(spacing: 8) {
                        TextField("7842", text: $portText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .frame(width: 76)
                            .onChange(of: portText) { newValue in
                                validatePortInput(newValue)
                            }

                        Stepper(
                            "",
                            value: portStepperBinding,
                            in: 1024...65535
                        )
                        .labelsHidden()
                    }
                }

                if let portError = portError {
                    Text(portError)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(NotchTheme.dangerRed)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "Bearer Token",
                    subtitle: "Optional shared secret for hook requests."
                ) {
                    HStack(spacing: 6) {
                        Group {
                            if showBearerToken {
                                TextField("Optional token", text: $settingsStore.settings.hookBearerToken)
                            } else {
                                SecureField("Optional token", text: $settingsStore.settings.hookBearerToken)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .frame(width: 200)

                        Button {
                            showBearerToken.toggle()
                        } label: {
                            Image(systemName: showBearerToken ? "eye.slash" : "eye")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 24, height: 20)
                        }
                        .buttonStyle(.bordered)
                        .help(showBearerToken ? "Hide token" : "Show token")
                    }
                }
            }

            SettingsSectionCard(
                "Hook Installation & Session Rules",
                footer: "Installs shell wrappers and config templates into \(hookInstaller.installedHooksDirectory.path)."
            ) {
                HStack(spacing: 10) {
                    Button {
                        installHooks()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.down.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(isInstallingHooks ? "Installing Hooks..." : "One-Click Install Hooks")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isInstallingHooks)

                    Spacer()

                    Button {
                        queueManager.clearSessionAllowRules()
                        sessionRuleCleared = true
                        sessionRuleResetTask?.cancel()
                        sessionRuleResetTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            guard !Task.isCancelled else { return }
                            sessionRuleCleared = false
                        }
                    } label: {
                        Text(sessionRuleCleared ? "Session Rules Cleared" : "Clear Session Rules")
                    }
                    .buttonStyle(.bordered)
                }

                if let feedback = installFeedback ?? hookInstaller.lastInstallMessage, !feedback.isEmpty {
                    Text(feedback)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(installIsError ? NotchTheme.dangerRed : Color.white.opacity(0.64))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsSectionCard("Enabled Agents") {
                VStack(spacing: 9) {
                    ForEach(Array(AgentKind.allCases.enumerated()), id: \.element.id) { index, agent in
                        agentRow(for: agent)
                        if index < AgentKind.allCases.count - 1 {
                            SettingsCardDivider()
                        }
                    }
                }
            }
        }
        .onAppear {
            portText = String(settingsStore.settings.hookServerPort)
        }
        .onDisappear {
            sessionRuleResetTask?.cancel()
            sessionRuleResetTask = nil
            copiedAgentResetTask?.cancel()
            copiedAgentResetTask = nil
        }
    }

    private func agentRow(for agent: AgentKind) -> some View {
        let isCopied = copiedAgent == agent
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(hex: agent.accentHex).opacity(0.12))
                    .frame(width: 30, height: 30)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
                    )

                AgentSourceIcon(agent: agent, size: 18)
            }

            Text(agent.displayName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)

            Spacer(minLength: 10)

            Button {
                hookInstaller.copyConfig(
                    for: agent,
                    port: settingsStore.settings.hookServerPort,
                    bearerToken: settingsStore.settings.hookBearerToken
                )
                copiedAgent = agent
                installIsError = false
                installFeedback = hookInstaller.lastInstallMessage
                copiedAgentResetTask?.cancel()
                copiedAgentResetTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                    guard !Task.isCancelled else { return }
                    if copiedAgent == agent {
                        copiedAgent = nil
                    }
                }
            } label: {
                Text(isCopied ? "Copied" : "Copy Config")
                    .foregroundColor(isCopied ? NotchTheme.successGreen : .white)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Test Ping") {
                sendPing(for: agent)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Toggle("", isOn: agentEnabledBinding(for: agent))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.leading, 2)
        }
        .padding(.vertical, 2)
    }

    private func agentEnabledBinding(for agent: AgentKind) -> Binding<Bool> {
        Binding(
            get: { settingsStore.isAgentEnabled(agent) },
            set: { newValue in
                settingsStore.settings.enabledAgents[agent] = newValue
            }
        )
    }

    private var portStepperBinding: Binding<Int> {
        Binding(
            get: {
                let current = settingsStore.settings.hookServerPort
                return min(65535, max(1024, current))
            },
            set: { newValue in
                settingsStore.settings.hookServerPort = newValue
                portText = String(newValue)
                portError = nil
            }
        )
    }

    private func validatePortInput(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Int(trimmed), (1024...65535).contains(parsed) else {
            portError = "Enter a valid port between 1024 and 65535."
            return
        }
        portError = nil
        if settingsStore.settings.hookServerPort != parsed {
            settingsStore.settings.hookServerPort = parsed
        }
    }

    private func commitPortIfValid() {
        validatePortInput(portText)
        if portError != nil {
            portText = String(settingsStore.settings.hookServerPort)
            portError = nil
        }
    }

    private func installHooks() {
        commitPortIfValid()
        let port = queueManager.validatedPort()
        let token = settingsStore.settings.hookBearerToken
        isInstallingHooks = true
        Task { @MainActor in
            defer { isInstallingHooks = false }
            do {
                let dir = try await hookInstaller.installAllHooksAsync(
                    port: port,
                    bearerToken: token
                )
                installIsError = false
                installFeedback = hookInstaller.lastInstallMessage ?? "Installed hooks to \(dir.path)."
            } catch {
                installIsError = true
                installFeedback = "Failed to install hooks: \(error.localizedDescription)"
            }
        }
    }

    private func sendPing(for agent: AgentKind) {
        if queueManager.serverIsRunning {
            let port = queueManager.serverBoundPort > 0
                ? Int(queueManager.serverBoundPort)
                : queueManager.validatedPort()
            let token = settingsStore.settings.hookBearerToken
            Task { @MainActor in
                do {
                    try await hookInstaller.sendTestPing(
                        agent: agent,
                        interactionType: .toolPermission,
                        port: port,
                        bearerToken: token
                    )
                    installIsError = false
                    installFeedback = hookInstaller.lastInstallMessage
                } catch {
                    installIsError = true
                    installFeedback = "Test ping failed for \(agent.displayName): \(error.localizedDescription)"
                }
            }
        } else {
            queueManager.sendLocalTestPing(agent: agent, interactionType: .toolPermission)
            installIsError = false
            installFeedback = "Server stopped — dispatched local preview ping for \(agent.displayName)."
        }
    }
}
