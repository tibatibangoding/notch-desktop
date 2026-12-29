import AppKit
import Combine
import Foundation

@MainActor
public final class DiscordRPCManager: ObservableObject {
    private static let developerPortalURL = URL(string: "https://discord.com/developers/applications")!
    private static let webFallbackURL = URL(string: "https://discord.com/app")!
    private static let desktopBundleIdentifiers = [
        "com.hnc.Discord",
        "com.hnc.DiscordPTB",
        "com.hnc.DiscordCanary"
    ]
    public nonisolated static let oauthScopes = ["rpc", "rpc.voice.read", "rpc.voice.write"]
    private static let voiceStateEvents = [
        "VOICE_STATE_CREATE",
        "VOICE_STATE_UPDATE",
        "VOICE_STATE_DELETE"
    ]
    private static let autoConnectCooldownSeconds: TimeInterval = 15.0
    private static let voiceChannelCacheTTL: TimeInterval = 300.0

    @Published public private(set) var connectionState: DiscordRPCConnectionState = .disconnected
    @Published public private(set) var rpcStatus: DiscordRPCStatus? = nil
    @Published public private(set) var currentUser: DiscordUserProfile? = nil
    @Published public private(set) var voiceState: DiscordVoiceState = .disconnected
    @Published public var lastError: String? = nil
    @Published public private(set) var isBusy: Bool = false

    private let appState: AppState
    private let settingsStore: SettingsStore
    private let rpcClient = DiscordRPCClient()

    private var subscribedChannelId: String? = nil
    private var activeTask: Task<Void, Never>? = nil
    private var connectTaskId: UUID? = nil
    private var voiceRefreshTask: Task<Void, Never>? = nil
    private var voiceRefreshGeneration: UInt64 = 0
    private var pendingVoiceRefreshSyncsSubscriptions: Bool = false
    private var lastAutoConnectAttemptAt: Date? = nil
    private var guildNameCache: [String: String] = [:]
    private var voiceChannelIdsByGuildId: [String: (ids: Set<String>, fetchedAt: Date)] = [:]

    public init(appState: AppState, settingsStore: SettingsStore) {
        self.appState = appState
        self.settingsStore = settingsStore
        probeDesktopRPC()
    }

    // MARK: - Computed Helpers

    public nonisolated static func authorizeArguments(
        clientId: String,
        scopes: [String]
    ) -> [String: Any] {
        [
            "client_id": clientId,
            "scopes": scopes
        ]
    }

    public nonisolated static func selectVoiceChannelArguments(
        channelId: String?,
        force: Bool = true
    ) -> [String: Any] {
        if let channelId = channelId {
            return [
                "channel_id": channelId,
                "force": force
            ]
        }
        return ["channel_id": NSNull()]
    }

    public var hasCredentialsConfigured: Bool {
        let clientId = settingsStore.settings.discordClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = settingsStore.settings.discordClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        return !clientId.isEmpty && !clientSecret.isEmpty
    }

    public var hasSavedToken: Bool {
        let access = settingsStore.settings.discordAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let refresh = settingsStore.settings.discordRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return !access.isEmpty || !refresh.isEmpty
    }

    // MARK: - Public Actions

    public func probeDesktopRPC() {
        Task { [weak self] in
            guard let self = self else { return }
            let status = await self.rpcClient.probe()
            self.rpcStatus = status
            if !status.isDesktopAppAvailable && self.connectionState == .disconnected {
                self.connectionState = .desktopNotRunning
            } else if status.isDesktopAppAvailable && self.connectionState == .desktopNotRunning {
                self.connectionState = self.hasCredentialsConfigured ? .disconnected : .needsConfiguration
            }
        }
    }

    public func autoConnectIfEligible() {
        guard !isBusy else { return }
        guard connectionState == .disconnected || connectionState == .desktopNotRunning else { return }
        guard hasCredentialsConfigured, hasSavedToken else { return }

        let now = Date()
        if let lastAttempt = lastAutoConnectAttemptAt,
           now.timeIntervalSince(lastAttempt) < Self.autoConnectCooldownSeconds {
            return
        }

        lastAutoConnectAttemptAt = now
        startConnectTask(allowInteractiveAuthorize: false)
    }

    public func connectAndAuthorize() {
        guard !isBusy else { return }
        lastAutoConnectAttemptAt = Date()
        startConnectTask(allowInteractiveAuthorize: true)
    }

    private func startConnectTask(allowInteractiveAuthorize: Bool) {
        activeTask?.cancel()
        let taskId = UUID()
        connectTaskId = taskId
        activeTask = Task { [weak self] in
            await self?.runConnectFlow(allowInteractiveAuthorize: allowInteractiveAuthorize, taskId: taskId)
        }
    }

    public func disconnect() {
        activeTask?.cancel()
        activeTask = nil
        connectTaskId = nil
        resetSessionState()
        lastAutoConnectAttemptAt = Date()
        isBusy = false
        voiceState = .disconnected
        currentUser = nil
        connectionState = .disconnected

        Task { [rpcClient] in
            await rpcClient.setEventHandler(nil)
            await rpcClient.closeConnection()
        }
    }

    public func fetchVoiceChannelIds(forGuildId guildId: String) async -> Set<String> {
        let normalizedGuildId = guildId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connectionState == .connected,
              !normalizedGuildId.isEmpty,
              normalizedGuildId != "@me" else {
            return []
        }

        if let cached = voiceChannelIdsByGuildId[normalizedGuildId],
           Date().timeIntervalSince(cached.fetchedAt) < Self.voiceChannelCacheTTL {
            return cached.ids
        }

        do {
            let response = try await sendRPC(
                cmd: "GET_CHANNELS",
                args: ["guild_id": normalizedGuildId],
                timeoutSeconds: 8.0
            )
            guard connectionState == .connected else { return [] }
            let data = (response["data"] as? [String: Any]) ?? [:]
            let voiceIds = Set(DiscordRPCClient.parseVoiceChannelIds(from: data))
            voiceChannelIdsByGuildId[normalizedGuildId] = (ids: voiceIds, fetchedAt: Date())
            return voiceIds
        } catch {
            return []
        }
    }

    public func joinVoiceChannel(id channelId: String) {
        let normalizedId = channelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connectionState == .connected, !normalizedId.isEmpty else { return }
        if voiceState.isConnected && voiceState.channelId == normalizedId {
            return
        }

        Task { [weak self] in
            guard let self = self else { return }
            do {
                _ = try await self.sendRPC(
                    cmd: "SELECT_VOICE_CHANNEL",
                    args: Self.selectVoiceChannelArguments(channelId: normalizedId, force: true)
                )
                self.lastError = nil
                self.scheduleVoiceStateRefresh(syncSubscriptions: true)
            } catch {
                self.lastError = "Failed to join voice channel: \(error.localizedDescription)"
            }
        }
    }

    public func toggleMute() {
        guard connectionState == .connected else { return }
        let previousMute = voiceState.isMuted
        let targetMute = !previousMute
        voiceState = copyVoiceState(voiceState, isMuted: targetMute)

        Task { [weak self] in
            guard let self = self else { return }
            do {
                let response = try await self.sendRPC(
                    cmd: "SET_VOICE_SETTINGS",
                    args: ["mute": targetMute]
                )
                if let data = response["data"] as? [String: Any],
                   let parsed = DiscordRPCClient.parseVoiceSettings(from: data) {
                    self.applyVoiceSettings(parsed)
                }
            } catch {
                self.voiceState = self.copyVoiceState(self.voiceState, isMuted: previousMute)
                self.lastError = "Failed to toggle mute: \(error.localizedDescription)"
            }
        }
    }

    public func toggleDeafen() {
        guard connectionState == .connected else { return }
        let previousDeaf = voiceState.isDeafened
        let targetDeafen = !previousDeaf
        voiceState = copyVoiceState(voiceState, isDeafened: targetDeafen)

        Task { [weak self] in
            guard let self = self else { return }
            do {
                let response = try await self.sendRPC(
                    cmd: "SET_VOICE_SETTINGS",
                    args: ["deaf": targetDeafen]
                )
                if let data = response["data"] as? [String: Any],
                   let parsed = DiscordRPCClient.parseVoiceSettings(from: data) {
                    self.applyVoiceSettings(parsed)
                }
            } catch {
                self.voiceState = self.copyVoiceState(self.voiceState, isDeafened: previousDeaf)
                self.lastError = "Failed to toggle deafen: \(error.localizedDescription)"
            }
        }
    }

    public func disconnectVoice() {
        guard connectionState == .connected, voiceState.isConnected else { return }

        Task { [weak self] in
            guard let self = self else { return }
            do {
                _ = try await self.sendRPC(
                    cmd: "SELECT_VOICE_CHANNEL",
                    args: Self.selectVoiceChannelArguments(channelId: nil)
                )
                self.lastError = nil
                self.scheduleVoiceStateRefresh(syncSubscriptions: true)
            } catch {
                self.lastError = "Failed to disconnect from voice: \(error.localizedDescription)"
                self.scheduleVoiceStateRefresh(syncSubscriptions: true)
            }
        }
    }

    public func openDiscordDesktopApp() {
        let workspace = NSWorkspace.shared
        for bundleID in Self.desktopBundleIdentifiers {
            if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                workspace.openApplication(at: appURL, configuration: configuration) { [weak self] _, error in
                    if let error = error {
                        DispatchQueue.main.async {
                            self?.lastError = "Could not open Discord Desktop: \(error.localizedDescription)"
                        }
                    }
                }
                return
            }
        }
        workspace.open(Self.webFallbackURL)
    }

    public func openDeveloperPortal() {
        NSWorkspace.shared.open(Self.developerPortalURL)
    }

    public func clearCredentialsAndDisconnect() {
        settingsStore.settings.discordAccessToken = ""
        settingsStore.settings.discordRefreshToken = ""
        guildNameCache.removeAll()
        voiceChannelIdsByGuildId.removeAll()
        lastError = nil
        disconnect()
        lastAutoConnectAttemptAt = nil
    }

    public func teardown() {
        activeTask?.cancel()
        activeTask = nil
        connectTaskId = nil
        resetSessionState()
        isBusy = false
        Task { [rpcClient] in
            await rpcClient.setEventHandler(nil)
            await rpcClient.closeConnection()
        }
    }

    // MARK: - Internal Helpers

    private func sendRPC(
        cmd: String,
        args: [String: Any] = [:],
        evt: String? = nil,
        timeoutSeconds: TimeInterval = 30.0
    ) async throws -> [String: Any] {
        let argsJSON: Data?
        if args.isEmpty {
            argsJSON = nil
        } else {
            argsJSON = try JSONSerialization.data(withJSONObject: args, options: [])
        }
        let responseData = try await rpcClient.sendRequestData(
            cmd: cmd,
            argsJSON: argsJSON,
            evt: evt,
            timeoutSeconds: timeoutSeconds
        )
        guard let parsed = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] else {
            throw DiscordRPCError.invalidResponse
        }
        return parsed
    }

    private func resetSessionState() {
        voiceRefreshTask?.cancel()
        voiceRefreshTask = nil
        voiceRefreshGeneration &+= 1
        pendingVoiceRefreshSyncsSubscriptions = false
        subscribedChannelId = nil
        voiceChannelIdsByGuildId.removeAll()
        _ = appState
    }

    // MARK: - Connection & OAuth2 Flow

    private func runConnectFlow(allowInteractiveAuthorize: Bool, taskId: UUID) async {
        let clientId = settingsStore.settings.discordClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = settingsStore.settings.discordClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawRedirect = settingsStore.settings.discordRedirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
        let redirectURI = rawRedirect.isEmpty ? "http://127.0.0.1" : rawRedirect

        guard !clientId.isEmpty, !clientSecret.isEmpty else {
            if connectTaskId == taskId {
                connectionState = .needsConfiguration
                if allowInteractiveAuthorize {
                    lastError = "Enter your Discord Client ID and Client Secret in Settings → Discord."
                }
                connectTaskId = nil
                activeTask = nil
            }
            return
        }

        if allowInteractiveAuthorize {
            lastError = nil
        }
        isBusy = true
        defer {
            if connectTaskId == taskId {
                isBusy = false
                connectTaskId = nil
                activeTask = nil
            }
        }

        let status = await rpcClient.probe()
        guard !Task.isCancelled, connectTaskId == taskId else { return }
        rpcStatus = status
        guard status.isDesktopAppAvailable else {
            connectionState = .desktopNotRunning
            if allowInteractiveAuthorize {
                lastError = DiscordRPCError.socketNotFound.localizedDescription
            }
            return
        }

        connectionState = .connecting
        await rpcClient.setEventHandler { [weak self] event in
            DispatchQueue.main.async {
                self?.handleIPCEvent(event)
            }
        }

        do {
            let readyUser = try await rpcClient.connect(clientId: clientId)
            guard !Task.isCancelled, connectTaskId == taskId else { return }
            if let readyUser = readyUser {
                currentUser = readyUser
            }

            let authedUser = try await authenticateOrAuthorize(
                clientId: clientId,
                clientSecret: clientSecret,
                redirectURI: redirectURI,
                allowInteractiveAuthorize: allowInteractiveAuthorize
            )

            guard !Task.isCancelled, connectTaskId == taskId else { return }

            if let authedUser = authedUser {
                currentUser = authedUser
            }

            guard authedUser != nil else {
                // Silent auto-connect found no valid saved token; disconnect quietly without prompting.
                await rpcClient.setEventHandler(nil)
                await rpcClient.closeConnection()
                connectionState = .disconnected
                return
            }

            connectionState = .connected
            lastError = nil

            await subscribeCoreEvents()
            scheduleVoiceStateRefresh(syncSubscriptions: true)
        } catch is CancellationError {
            return
        } catch {
            guard connectTaskId == taskId else { return }
            await rpcClient.setEventHandler(nil)
            await rpcClient.closeConnection()
            resetSessionState()
            voiceState = .disconnected

            if case DiscordRPCError.socketNotFound = error {
                connectionState = .desktopNotRunning
            } else {
                connectionState = allowInteractiveAuthorize ? .error(error.localizedDescription) : .disconnected
            }
            if allowInteractiveAuthorize {
                lastError = error.localizedDescription
            }
        }
    }

    private func authenticateOrAuthorize(
        clientId: String,
        clientSecret: String,
        redirectURI: String,
        allowInteractiveAuthorize: Bool
    ) async throws -> DiscordUserProfile? {
        let savedAccess = settingsStore.settings.discordAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !savedAccess.isEmpty {
            do {
                let authResponse = try await sendRPC(
                    cmd: "AUTHENTICATE",
                    args: ["access_token": savedAccess]
                )
                return DiscordRPCClient.parseReadyUser(from: authResponse) ?? currentUser ?? fallbackUserProfile()
            } catch {
                // Token may be expired or revoked; fall through to refresh or authorize.
            }
        }

        let savedRefresh = settingsStore.settings.discordRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !savedRefresh.isEmpty {
            do {
                let refreshed = try await DiscordRPCClient.refreshAccessToken(
                    refreshToken: savedRefresh,
                    clientId: clientId,
                    clientSecret: clientSecret
                )
                settingsStore.settings.discordAccessToken = refreshed.accessToken
                if let newRefresh = refreshed.refreshToken {
                    settingsStore.settings.discordRefreshToken = newRefresh
                }
                let authResponse = try await sendRPC(
                    cmd: "AUTHENTICATE",
                    args: ["access_token": refreshed.accessToken]
                )
                return DiscordRPCClient.parseReadyUser(from: authResponse) ?? currentUser ?? fallbackUserProfile()
            } catch {
                // Refresh failed; fall through to interactive authorize if allowed.
            }
        }

        guard allowInteractiveAuthorize else {
            return nil
        }

        connectionState = .authorizing
        let authorizeResponse = try await sendRPC(
            cmd: "AUTHORIZE",
            args: Self.authorizeArguments(clientId: clientId, scopes: Self.oauthScopes),
            timeoutSeconds: 90.0
        )

        guard let data = authorizeResponse["data"] as? [String: Any],
              let code = data["code"] as? String,
              !code.isEmpty else {
            throw DiscordRPCError.oauthFailed("Discord did not return an authorization code.")
        }

        connectionState = .connecting
        let tokens = try await DiscordRPCClient.exchangeAuthorizationCode(
            code: code,
            clientId: clientId,
            clientSecret: clientSecret,
            redirectURI: redirectURI
        )

        settingsStore.settings.discordAccessToken = tokens.accessToken
        if let refresh = tokens.refreshToken {
            settingsStore.settings.discordRefreshToken = refresh
        }

        let authResponse = try await sendRPC(
            cmd: "AUTHENTICATE",
            args: ["access_token": tokens.accessToken]
        )
        return DiscordRPCClient.parseReadyUser(from: authResponse) ?? currentUser ?? fallbackUserProfile()
    }

    private func fallbackUserProfile() -> DiscordUserProfile {
        DiscordUserProfile(id: "unknown", username: "discord", displayName: "Discord User")
    }

    // MARK: - Event Subscriptions & Coalesced Voice Refresh

    private func subscribeCoreEvents() async {
        for eventName in ["VOICE_SETTINGS_UPDATE", "VOICE_CHANNEL_SELECT"] {
            _ = try? await sendRPC(
                cmd: "SUBSCRIBE",
                args: [:],
                evt: eventName
            )
        }
    }

    private func syncChannelSubscriptions(to channelId: String?) async {
        if subscribedChannelId == channelId {
            return
        }

        if let oldChannelId = subscribedChannelId {
            for eventName in Self.voiceStateEvents {
                _ = try? await sendRPC(
                    cmd: "UNSUBSCRIBE",
                    args: ["channel_id": oldChannelId],
                    evt: eventName
                )
            }
        }

        subscribedChannelId = channelId

        if let newChannelId = channelId {
            for eventName in Self.voiceStateEvents {
                _ = try? await sendRPC(
                    cmd: "SUBSCRIBE",
                    args: ["channel_id": newChannelId],
                    evt: eventName
                )
            }
        }
    }

    private func scheduleVoiceStateRefresh(syncSubscriptions: Bool) {
        guard connectionState == .connected else { return }
        if syncSubscriptions {
            pendingVoiceRefreshSyncsSubscriptions = true
        }
        voiceRefreshTask?.cancel()
        voiceRefreshGeneration &+= 1
        let generation = voiceRefreshGeneration
        let shouldSync = pendingVoiceRefreshSyncsSubscriptions

        voiceRefreshTask = Task { [weak self] in
            guard let self = self else { return }
            await self.fetchAndApplyVoiceState(syncSubscriptions: shouldSync, generation: generation)
        }
    }

    private func fetchAndApplyVoiceState(syncSubscriptions: Bool, generation: UInt64) async {
        guard !Task.isCancelled, connectionState == .connected, generation == voiceRefreshGeneration else {
            return
        }

        var parsedSettings: (isMuted: Bool, isDeafened: Bool, inputVolume: Double, outputVolume: Double)? = nil
        if let settingsResponse = try? await sendRPC(cmd: "GET_VOICE_SETTINGS"),
           let data = settingsResponse["data"] as? [String: Any] {
            parsedSettings = DiscordRPCClient.parseVoiceSettings(from: data)
        }

        guard !Task.isCancelled, connectionState == .connected, generation == voiceRefreshGeneration else {
            return
        }

        var nextState = voiceState
        if let channelResponse = try? await sendRPC(cmd: "GET_SELECTED_VOICE_CHANNEL") {
            if let data = channelResponse["data"] as? [String: Any] {
                nextState = DiscordRPCClient.parseSelectedVoiceChannel(from: data)
            } else {
                nextState = .disconnected
            }
        }

        guard !Task.isCancelled, connectionState == .connected, generation == voiceRefreshGeneration else {
            return
        }

        if let settings = parsedSettings {
            nextState = DiscordVoiceState(
                isConnected: nextState.isConnected,
                channelName: nextState.channelName,
                guildName: nextState.guildName,
                isMuted: settings.isMuted,
                isDeafened: settings.isDeafened,
                channelId: nextState.channelId,
                guildId: nextState.guildId,
                participants: nextState.participants,
                inputVolume: settings.inputVolume,
                outputVolume: settings.outputVolume
            )
        }

        if let guildId = nextState.guildId, nextState.guildName == nil {
            if let cached = guildNameCache[guildId] {
                nextState = copyVoiceState(nextState, guildName: cached)
            } else if let guildResponse = try? await sendRPC(
                cmd: "GET_GUILD",
                args: ["guild_id": guildId, "timeout": 3]
            ),
            let guildData = guildResponse["data"] as? [String: Any],
            let name = guildData["name"] as? String,
            !name.isEmpty {
                guildNameCache[guildId] = name
                nextState = copyVoiceState(nextState, guildName: name)
            }
        }

        guard !Task.isCancelled, connectionState == .connected, generation == voiceRefreshGeneration else {
            return
        }

        voiceState = nextState
        if syncSubscriptions {
            pendingVoiceRefreshSyncsSubscriptions = false
            await syncChannelSubscriptions(to: nextState.channelId)
        }
        if generation == voiceRefreshGeneration {
            voiceRefreshTask = nil
        }
    }

    // MARK: - IPC Event Handling

    private func handleIPCEvent(_ event: DiscordIPCEvent) {
        switch event {
        case .disconnected(let reason):
            resetSessionState()
            voiceState = .disconnected
            currentUser = nil
            if connectionState != .disconnected {
                if let reason = reason, !reason.isEmpty {
                    connectionState = .error(reason)
                    lastError = reason
                } else {
                    connectionState = .disconnected
                }
            }
            probeDesktopRPC()

        case .frame(_, let evt, let dataJSON):
            guard let evt = evt else { return }
            let dataDict: [String: Any]?
            if let dataJSON = dataJSON {
                dataDict = try? JSONSerialization.jsonObject(with: dataJSON) as? [String: Any]
            } else {
                dataDict = nil
            }

            switch evt {
            case "VOICE_SETTINGS_UPDATE":
                if let dataDict = dataDict,
                   let parsed = DiscordRPCClient.parseVoiceSettings(from: dataDict) {
                    applyVoiceSettings(parsed)
                }

            case "VOICE_CHANNEL_SELECT":
                scheduleVoiceStateRefresh(syncSubscriptions: true)

            case "VOICE_STATE_CREATE", "VOICE_STATE_UPDATE", "VOICE_STATE_DELETE":
                scheduleVoiceStateRefresh(syncSubscriptions: false)

            default:
                break
            }
        }
    }

    private func applyVoiceSettings(
        _ parsed: (isMuted: Bool, isDeafened: Bool, inputVolume: Double, outputVolume: Double)
    ) {
        voiceState = DiscordVoiceState(
            isConnected: voiceState.isConnected,
            channelName: voiceState.channelName,
            guildName: voiceState.guildName,
            isMuted: parsed.isMuted,
            isDeafened: parsed.isDeafened,
            channelId: voiceState.channelId,
            guildId: voiceState.guildId,
            participants: voiceState.participants,
            inputVolume: parsed.inputVolume,
            outputVolume: parsed.outputVolume
        )
    }

    private func copyVoiceState(
        _ state: DiscordVoiceState,
        guildName: String? = nil,
        isMuted: Bool? = nil,
        isDeafened: Bool? = nil
    ) -> DiscordVoiceState {
        DiscordVoiceState(
            isConnected: state.isConnected,
            channelName: state.channelName,
            guildName: guildName ?? state.guildName,
            isMuted: isMuted ?? state.isMuted,
            isDeafened: isDeafened ?? state.isDeafened,
            channelId: state.channelId,
            guildId: state.guildId,
            participants: state.participants,
            inputVolume: state.inputVolume,
            outputVolume: state.outputVolume
        )
    }
}
