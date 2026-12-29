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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSectionCard(
                "Local Hook Server",
                footer: "Listens strictly on loopback (127.0.0.1). Restart the server after changing the port or bearer token."
            ) {
                HStack(spacing: 10) {
                    Text("Status")
                        .font(.system(size: 13, weight: .medium))

                    if queueManager.serverIsRunning {
                        SettingsStatusBadge(
                            text: "Running (127.0.0.1:\(queueManager.serverBoundPort))",
                            color: NotchTheme.successGreen
                        )
                    } else {
                        SettingsStatusBadge(
                            text: "Stopped",
                            color: NotchTheme.dangerRed
                        )
                    }

                    Spacer()

                    Button("Restart Server") {
                        commitPortIfValid()
                        queueManager.restartServer()
                    }
                    .buttonStyle(.bordered)
                }

                if let serverError = queueManager.lastServerError, !serverError.isEmpty {
                    Text(serverError)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(NotchTheme.dangerRed)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                HStack(spacing: 10) {
                    Text("Server Port")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text("127.0.0.1:")
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundColor(.secondary)

                    TextField("7842", text: $portText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .frame(width: 78)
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

                if let portError = portError {
                    Text(portError)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(NotchTheme.dangerRed)
                }

                Divider()

                HStack(spacing: 8) {
                    Text("Bearer Token")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Group {
                        if showBearerToken {
                            TextField("Optional token", text: $settingsStore.settings.hookBearerToken)
                        } else {
                            SecureField("Optional token", text: $settingsStore.settings.hookBearerToken)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .frame(width: 220)

                    Button {
                        showBearerToken.toggle()
                    } label: {
                        Image(systemName: showBearerToken ? "eye.slash" : "eye")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .help(showBearerToken ? "Hide token" : "Show token")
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
                            Text("One-Click Install Hooks")
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Spacer()

                    Button {
                        queueManager.clearSessionAllowRules()
                        sessionRuleCleared = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            sessionRuleCleared = false
                        }
                    } label: {
                        Text(sessionRuleCleared ? "Session Rules Cleared" : "Clear Always-Allow Session Rules")
                    }
                    .buttonStyle(.bordered)
                }

                if let feedback = installFeedback ?? hookInstaller.lastInstallMessage, !feedback.isEmpty {
                    Text(feedback)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(installIsError ? NotchTheme.dangerRed : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsSectionCard("Enabled Agents") {
                VStack(spacing: 8) {
                    ForEach(Array(AgentKind.allCases.enumerated()), id: \.element.id) { index, agent in
                        agentRow(for: agent)
                        if index < AgentKind.allCases.count - 1 {
                            Divider()
                        }
                    }
                }
            }
        }
        .onAppear {
            portText = String(settingsStore.settings.hookServerPort)
        }
    }

    private func agentRow(for agent: AgentKind) -> some View {
        let isCopied = copiedAgent == agent
        return HStack(spacing: 10) {
            Circle()
                .fill(Color(hex: agent.accentHex))
                .frame(width: 8, height: 8)

            Image(systemName: agent.iconName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color(hex: agent.accentHex))
                .frame(width: 18)

            Text(agent.displayName)
                .font(.system(size: 13, weight: .medium))

            Spacer()

            Button(isCopied ? "Copied" : "Copy Config") {
                hookInstaller.copyConfig(
                    for: agent,
                    port: settingsStore.settings.hookServerPort,
                    bearerToken: settingsStore.settings.hookBearerToken
                )
                copiedAgent = agent
                installIsError = false
                installFeedback = hookInstaller.lastInstallMessage
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    if copiedAgent == agent {
                        copiedAgent = nil
                    }
                }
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
        do {
            let dir = try hookInstaller.installAllHooks(
                port: settingsStore.settings.hookServerPort,
                bearerToken: settingsStore.settings.hookBearerToken
            )
            installIsError = false
            installFeedback = hookInstaller.lastInstallMessage ?? "Installed hooks to \(dir.path)."
        } catch {
            installIsError = true
            installFeedback = "Failed to install hooks: \(error.localizedDescription)"
        }
    }

    private func sendPing(for agent: AgentKind) {
        if queueManager.serverIsRunning {
            let port = Int(queueManager.serverBoundPort > 0 ? queueManager.serverBoundPort : UInt16(settingsStore.settings.hookServerPort))
            let token = settingsStore.settings.hookBearerToken
            Task {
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
                    queueManager.sendLocalTestPing(agent: agent, interactionType: .toolPermission)
                    installIsError = false
                    installFeedback = "Dispatched local test ping for \(agent.displayName)."
                }
            }
        } else {
            queueManager.sendLocalTestPing(agent: agent, interactionType: .toolPermission)
            installIsError = false
            installFeedback = "Dispatched local test ping for \(agent.displayName)."
        }
    }
}
