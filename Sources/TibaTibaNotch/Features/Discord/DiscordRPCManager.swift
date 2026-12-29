import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import Foundation

@MainActor
public final class DiscordRPCManager: ObservableObject {
    private static let developerPortalURL = URL(string: "https://discord.com/developers/applications")!
    private static let webFallbackURL = URL(string: "https://discord.com/app")!
    public nonisolated static let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    private static let desktopBundleIdentifiers = [
        "com.hnc.Discord",
        "com.hnc.DiscordPTB",
        "com.hnc.DiscordCanary"
    ]
    public nonisolated static let oauthScopes = ["rpc", "rpc.voice.read", "rpc.voice.write", "messages.read", "rpc.notifications.read"]
    private static let messageWithoutNotifScopes = ["rpc", "rpc.voice.read", "rpc.voice.write", "messages.read"]
    private static let voiceOnlyScopes = ["rpc", "rpc.voice.read", "rpc.voice.write"]
    private static let maxCachedMessages = 50
    private static let voiceStateEvents = [
        "VOICE_STATE_CREATE",
        "VOICE_STATE_UPDATE",
        "VOICE_STATE_DELETE"
    ]
    private static let messageEvents = [
        "MESSAGE_CREATE",
        "MESSAGE_UPDATE",
        "MESSAGE_DELETE"
    ]
    private static let maxCachedAvatars = 100
    private static let maxCachedAttachmentImages = 40
    private static let maxAttachmentImageBytes = 12 * 1024 * 1024
    private static let mentionCacheDefaultsKey = "TibaTibaNotch.DiscordMentionCache.v2"
    private static let legacyMentionCacheDefaultsKey = "TibaTibaNotch.DiscordMentionCache.v1"
    private static let discoveredChannelsDefaultsKey = "TibaTibaNotch.DiscordDiscoveredChannels.v1"
    private static let maxCachedGuildMentions = 30
    private static let maxMentionsPerGuild = 150
    private static let maxCachedDiscoveryGuilds = 30
    private static let maxDiscoveredThreadsPerGuild = 40
    private static let maxDiscoveredChannelsPerGuild = 20

    private static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private struct PersistedMentionCache: Codable {
        var byGuild: [String: [DiscordMentionCandidate]]
    }

    private struct PersistedGuildDiscovery: Codable {
        var threads: [DiscordChannelSummary]
        var channels: [DiscordChannelSummary]
    }

    private struct PersistedDiscoveredChannels: Codable {
        var byGuild: [String: PersistedGuildDiscovery]
    }

    @Published public private(set) var connectionState: DiscordRPCConnectionState = .disconnected
    @Published public private(set) var rpcStatus: DiscordRPCStatus? = nil
    @Published public private(set) var currentUser: DiscordUserProfile? = nil
    @Published public private(set) var voiceState: DiscordVoiceState = .disconnected
    @Published public private(set) var guilds: [DiscordGuildSummary] = []
    @Published public var selectedGuildId: String? = nil
    @Published public private(set) var channels: [DiscordChannelSummary] = []
    @Published public private(set) var channelSections: [DiscordChannelSection] = []
    @Published public private(set) var threadsByParentId: [String: [DiscordChannelSummary]] = [:]
    @Published public var selectedChannelId: String? = nil
    @Published public private(set) var messages: [DiscordMessageItem] = []
    @Published public private(set) var mentionCandidates: [DiscordMentionCandidate] = []
    @Published public private(set) var guildIcons: [String: NSImage] = [:]
    @Published public private(set) var userAvatars: [String: NSImage] = [:]
    @Published public private(set) var attachmentImages: [String: NSImage] = [:]
    @Published public private(set) var grantedScopes: Set<String> = []
    @Published public private(set) var isLoadingChannels: Bool = false
    @Published public private(set) var isLoadingMessages: Bool = false
    @Published public private(set) var needsMessageScopeReauth: Bool = false
    @Published public private(set) var needsNotificationScopeReauth: Bool = false
    @Published public private(set) var unreadCountByChannelId: [String: Int] = [:]
    @Published public private(set) var unreadCountByGuildId: [String: Int] = [:]
    @Published public private(set) var mentionCountByChannelId: [String: Int] = [:]
    @Published public private(set) var mentionCountByGuildId: [String: Int] = [:]
    @Published public var isSidebarCollapsed: Bool = false
    @Published public var lastError: String? = nil
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var isSendingMessage: Bool = false
    @Published public private(set) var hasAccessibilityPermission: Bool = AXIsProcessTrusted()
    @Published public var statusNotice: String? = nil

    public var voiceOnlySessionMode: Bool = false

    private let appState: AppState
    private let settingsStore: SettingsStore
    private let rpcClient = DiscordRPCClient()

    private var subscribedChannelId: String? = nil
    private var subscribedMessageChannelId: String? = nil
    private var activeTask: Task<Void, Never>? = nil
    private var channelsTask: Task<Void, Never>? = nil
    private var messagesTask: Task<Void, Never>? = nil
    private var guildIconsTask: Task<Void, Never>? = nil
    private var guildMemberHarvestTask: Task<Void, Never>? = nil
    private var mentionCacheSaveTask: Task<Void, Never>? = nil
    private var discoveredChannelsSaveTask: Task<Void, Never>? = nil
    private var accessibilityWatchTask: Task<Void, Never>? = nil
    private var avatarTasks: [String: Task<Void, Never>] = [:]
    private var avatarOrder: [String] = []
    private var attachmentImageTasks: [String: Task<Void, Never>] = [:]
    private var attachmentOrder: [String] = []
    private var hasAttemptedAutoConnect: Bool = false
    private var guildNameCache: [String: String] = [:]
    private var channelToGuildId: [String: String] = [:]
    private var voiceChannelIdsByGuildId: [String: Set<String>] = [:]
    private var countedUnreadMessageIds: Set<String> = []
    private var countedUnreadMessageOrder: [String] = []
    private var guildChannelCache: [String: (channels: [DiscordChannelSummary], sections: [DiscordChannelSection], threadsByParentId: [String: [DiscordChannelSummary]], categories: [DiscordChannelSummary])] = [:]
    private var discoveredThreadsByGuildId: [String: [DiscordChannelSummary]] = [:]
    private var discoveredChannelsByGuildId: [String: [DiscordChannelSummary]] = [:]
    private var mentionCandidatesByGuildId: [String: [DiscordMentionCandidate]] = [:]
    private var harvestedGuildIds: Set<String> = []

    public init(appState: AppState, settingsStore: SettingsStore) {
        self.appState = appState
        self.settingsStore = settingsStore
        loadPersistedMentionCache()
        loadPersistedDiscoveredChannels()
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

    public nonisolated static func normalizedOutgoingMessage(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.count > 2000 {
            return String(trimmed.prefix(2000))
        }
        return trimmed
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

    public func channel(withId id: String) -> DiscordChannelSummary? {
        if let match = channels.first(where: { $0.id == id }) {
            return match
        }
        for group in threadsByParentId.values {
            if let match = group.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    public func parentChannel(for thread: DiscordChannelSummary) -> DiscordChannelSummary? {
        guard thread.isThread, let parentId = thread.parentId else {
            return nil
        }
        return channels.first { $0.id == parentId }
    }

    public func unreadCount(forChannelId channelId: String) -> Int {
        unreadCountByChannelId[channelId] ?? 0
    }

    public func unreadCount(forGuildId guildId: String) -> Int {
        unreadCountByGuildId[guildId] ?? 0
    }

    public func mentionCount(forChannelId channelId: String) -> Int {
        mentionCountByChannelId[channelId] ?? 0
    }

    public func mentionCount(forGuildId guildId: String) -> Int {
        mentionCountByGuildId[guildId] ?? 0
    }

    public func firstMentionedChannel(inGuildId guildId: String) -> DiscordChannelSummary? {
        guard !guildId.isEmpty else { return nil }
        var bestMatch: DiscordChannelSummary? = nil
        var bestCount = 0

        for (channelId, count) in mentionCountByChannelId where count > 0 {
            if let mappedGuildId = channelToGuildId[channelId], mappedGuildId != guildId {
                continue
            }
            guard let match = resolvedChannelSummary(withId: channelId, inGuildId: guildId) else {
                continue
            }
            if count > bestCount || (count == bestCount && (bestMatch == nil || match.id < bestMatch!.id)) {
                bestCount = count
                bestMatch = match
            }
        }
        return bestMatch
    }

    private func resolvedChannelSummary(
        withId channelId: String,
        inGuildId guildId: String
    ) -> DiscordChannelSummary? {
        if guildId == selectedGuildId, let live = channel(withId: channelId) {
            return live
        }
        if let cached = guildChannelCache[guildId] {
            if let match = cached.channels.first(where: { $0.id == channelId }) {
                return match
            }
            for group in cached.threadsByParentId.values {
                if let match = group.first(where: { $0.id == channelId }) {
                    return match
                }
            }
        }
        if let thread = discoveredThreadsByGuildId[guildId]?.first(where: { $0.id == channelId }) {
            return thread
        }
        if let extra = discoveredChannelsByGuildId[guildId]?.first(where: { $0.id == channelId }) {
            return extra
        }
        return nil
    }

    public func markChannelAsRead(_ channelId: String) {
        let removedUnread = unreadCountByChannelId.removeValue(forKey: channelId) != nil
        let removedMention = mentionCountByChannelId.removeValue(forKey: channelId) != nil
        guard removedUnread || removedMention else {
            return
        }
        recomputeUnreadSummaries()
    }

    public func markActiveChannelAsRead() {
        if let activeId = selectedChannelId {
            markChannelAsRead(activeId)
        }
    }

    private func recomputeUnreadSummaries() {
        var unreadByGuild: [String: Int] = [:]
        for (channelId, count) in unreadCountByChannelId where count > 0 {
            if let guildId = channelToGuildId[channelId] ?? channel(withId: channelId)?.guildId,
               !guildId.isEmpty {
                unreadByGuild[guildId, default: 0] += count
            }
        }
        var mentionsByGuild: [String: Int] = [:]
        for (channelId, count) in mentionCountByChannelId where count > 0 {
            if let guildId = channelToGuildId[channelId] ?? channel(withId: channelId)?.guildId,
               !guildId.isEmpty {
                mentionsByGuild[guildId, default: 0] += count
            }
        }
        unreadCountByGuildId = unreadByGuild
        mentionCountByGuildId = mentionsByGuild
        appState.discordUnreadCount = unreadCountByChannelId.values.reduce(0, +)
        appState.discordMentionCount = mentionCountByChannelId.values.reduce(0, +)
    }

    private func recordUnreadMessage(
        channelId: String,
        guildId: String?,
        messageId: String? = nil,
        isMention: Bool = false
    ) {
        if let guildId = guildId, !guildId.isEmpty {
            channelToGuildId[channelId] = guildId
        }
        if appState.notchState == .expandedDiscord && appState.selectedTab == .discord && selectedChannelId == channelId {
            return
        }
        if let messageId = messageId, !messageId.isEmpty {
            guard countedUnreadMessageIds.insert(messageId).inserted else {
                return
            }
            countedUnreadMessageOrder.append(messageId)
            if countedUnreadMessageOrder.count > 200 {
                let evicted = countedUnreadMessageOrder.removeFirst()
                countedUnreadMessageIds.remove(evicted)
            }
        }
        unreadCountByChannelId[channelId, default: 0] += 1
        if isMention {
            mentionCountByChannelId[channelId, default: 0] += 1
        }
        recomputeUnreadSummaries()
    }

    private func registerChannelToGuildMappings(
        channels: [DiscordChannelSummary],
        threadsByParentId: [String: [DiscordChannelSummary]],
        fallbackGuildId: String
    ) {
        for channel in channels {
            let resolvedGuildId = (channel.guildId?.isEmpty == false) ? channel.guildId! : fallbackGuildId
            if !resolvedGuildId.isEmpty {
                channelToGuildId[channel.id] = resolvedGuildId
            }
        }
        for group in threadsByParentId.values {
            for thread in group {
                let resolvedGuildId = (thread.guildId?.isEmpty == false) ? thread.guildId! : fallbackGuildId
                if !resolvedGuildId.isEmpty {
                    channelToGuildId[thread.id] = resolvedGuildId
                }
            }
        }
        recomputeUnreadSummaries()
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
        guard !hasAttemptedAutoConnect, !isBusy else { return }
        guard connectionState == .disconnected || connectionState == .desktopNotRunning else { return }
        guard hasCredentialsConfigured, hasSavedToken else { return }

        hasAttemptedAutoConnect = true
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.runConnectFlow(allowInteractiveAuthorize: false)
        }
    }

    public func connectAndAuthorize() {
        guard !isBusy else { return }
        hasAttemptedAutoConnect = true
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.runConnectFlow(allowInteractiveAuthorize: true)
        }
    }

    public func disconnect() {
        activeTask?.cancel()
        activeTask = nil
        resetSessionState()
        unreadCountByChannelId = [:]
        unreadCountByGuildId = [:]
        mentionCountByChannelId = [:]
        mentionCountByGuildId = [:]
        channelToGuildId = [:]
        needsNotificationScopeReauth = false
        appState.discordUnreadCount = 0
        appState.discordMentionCount = 0
        isBusy = false
        voiceState = .disconnected
        currentUser = nil
        connectionState = .disconnected

        Task { [rpcClient] in
            await rpcClient.setEventHandler(nil)
            await rpcClient.closeConnection()
        }
    }

    public func refreshVoiceState() {
        guard connectionState == .connected else {
            probeDesktopRPC()
            return
        }

        Task { [weak self] in
            guard let self = self else { return }
            await self.fetchAndApplyVoiceState(syncSubscriptions: true)
            if self.guilds.isEmpty {
                await self.fetchGuildsAndSelectInitial()
            }
        }
    }

    public func selectGuild(_ guildId: String, forceRefresh: Bool = false) {
        guard connectionState == .connected else { return }
        channelsTask?.cancel()
        messagesTask?.cancel()
        guildMemberHarvestTask?.cancel()
        guildMemberHarvestTask = nil
        cancelAttachmentImageTasks()

        let previousSubscribedMessageId = subscribedMessageChannelId
        subscribedMessageChannelId = nil

        selectedGuildId = guildId
        selectedChannelId = nil
        messages = []
        isLoadingMessages = false
        syncMentionCandidatesForSelectedGuild()

        if !forceRefresh, let cached = guildChannelCache[guildId] {
            let cachedPrimary = cached.channels + cached.threadsByParentId.values.flatMap { $0 }
            let mergedSummaries = DiscordRPCClient.mergeChannelSummaries(
                primary: cachedPrimary,
                discoveredChannels: discoveredChannelsByGuildId[guildId] ?? [],
                discoveredThreads: discoveredThreadsByGuildId[guildId] ?? []
            )
            let final = DiscordRPCClient.organizeChannelSections(
                channels: mergedSummaries,
                extraCategories: cached.categories
            )
            let threadGroups = DiscordRPCClient.organizeThreadsByParent(from: mergedSummaries)
            self.guildChannelCache[guildId] = (
                channels: final.channels,
                sections: final.sections,
                threadsByParentId: threadGroups.threadsByParentId,
                categories: cached.categories
            )
            self.channels = final.channels
            self.channelSections = final.sections
            self.threadsByParentId = threadGroups.threadsByParentId
            self.registerChannelToGuildMappings(
                channels: final.channels,
                threadsByParentId: threadGroups.threadsByParentId,
                fallbackGuildId: guildId
            )
            self.isLoadingChannels = false
            let firstMessageable = final.channels.first(where: { $0.isText })
                ?? final.channels.first(where: { $0.isMessageable })
            if let oldId = previousSubscribedMessageId, oldId != firstMessageable?.id {
                Task { [weak self] in
                    await self?.unsubscribeMessageEvents(for: oldId)
                }
            }
            if let firstMessageable = firstMessageable {
                self.selectTextChannel(firstMessageable)
            }
            if !harvestedGuildIds.contains(guildId) {
                startGuildMemberHarvest(
                    guildId: guildId,
                    channels: final.channels,
                    alreadyHydratedIds: []
                )
            }
            return
        }

        channels = []
        channelSections = []
        threadsByParentId = [:]
        isLoadingChannels = true

        channelsTask = Task { [weak self] in
            guard let self = self else { return }
            if let oldId = previousSubscribedMessageId {
                await self.unsubscribeMessageEvents(for: oldId)
            }

            do {
                let response = try await self.sendRPC(
                    cmd: "GET_CHANNELS",
                    args: ["guild_id": guildId]
                )
                guard !Task.isCancelled, self.selectedGuildId == guildId else { return }
                let data = (response["data"] as? [String: Any]) ?? [:]
                let rawChannels = (data["channels"] as? [[String: Any]]) ?? []
                let rawSummaries = rawChannels.compactMap {
                    DiscordRPCClient.parseSingleChannelSummary(from: $0, fallbackGuildId: guildId)
                }
                var workingSummaries = rawSummaries
                var hydratedChannelIds: Set<String> = []
                var discoveredGuildThreads: [DiscordChannelSummary] = []
                let batchSize = 4
                let needsPositionHydration = rawSummaries.contains {
                    (!$0.isCategory && $0.position == nil) || ($0.isThread && $0.parentId == nil)
                }

                if needsPositionHydration {
                    let targetIndices = Array(
                        workingSummaries.indices
                            .filter { !workingSummaries[$0].isCategory }
                            .prefix(80)
                    )
                    var start = 0
                    while start < targetIndices.count {
                        guard !Task.isCancelled, self.selectedGuildId == guildId else { return }
                        let end = min(start + batchSize, targetIndices.count)
                        let batch = targetIndices[start..<end].map { idx in
                            (index: idx, channelId: workingSummaries[idx].id)
                        }
                        let rpcClient = self.rpcClient
                        let batchResults = await withTaskGroup(
                            of: (Int, DiscordChannelSummary?, [DiscordMentionCandidate], [DiscordChannelSummary]).self
                        ) { group in
                            for item in batch {
                                group.addTask {
                                    let fetched = await Self.fetchChannelSummaryAndMentions(
                                        client: rpcClient,
                                        channelId: item.channelId,
                                        fallbackGuildId: guildId
                                    )
                                    return (item.index, fetched.summary, fetched.candidates, fetched.threads)
                                }
                            }
                            var collected: [(Int, DiscordChannelSummary?, [DiscordMentionCandidate], [DiscordChannelSummary])] = []
                            collected.reserveCapacity(batch.count)
                            for await result in group {
                                collected.append(result)
                            }
                            return collected
                        }
                        guard !Task.isCancelled, self.selectedGuildId == guildId else { return }
                        var hydratedCandidates: [DiscordMentionCandidate] = []
                        for (index, hydrated, candidates, threads) in batchResults {
                            hydratedChannelIds.insert(workingSummaries[index].id)
                            if let hydrated = hydrated {
                                workingSummaries[index] = DiscordRPCClient.mergeHydratedChannel(
                                    base: workingSummaries[index],
                                    hydrated: hydrated
                                )
                            }
                            if !candidates.isEmpty {
                                hydratedCandidates.append(contentsOf: candidates)
                            }
                            if !threads.isEmpty {
                                discoveredGuildThreads.append(contentsOf: threads)
                            }
                        }
                        if !hydratedCandidates.isEmpty {
                            self.mergeMentionCandidates(hydratedCandidates, intoGuildId: guildId)
                        }
                        start = end
                    }
                }

                var final = DiscordRPCClient.organizeChannelSections(channels: workingSummaries)
                var hydratedCategories: [DiscordChannelSummary] = []

                if !final.missingParentIds.isEmpty {
                    let missingIds = Array(final.missingParentIds.prefix(30))
                    var catStart = 0
                    while catStart < missingIds.count {
                        guard !Task.isCancelled, self.selectedGuildId == guildId else { return }
                        let catEnd = min(catStart + batchSize, missingIds.count)
                        let catBatch = missingIds[catStart..<catEnd].enumerated().map { offset, parentId in
                            (index: catStart + offset, parentId: parentId)
                        }
                        let rpcClient = self.rpcClient
                        let batchResults = await withTaskGroup(
                            of: (Int, DiscordChannelSummary?, [DiscordMentionCandidate], [DiscordChannelSummary]).self
                        ) { group in
                            for item in catBatch {
                                group.addTask {
                                    let fetched = await Self.fetchChannelSummaryAndMentions(
                                        client: rpcClient,
                                        channelId: item.parentId,
                                        fallbackGuildId: guildId
                                    )
                                    return (item.index, fetched.summary, fetched.candidates, fetched.threads)
                                }
                            }
                            var collected: [(Int, DiscordChannelSummary?, [DiscordMentionCandidate], [DiscordChannelSummary])] = []
                            collected.reserveCapacity(catBatch.count)
                            for await result in group {
                                collected.append(result)
                            }
                            return collected
                        }
                        guard !Task.isCancelled, self.selectedGuildId == guildId else { return }
                        var catCandidates: [DiscordMentionCandidate] = []
                        for (_, summary, candidates, threads) in batchResults.sorted(by: { $0.0 < $1.0 }) {
                            if let category = summary, category.isCategory {
                                hydratedCategories.append(category)
                            }
                            if !candidates.isEmpty {
                                catCandidates.append(contentsOf: candidates)
                            }
                            if !threads.isEmpty {
                                discoveredGuildThreads.append(contentsOf: threads)
                            }
                        }
                        if !catCandidates.isEmpty {
                            self.mergeMentionCandidates(catCandidates, intoGuildId: guildId)
                        }
                        catStart = catEnd
                    }
                }

                guard !Task.isCancelled, self.selectedGuildId == guildId else { return }
                let mergedSummaries = DiscordRPCClient.mergeChannelSummaries(
                    primary: workingSummaries,
                    discoveredChannels: self.discoveredChannelsByGuildId[guildId] ?? [],
                    discoveredThreads: (self.discoveredThreadsByGuildId[guildId] ?? []) + discoveredGuildThreads
                )
                let savedCategories = mergedSummaries.filter(\.isCategory) + hydratedCategories
                final = DiscordRPCClient.organizeChannelSections(
                    channels: mergedSummaries,
                    extraCategories: hydratedCategories
                )
                let threadGroups = DiscordRPCClient.organizeThreadsByParent(from: mergedSummaries)
                self.threadsByParentId = threadGroups.threadsByParentId
                self.guildChannelCache[guildId] = (
                    channels: final.channels,
                    sections: final.sections,
                    threadsByParentId: threadGroups.threadsByParentId,
                    categories: savedCategories
                )
                self.channels = final.channels
                self.channelSections = final.sections
                self.registerChannelToGuildMappings(
                    channels: final.channels,
                    threadsByParentId: threadGroups.threadsByParentId,
                    fallbackGuildId: guildId
                )
                if !discoveredGuildThreads.isEmpty {
                    self.registerDiscoveredThreads(
                        discoveredGuildThreads,
                        guildId: guildId,
                        rebuild: false
                    )
                }
                self.isLoadingChannels = false

                if let firstMessageable = final.channels.first(where: { $0.isText })
                    ?? final.channels.first(where: { $0.isMessageable }) {
                    self.selectTextChannel(firstMessageable)
                }

                if !self.harvestedGuildIds.contains(guildId) {
                    self.startGuildMemberHarvest(
                        guildId: guildId,
                        channels: final.channels,
                        alreadyHydratedIds: hydratedChannelIds
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.selectedGuildId == guildId else { return }
                self.isLoadingChannels = false
                if Self.isMessagePermissionError(error) {
                    self.needsMessageScopeReauth = true
                } else {
                    self.lastError = "Failed to load channels: \(error.localizedDescription)"
                }
            }
        }
    }

    private func startGuildMemberHarvest(
        guildId: String,
        channels: [DiscordChannelSummary],
        alreadyHydratedIds: Set<String>
    ) {
        guildMemberHarvestTask?.cancel()
        let activeChannelId = selectedChannelId
        let voiceTargets = Array(
            channels
                .filter { $0.isVoice }
                .prefix(20)
                .map(\.id)
        )
        let textTargets = Array(
            channels
                .filter { $0.isMessageable && $0.id != activeChannelId && !alreadyHydratedIds.contains($0.id) }
                .prefix(20)
                .map(\.id)
        )
        let probeIds = voiceTargets + textTargets
        let rpcClient = self.rpcClient

        guildMemberHarvestTask = Task(priority: .utility) { [weak self] in
            guard let self = self else { return }
            defer {
                if self.selectedGuildId == guildId {
                    self.guildMemberHarvestTask = nil
                }
            }

            if let guildResponse = try? await self.sendRPC(
                cmd: "GET_GUILD",
                args: ["guild_id": guildId, "timeout": 2],
                timeoutSeconds: 8.0
            ) {
                guard !Task.isCancelled, self.connectionState == .connected, self.selectedGuildId == guildId else {
                    return
                }
                if let guildData = guildResponse["data"] as? [String: Any] {
                    let guildCandidates = DiscordRPCClient.parseGuildMentionCandidates(
                        from: guildData,
                        guildId: guildId
                    )
                    if !guildCandidates.isEmpty {
                        self.mergeMentionCandidates(guildCandidates, intoGuildId: guildId)
                    }
                }
            }

            let batchSize = 4
            var start = 0
            while start < probeIds.count {
                guard !Task.isCancelled, self.connectionState == .connected, self.selectedGuildId == guildId else {
                    return
                }
                let end = min(start + batchSize, probeIds.count)
                let batch = Array(probeIds[start..<end])
                let discovered = await withTaskGroup(
                    of: ([DiscordMentionCandidate], [DiscordChannelSummary]).self
                ) { group in
                    for channelId in batch {
                        group.addTask {
                            let fetched = await Self.fetchChannelSummaryAndMentions(
                                client: rpcClient,
                                channelId: channelId,
                                fallbackGuildId: guildId
                            )
                            return (fetched.candidates, fetched.threads)
                        }
                    }
                    var collectedCandidates: [DiscordMentionCandidate] = []
                    var collectedThreads: [DiscordChannelSummary] = []
                    for await (candidates, threads) in group {
                        if !candidates.isEmpty {
                            collectedCandidates.append(contentsOf: candidates)
                        }
                        if !threads.isEmpty {
                            collectedThreads.append(contentsOf: threads)
                        }
                    }
                    return (collectedCandidates, collectedThreads)
                }
                guard !Task.isCancelled, self.connectionState == .connected, self.selectedGuildId == guildId else {
                    return
                }
                if !discovered.0.isEmpty {
                    self.mergeMentionCandidates(discovered.0, intoGuildId: guildId)
                }
                if !discovered.1.isEmpty {
                    self.registerDiscoveredThreads(discovered.1, guildId: guildId)
                }
                start = end
            }

            guard !Task.isCancelled, self.connectionState == .connected else { return }
            self.harvestedGuildIds.insert(guildId)
        }
    }

    private nonisolated static func fetchChannelSummaryAndMentions(
        client: DiscordRPCClient,
        channelId: String,
        fallbackGuildId: String
    ) async -> (summary: DiscordChannelSummary?, candidates: [DiscordMentionCandidate], threads: [DiscordChannelSummary]) {
        guard let argsJSON = try? JSONSerialization.data(
            withJSONObject: ["channel_id": channelId],
            options: []
        ) else {
            return (summary: nil, candidates: [], threads: [])
        }
        guard let responseData = try? await client.sendRequestData(
            cmd: "GET_CHANNEL",
            argsJSON: argsJSON,
            timeoutSeconds: 2.0
        ),
              let response = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let data = response["data"] as? [String: Any] else {
            return (summary: nil, candidates: [], threads: [])
        }
        let summary = DiscordRPCClient.parseSingleChannelSummary(
            from: data,
            fallbackGuildId: fallbackGuildId
        )
        let candidates = DiscordRPCClient.parseChannelMentionCandidates(from: data)
        let threads = DiscordRPCClient.parseDiscoveredThreads(
            from: data,
            fallbackParentId: channelId,
            fallbackGuildId: summary?.guildId ?? fallbackGuildId
        )
        return (summary: summary, candidates: candidates, threads: threads)
    }

    public func selectTextChannel(_ channel: DiscordChannelSummary) {
        guard connectionState == .connected, channel.isMessageable else { return }
        messagesTask?.cancel()
        cancelAttachmentImageTasks()

        let previousSubscribedMessageId = subscribedMessageChannelId
        subscribedMessageChannelId = nil

        selectedChannelId = channel.id
        markChannelAsRead(channel.id)
        messages = []
        isLoadingMessages = true

        messagesTask = Task { [weak self] in
            guard let self = self else { return }
            if let oldId = previousSubscribedMessageId, oldId != channel.id {
                await self.unsubscribeMessageEvents(for: oldId)
            }

            await self.loadMessagesAndSubscribe(channelId: channel.id, shouldSubscribe: true)
        }
    }

    public func openThread(_ thread: DiscordChannelSummary) {
        guard connectionState == .connected, thread.isThread else { return }
        let resolvedGuildId = (thread.guildId?.isEmpty == false ? thread.guildId : nil)
            ?? thread.parentId.flatMap { channelToGuildId[$0] ?? channel(withId: $0)?.guildId }
            ?? channelToGuildId[thread.id]
            ?? selectedGuildId
        if let guildId = resolvedGuildId, !guildId.isEmpty {
            registerDiscoveredThread(thread, guildId: guildId)
        } else if let parentId = thread.parentId,
                  channels.contains(where: { $0.id == parentId }) {
            upsertThread(thread, under: parentId)
        }
        selectTextChannel(thread)
    }

    private func upsertThread(_ thread: DiscordChannelSummary, under parentId: String) {
        var didChange = false
        var updatedMap = threadsByParentId
        var group = updatedMap[parentId] ?? []

        if let index = group.firstIndex(where: { $0.id == thread.id }) {
            let existing = group[index]
            let merged = DiscordChannelSummary(
                id: existing.id,
                guildId: thread.guildId ?? existing.guildId,
                name: thread.name.isEmpty ? existing.name : thread.name,
                type: thread.type,
                position: thread.position ?? existing.position,
                parentId: parentId,
                messageCount: thread.messageCount ?? existing.messageCount
            )
            if merged != existing {
                group[index] = merged
                updatedMap[parentId] = group
                didChange = true
            }
        } else {
            let normalized = DiscordChannelSummary(
                id: thread.id,
                guildId: thread.guildId,
                name: thread.name,
                type: thread.type,
                position: thread.position,
                parentId: parentId,
                messageCount: thread.messageCount
            )
            group.append(normalized)
            updatedMap[parentId] = group
            didChange = true
        }

        guard didChange else { return }
        threadsByParentId = updatedMap
        if let guildId = thread.guildId ?? selectedGuildId, !guildId.isEmpty {
            channelToGuildId[thread.id] = guildId
        }
        if let guildId = selectedGuildId, let cached = guildChannelCache[guildId] {
            guildChannelCache[guildId] = (
                channels: cached.channels,
                sections: cached.sections,
                threadsByParentId: updatedMap,
                categories: cached.categories
            )
        }
    }

    private func registerOrphanThread(_ thread: DiscordChannelSummary) {
        if let guildId = thread.guildId ?? selectedGuildId, !guildId.isEmpty {
            channelToGuildId[thread.id] = guildId
        }
        if !channels.contains(where: { $0.id == thread.id }) {
            channels.append(thread)
        }
        var updatedSections = channelSections
        if let sectionIndex = updatedSections.firstIndex(where: { $0.id == "threads" }) {
            let existing = updatedSections[sectionIndex]
            var sectionChannels = existing.channels
            if let existingIdx = sectionChannels.firstIndex(where: { $0.id == thread.id }) {
                sectionChannels[existingIdx] = thread
            } else {
                sectionChannels.append(thread)
            }
            updatedSections[sectionIndex] = DiscordChannelSection(
                id: existing.id,
                title: existing.title,
                channels: sectionChannels
            )
        } else {
            updatedSections.append(
                DiscordChannelSection(
                    id: "threads",
                    title: "THREADS",
                    channels: [thread]
                )
            )
        }
        channelSections = updatedSections
        if let guildId = selectedGuildId {
            let existingCategories = guildChannelCache[guildId]?.categories ?? []
            guildChannelCache[guildId] = (
                channels: channels,
                sections: channelSections,
                threadsByParentId: threadsByParentId,
                categories: existingCategories
            )
        }
    }

    private func registerDiscoveredThread(_ thread: DiscordChannelSummary, guildId: String) {
        registerDiscoveredThreads([thread], guildId: guildId)
    }

    private func registerDiscoveredThreads(
        _ threads: [DiscordChannelSummary],
        guildId: String,
        rebuild: Bool = true
    ) {
        guard !guildId.isEmpty, !threads.isEmpty else { return }
        let normalizedIncoming = threads.map { item -> DiscordChannelSummary in
            let resolvedGuildId = (item.guildId?.isEmpty == false) ? item.guildId! : guildId
            return DiscordChannelSummary(
                id: item.id,
                guildId: resolvedGuildId,
                name: item.name,
                type: item.type,
                position: item.position,
                parentId: (item.parentId?.isEmpty == false) ? item.parentId : nil,
                messageCount: item.messageCount
            )
        }
        for item in normalizedIncoming {
            channelToGuildId[item.id] = guildId
        }

        let existing = discoveredThreadsByGuildId[guildId] ?? []
        var merged = DiscordRPCClient.mergeChannelSummaries(
            primary: existing,
            discoveredChannels: [],
            discoveredThreads: normalizedIncoming
        )
        if merged.count > Self.maxDiscoveredThreadsPerGuild {
            let overflow = merged.count - Self.maxDiscoveredThreadsPerGuild
            var dropped = 0
            merged = merged.filter { item in
                if dropped >= overflow {
                    return true
                }
                if mentionCount(forChannelId: item.id) > 0 {
                    return true
                }
                dropped += 1
                return false
            }
            if merged.count > Self.maxDiscoveredThreadsPerGuild {
                merged = Array(merged.suffix(Self.maxDiscoveredThreadsPerGuild))
            }
        }

        let didChange = (merged != existing)
        discoveredThreadsByGuildId[guildId] = merged
        if didChange {
            schedulePersistedDiscoveredChannelsSave()
        }
        if rebuild && (didChange || guildChannelCache[guildId] != nil || guildId == selectedGuildId) {
            rebuildGuildChannelState(forGuildId: guildId)
        }
    }

    private func registerDiscoveredChannel(_ channel: DiscordChannelSummary, guildId: String) {
        guard !guildId.isEmpty else { return }
        let resolvedGuildId = (channel.guildId?.isEmpty == false) ? channel.guildId! : guildId
        let normalized = DiscordChannelSummary(
            id: channel.id,
            guildId: resolvedGuildId,
            name: channel.name,
            type: channel.type,
            position: channel.position,
            parentId: (channel.parentId?.isEmpty == false) ? channel.parentId : nil,
            messageCount: channel.messageCount
        )
        channelToGuildId[normalized.id] = guildId

        let existing = discoveredChannelsByGuildId[guildId] ?? []
        var merged = DiscordRPCClient.mergeChannelSummaries(
            primary: existing,
            discoveredChannels: [normalized],
            discoveredThreads: []
        )
        if merged.count > Self.maxDiscoveredChannelsPerGuild {
            merged = Array(merged.suffix(Self.maxDiscoveredChannelsPerGuild))
        }

        let didChange = (merged != existing)
        discoveredChannelsByGuildId[guildId] = merged
        if didChange {
            schedulePersistedDiscoveredChannelsSave()
        }
        rebuildGuildChannelState(forGuildId: guildId)
    }

    private func rebuildGuildChannelState(forGuildId guildId: String) {
        let existingPrimary: [DiscordChannelSummary]
        let existingCategories: [DiscordChannelSummary]

        if let cached = guildChannelCache[guildId] {
            existingPrimary = cached.channels + cached.threadsByParentId.values.flatMap { $0 }
            existingCategories = cached.categories
        } else if guildId == selectedGuildId && !isLoadingChannels {
            existingPrimary = channels + threadsByParentId.values.flatMap { $0 }
            existingCategories = []
        } else {
            return
        }

        let merged = DiscordRPCClient.mergeChannelSummaries(
            primary: existingPrimary,
            discoveredChannels: discoveredChannelsByGuildId[guildId] ?? [],
            discoveredThreads: discoveredThreadsByGuildId[guildId] ?? []
        )
        let final = DiscordRPCClient.organizeChannelSections(
            channels: merged,
            extraCategories: existingCategories
        )
        let threadGroups = DiscordRPCClient.organizeThreadsByParent(from: merged)

        guildChannelCache[guildId] = (
            channels: final.channels,
            sections: final.sections,
            threadsByParentId: threadGroups.threadsByParentId,
            categories: existingCategories
        )
        registerChannelToGuildMappings(
            channels: final.channels,
            threadsByParentId: threadGroups.threadsByParentId,
            fallbackGuildId: guildId
        )

        if guildId == selectedGuildId {
            channels = final.channels
            channelSections = final.sections
            threadsByParentId = threadGroups.threadsByParentId
        }
    }

    private func registerDiscoveredThreads(from items: [DiscordMessageItem], fallbackParentId: String) {
        let normalizedFallbackParentId = fallbackParentId.trimmingCharacters(in: .whitespacesAndNewlines)
        var byGuild: [String: [DiscordChannelSummary]] = [:]

        for item in items {
            guard let thread = item.thread else { continue }
            let resolvedParentId = (thread.parentId?.isEmpty == false)
                ? thread.parentId
                : (normalizedFallbackParentId.isEmpty ? nil : normalizedFallbackParentId)
            let guildId = (thread.guildId?.isEmpty == false ? thread.guildId : nil)
                ?? resolvedParentId.flatMap { channelToGuildId[$0] ?? channel(withId: $0)?.guildId }
                ?? (normalizedFallbackParentId.isEmpty ? nil : channelToGuildId[normalizedFallbackParentId] ?? channel(withId: normalizedFallbackParentId)?.guildId)
                ?? selectedGuildId
            guard let resolvedGuildId = guildId, !resolvedGuildId.isEmpty else {
                continue
            }
            let normalized = DiscordChannelSummary(
                id: thread.id,
                guildId: resolvedGuildId,
                name: thread.name,
                type: thread.type,
                position: thread.position,
                parentId: resolvedParentId,
                messageCount: thread.messageCount
            )
            byGuild[resolvedGuildId, default: []].append(normalized)
        }

        for (guildId, threads) in byGuild {
            registerDiscoveredThreads(threads, guildId: guildId)
        }
    }

    public func refreshMessages() {
        guard connectionState == .connected, let channelId = selectedChannelId else { return }
        messagesTask?.cancel()
        isLoadingMessages = true

        messagesTask = Task { [weak self] in
            guard let self = self else { return }
            await self.loadMessagesAndSubscribe(channelId: channelId, shouldSubscribe: self.subscribedMessageChannelId != channelId)
        }
    }

    public func fetchVoiceChannelIds(forGuildId guildId: String) async -> Set<String> {
        let normalizedGuildId = guildId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connectionState == .connected,
              !normalizedGuildId.isEmpty,
              normalizedGuildId != "@me" else {
            return []
        }

        if let cached = voiceChannelIdsByGuildId[normalizedGuildId] {
            return cached
        }

        do {
            let response = try await sendRPC(
                cmd: "GET_CHANNELS",
                args: ["guild_id": normalizedGuildId],
                timeoutSeconds: 8.0
            )
            guard connectionState == .connected else { return [] }
            let data = (response["data"] as? [String: Any]) ?? [:]
            let rawChannels = (data["channels"] as? [[String: Any]]) ?? []
            let summaries = rawChannels.compactMap {
                DiscordRPCClient.parseSingleChannelSummary(from: $0, fallbackGuildId: normalizedGuildId)
            }
            let voiceIds = Set(summaries.filter(\.isVoice).map(\.id))
            voiceChannelIdsByGuildId[normalizedGuildId] = voiceIds
            return voiceIds
        } catch {
            return []
        }
    }

    public func joinVoiceChannel(_ channel: DiscordChannelSummary) {
        guard channel.isVoice else { return }
        joinVoiceChannel(id: channel.id)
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
                await self.fetchAndApplyVoiceState(syncSubscriptions: true)
            } catch {
                self.lastError = "Failed to join voice channel: \(error.localizedDescription)"
            }
        }
    }

    public func openSelectedChannelInDiscord() {
        guard connectionState == .connected, let channelId = selectedChannelId else {
            openDiscordDesktopApp()
            return
        }

        Task { [weak self] in
            guard let self = self else { return }
            _ = try? await self.sendRPC(
                cmd: "SELECT_TEXT_CHANNEL",
                args: ["channel_id": channelId]
            )
            self.openDiscordDesktopApp()
        }
    }

    public func reauthorizeWithMessageAccess() {
        activeTask?.cancel()
        activeTask = nil
        resetSessionState()
        settingsStore.settings.discordAccessToken = ""
        settingsStore.settings.discordRefreshToken = ""
        needsMessageScopeReauth = false
        needsNotificationScopeReauth = false
        lastError = nil
        isBusy = false
        voiceState = .disconnected
        currentUser = nil
        connectionState = .disconnected

        hasAttemptedAutoConnect = true
        activeTask = Task { [weak self] in
            await self?.runConnectFlow(allowInteractiveAuthorize: true)
        }
    }

    public func toggleSidebar() {
        isSidebarCollapsed.toggle()
    }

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

    public func toggleMute() {
        guard connectionState == .connected else { return }
        let previous = voiceState
        let targetMute = !previous.isMuted
        voiceState = copyVoiceState(previous, isMuted: targetMute)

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
                self.voiceState = previous
                self.lastError = "Failed to toggle mute: \(error.localizedDescription)"
            }
        }
    }

    public func toggleDeafen() {
        guard connectionState == .connected else { return }
        let previous = voiceState
        let targetDeafen = !previous.isDeafened
        voiceState = copyVoiceState(previous, isDeafened: targetDeafen)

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
                self.voiceState = previous
                self.lastError = "Failed to toggle deafen: \(error.localizedDescription)"
            }
        }
    }

    public func disconnectVoice() {
        guard connectionState == .connected, voiceState.isConnected else { return }
        let previous = voiceState

        Task { [weak self] in
            guard let self = self else { return }
            do {
                _ = try await self.sendRPC(
                    cmd: "SELECT_VOICE_CHANNEL",
                    args: Self.selectVoiceChannelArguments(channelId: nil)
                )
                self.lastError = nil
                await self.fetchAndApplyVoiceState(syncSubscriptions: true)
            } catch {
                self.voiceState = previous
                self.lastError = "Failed to disconnect from voice: \(error.localizedDescription)"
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

    public func openAttachmentURL(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func clearCredentialsAndDisconnect() {
        settingsStore.settings.discordAccessToken = ""
        settingsStore.settings.discordRefreshToken = ""
        mentionCacheSaveTask?.cancel()
        mentionCacheSaveTask = nil
        discoveredChannelsSaveTask?.cancel()
        discoveredChannelsSaveTask = nil
        if !Self.isRunningUnderXCTest {
            UserDefaults.standard.removeObject(forKey: Self.mentionCacheDefaultsKey)
            UserDefaults.standard.removeObject(forKey: Self.legacyMentionCacheDefaultsKey)
            UserDefaults.standard.removeObject(forKey: Self.discoveredChannelsDefaultsKey)
        }
        guildNameCache.removeAll()
        guildChannelCache.removeAll()
        voiceChannelIdsByGuildId.removeAll()
        discoveredThreadsByGuildId.removeAll()
        discoveredChannelsByGuildId.removeAll()
        mentionCandidatesByGuildId.removeAll()
        mentionCandidates = []
        harvestedGuildIds.removeAll()
        guildIcons.removeAll()
        userAvatars.removeAll()
        avatarOrder.removeAll()
        attachmentImages.removeAll()
        attachmentOrder.removeAll()
        hasAttemptedAutoConnect = false
        lastError = nil
        disconnect()
    }

    public func dismissError() {
        lastError = nil
    }

    public func dismissNotice() {
        statusNotice = nil
    }

    public func refreshAccessibilityPermission() {
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    public func requestAccessibilityPermission() {
        let options = ["AXTrustedCheckOptionPrompt" as CFString: kCFBooleanTrue!] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        hasAccessibilityPermission = trusted

        guard !trusted else {
            accessibilityWatchTask?.cancel()
            accessibilityWatchTask = nil
            statusNotice = nil
            return
        }

        NSWorkspace.shared.open(Self.accessibilitySettingsURL)

        accessibilityWatchTask?.cancel()
        accessibilityWatchTask = Task { [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self = self else { return }
                if AXIsProcessTrusted() {
                    self.hasAccessibilityPermission = true
                    self.statusNotice = nil
                    self.accessibilityWatchTask = nil
                    return
                }
            }
            guard !Task.isCancelled, let self = self else { return }
            self.accessibilityWatchTask = nil
        }
    }

    public func sendMessage(
        _ rawText: String,
        mentionReplacements: [String: String] = [:]
    ) async -> Bool {
        guard connectionState == .connected,
              let channelId = selectedChannelId,
              let normalized = Self.normalizedOutgoingMessage(rawText),
              !isSendingMessage else {
            return false
        }

        let text = DiscordRPCClient.resolveOutgoingMentions(
            in: normalized,
            explicitReplacements: mentionReplacements,
            knownCandidates: mentionCandidates
        )

        isSendingMessage = true
        defer { isSendingMessage = false }
        lastError = nil

        // Step 1: Ensure Discord Desktop is focused on the exact target channel.
        _ = try? await sendRPC(
            cmd: "SELECT_TEXT_CHANNEL",
            args: ["channel_id": channelId, "timeout": 5],
            timeoutSeconds: 8.0
        )

        // Step 2: Deliver via Accessibility quick-send when permitted and Discord Desktop is running.
        hasAccessibilityPermission = AXIsProcessTrusted()
        let runningDiscordApp = NSWorkspace.shared.runningApplications.first { app in
            guard let bundleId = app.bundleIdentifier else { return false }
            return Self.desktopBundleIdentifiers.contains(bundleId)
        }

        if hasAccessibilityPermission, let discordApp = runningDiscordApp {
            let previousApp = NSWorkspace.shared.frontmostApplication
            let selfPID = ProcessInfo.processInfo.processIdentifier

            let pasteboard = NSPasteboard.general
            let previousPasteboardString = pasteboard.string(forType: .string)
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            let writtenChangeCount = pasteboard.changeCount

            if discordApp.isHidden || !discordApp.isActive {
                discordApp.unhide()
                discordApp.activate(options: [.activateIgnoringOtherApps])
            }
            if let appURL = discordApp.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
            }

            let targetPID = discordApp.processIdentifier
            var waitedNs: UInt64 = 0
            while NSWorkspace.shared.frontmostApplication?.processIdentifier != targetPID
                && waitedNs < 800_000_000 {
                try? await Task.sleep(nanoseconds: 40_000_000)
                waitedNs += 40_000_000
            }

            try? await Task.sleep(nanoseconds: 220_000_000)

            Self.postKeyStroke(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
            try? await Task.sleep(nanoseconds: 140_000_000)

            // Explicitly clear modifier flags so Return never inherits Command.
            Self.postKeyStroke(keyCode: CGKeyCode(kVK_Return), flags: [])
            try? await Task.sleep(nanoseconds: 140_000_000)

            if let prev = previousApp,
               prev.processIdentifier != discordApp.processIdentifier,
               prev.processIdentifier != selfPID {
                prev.activate(options: [])
            }

            if let previous = previousPasteboardString {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    let pb = NSPasteboard.general
                    if pb.changeCount == writtenChangeCount {
                        pb.clearContents()
                        pb.setString(previous, forType: .string)
                    }
                }
            }

            statusNotice = nil

            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 550_000_000)
                guard let self = self,
                      self.connectionState == .connected,
                      self.selectedChannelId == channelId else {
                    return
                }
                if let response = try? await self.sendRPC(
                    cmd: "GET_CHANNEL",
                    args: ["channel_id": channelId]
                ), self.selectedChannelId == channelId {
                    let data = (response["data"] as? [String: Any]) ?? [:]
                    let parsed = DiscordRPCClient.parseChannelMessages(from: data, channelId: channelId)
                    let resolvedGuildId = self.channel(withId: channelId)?.guildId
                        ?? self.channelToGuildId[channelId]
                        ?? self.selectedGuildId
                    if let resolvedGuildId = resolvedGuildId {
                        let channelCandidates = DiscordRPCClient.parseChannelMentionCandidates(from: data)
                        if !channelCandidates.isEmpty {
                            self.mergeMentionCandidates(channelCandidates, intoGuildId: resolvedGuildId)
                        }
                    }
                    if !parsed.isEmpty {
                        self.registerDiscoveredThreads(from: parsed, fallbackParentId: channelId)
                        self.messages = parsed.count > Self.maxCachedMessages
                            ? Array(parsed.suffix(Self.maxCachedMessages))
                            : parsed
                        self.harvestMentionCandidates(
                            from: parsed,
                            guildId: resolvedGuildId
                        )
                        self.prefetchAvatars(for: self.messages)
                        self.prefetchAttachmentImages(for: self.messages)
                    }
                }
            }

            return true
        }

        // Fallback: copy to clipboard and focus Discord Desktop (already on the selected channel).
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        openDiscordDesktopApp()
        statusNotice = "Copied & opened channel (press ⌘V + Enter)"
        return true
    }

    private nonisolated static func postKeyStroke(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    public func teardown() {
        activeTask?.cancel()
        activeTask = nil
        accessibilityWatchTask?.cancel()
        accessibilityWatchTask = nil
        resetSessionState()
        isBusy = false
        Task { [rpcClient] in
            await rpcClient.setEventHandler(nil)
            await rpcClient.closeConnection()
        }
    }

    private func resetSessionState() {
        channelsTask?.cancel()
        channelsTask = nil
        messagesTask?.cancel()
        messagesTask = nil
        guildIconsTask?.cancel()
        guildIconsTask = nil
        guildMemberHarvestTask?.cancel()
        guildMemberHarvestTask = nil
        accessibilityWatchTask?.cancel()
        accessibilityWatchTask = nil
        for (_, task) in avatarTasks {
            task.cancel()
        }
        avatarTasks.removeAll()
        cancelAttachmentImageTasks()
        subscribedChannelId = nil
        subscribedMessageChannelId = nil
        guilds = []
        selectedGuildId = nil
        guildChannelCache.removeAll()
        voiceChannelIdsByGuildId.removeAll()
        harvestedGuildIds.removeAll()
        mentionCandidates = []
        channels = []
        channelSections = []
        threadsByParentId = [:]
        selectedChannelId = nil
        messages = []
        grantedScopes = []
        isLoadingChannels = false
        isLoadingMessages = false
        needsMessageScopeReauth = false
        needsNotificationScopeReauth = false
        unreadCountByChannelId = [:]
        unreadCountByGuildId = [:]
        mentionCountByChannelId = [:]
        mentionCountByGuildId = [:]
        channelToGuildId = [:]
        countedUnreadMessageIds.removeAll()
        countedUnreadMessageOrder.removeAll()
        appState.discordUnreadCount = 0
        appState.discordMentionCount = 0
        statusNotice = nil
    }

    // MARK: - Connection & OAuth2 Flow

    private func runConnectFlow(allowInteractiveAuthorize: Bool) async {
        let clientId = settingsStore.settings.discordClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = settingsStore.settings.discordClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawRedirect = settingsStore.settings.discordRedirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
        let redirectURI = rawRedirect.isEmpty ? "http://127.0.0.1" : rawRedirect

        guard !clientId.isEmpty, !clientSecret.isEmpty else {
            connectionState = .needsConfiguration
            if allowInteractiveAuthorize {
                lastError = "Enter your Discord Client ID and Client Secret in Settings → Discord."
            }
            return
        }

        if allowInteractiveAuthorize {
            lastError = nil
        }
        isBusy = true
        defer { isBusy = false }

        let status = await rpcClient.probe()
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
            if let readyUser = readyUser {
                currentUser = readyUser
            }

            let authedUser = try await authenticateOrAuthorize(
                clientId: clientId,
                clientSecret: clientSecret,
                redirectURI: redirectURI,
                allowInteractiveAuthorize: allowInteractiveAuthorize
            )

            guard !Task.isCancelled else { return }

            if let authedUser = authedUser {
                currentUser = authedUser
            }

            guard let _ = authedUser else {
                // Silent auto-connect found no valid saved token; disconnect quietly without prompting.
                await rpcClient.setEventHandler(nil)
                await rpcClient.closeConnection()
                connectionState = .disconnected
                return
            }

            connectionState = .connected
            lastError = nil

            await subscribeCoreEvents()
            await fetchAndApplyVoiceState(syncSubscriptions: true)
            if !voiceOnlySessionMode {
                await fetchGuildsAndSelectInitial()
            }
        } catch is CancellationError {
            return
        } catch {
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

    /// Returns authenticated user profile (or `DiscordUserProfile` placeholder if response omitted user),
    /// or `nil` if silent auto-connect had no valid token and interactive authorization was disallowed.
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
                applyAuthenticatedScopes(from: authResponse)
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
                applyAuthenticatedScopes(from: authResponse)
                return DiscordRPCClient.parseReadyUser(from: authResponse) ?? currentUser ?? fallbackUserProfile()
            } catch {
                // Refresh failed; clear stale tokens only if interactive authorize is allowed to replace them.
            }
        }

        guard allowInteractiveAuthorize else {
            return nil
        }

        connectionState = .authorizing
        let authorizeResponse: [String: Any]
        do {
            authorizeResponse = try await sendRPC(
                cmd: "AUTHORIZE",
                args: Self.authorizeArguments(clientId: clientId, scopes: Self.oauthScopes),
                timeoutSeconds: 90.0
            )
            needsMessageScopeReauth = false
            needsNotificationScopeReauth = false
        } catch {
            guard Self.isAuthorizeScopeError(error) else {
                throw error
            }
            // Fall back to messages.read without rpc.notifications.read.
            needsNotificationScopeReauth = true
            do {
                authorizeResponse = try await sendRPC(
                    cmd: "AUTHORIZE",
                    args: Self.authorizeArguments(clientId: clientId, scopes: Self.messageWithoutNotifScopes),
                    timeoutSeconds: 90.0
                )
                needsMessageScopeReauth = false
            } catch {
                guard Self.isAuthorizeScopeError(error) else {
                    throw error
                }
                // Fall back gracefully to voice-only scopes when messages.read is also unavailable.
                needsMessageScopeReauth = true
                needsNotificationScopeReauth = true
                authorizeResponse = try await sendRPC(
                    cmd: "AUTHORIZE",
                    args: Self.authorizeArguments(clientId: clientId, scopes: Self.voiceOnlyScopes),
                    timeoutSeconds: 90.0
                )
            }
        }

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
        applyAuthenticatedScopes(from: authResponse)
        return DiscordRPCClient.parseReadyUser(from: authResponse) ?? currentUser ?? fallbackUserProfile()
    }

    private func applyAuthenticatedScopes(from authResponse: [String: Any]) {
        let scopes = DiscordRPCClient.parseAuthenticatedScopes(from: authResponse)
        grantedScopes = Set(scopes)
        if !scopes.isEmpty {
            needsMessageScopeReauth = !grantedScopes.contains("messages.read")
            needsNotificationScopeReauth = !grantedScopes.contains("rpc.notifications.read")
        }
    }

    private func fallbackUserProfile() -> DiscordUserProfile {
        DiscordUserProfile(id: "unknown", username: "discord", displayName: "Discord User")
    }

    // MARK: - Event Subscriptions & Sync

    private func subscribeCoreEvents() async {
        for eventName in ["VOICE_SETTINGS_UPDATE", "VOICE_CHANNEL_SELECT"] {
            _ = try? await sendRPC(
                cmd: "SUBSCRIBE",
                args: [:],
                evt: eventName
            )
        }

        if !voiceOnlySessionMode && (grantedScopes.isEmpty || grantedScopes.contains("rpc.notifications.read")) {
            do {
                _ = try await sendRPC(
                    cmd: "SUBSCRIBE",
                    args: [:],
                    evt: "NOTIFICATION_CREATE"
                )
                needsNotificationScopeReauth = false
            } catch {
                if Self.isMessagePermissionError(error) {
                    needsNotificationScopeReauth = true
                }
            }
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

    private func fetchAndApplyVoiceState(syncSubscriptions: Bool) async {
        guard connectionState == .connected else { return }

        var parsedSettings: (isMuted: Bool, isDeafened: Bool, inputVolume: Double, outputVolume: Double)? = nil
        if let settingsResponse = try? await sendRPC(cmd: "GET_VOICE_SETTINGS"),
           let data = settingsResponse["data"] as? [String: Any] {
            parsedSettings = DiscordRPCClient.parseVoiceSettings(from: data)
        }

        var nextState = voiceState
        if let channelResponse = try? await sendRPC(cmd: "GET_SELECTED_VOICE_CHANNEL") {
            if let data = channelResponse["data"] as? [String: Any] {
                nextState = DiscordRPCClient.parseSelectedVoiceChannel(from: data)
            } else {
                nextState = .disconnected
            }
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

        voiceState = nextState
        harvestMentionCandidates(from: nextState.participants, guildId: nextState.guildId)

        if syncSubscriptions {
            await syncChannelSubscriptions(to: nextState.channelId)
        }
    }

    private func fetchGuildsAndSelectInitial() async {
        guard connectionState == .connected else { return }

        do {
            let response = try await sendRPC(cmd: "GET_GUILDS")
            guard !Task.isCancelled, connectionState == .connected else { return }
            let data = (response["data"] as? [String: Any]) ?? [:]
            let parsedGuilds = DiscordRPCClient.parseGuilds(from: data)
            guilds = parsedGuilds

            for guild in parsedGuilds {
                guildNameCache[guild.id] = guild.name
            }

            let targetGuildId: String?
            if let voiceGuildId = voiceState.guildId,
               parsedGuilds.contains(where: { $0.id == voiceGuildId }) {
                targetGuildId = voiceGuildId
            } else {
                targetGuildId = parsedGuilds.first?.id
            }

            if let targetGuildId = targetGuildId {
                selectGuild(targetGuildId)
            }

            guildIconsTask?.cancel()
            guildIconsTask = Task { [weak self] in
                await self?.hydrateGuildIcons(prioritizing: targetGuildId)
            }
        } catch is CancellationError {
            return
        } catch {
            // Leave guilds empty without blocking voice controls.
        }
    }

    private func hydrateGuildIcons(prioritizing targetGuildId: String?) async {
        var orderedGuilds = guilds
        if let targetGuildId = targetGuildId,
           let index = orderedGuilds.firstIndex(where: { $0.id == targetGuildId }) {
            let preferred = orderedGuilds.remove(at: index)
            orderedGuilds.insert(preferred, at: 0)
        }

        for guild in orderedGuilds {
            guard !Task.isCancelled, connectionState == .connected else { return }

            var resolvedURL = guild.iconURL
            if resolvedURL == nil {
                if let detailResponse = try? await sendRPC(
                    cmd: "GET_GUILD",
                    args: ["guild_id": guild.id, "timeout": 2],
                    timeoutSeconds: 8.0
                ),
                let detailData = detailResponse["data"] as? [String: Any],
                let detail = DiscordRPCClient.parseGuildDetail(from: detailData) {
                    guard !Task.isCancelled, connectionState == .connected else { return }
                    let guildCandidates = DiscordRPCClient.parseGuildMentionCandidates(
                        from: detailData,
                        guildId: guild.id
                    )
                    if !guildCandidates.isEmpty {
                        mergeMentionCandidates(guildCandidates, intoGuildId: guild.id)
                    }
                    if let idx = guilds.firstIndex(where: { $0.id == guild.id }) {
                        let existing = guilds[idx]
                        let updated = DiscordGuildSummary(
                            id: existing.id,
                            name: detail.name,
                            iconHash: detail.iconHash ?? existing.iconHash,
                            iconURL: detail.iconURL ?? existing.iconURL,
                            initials: existing.initials
                        )
                        if updated != existing {
                            guilds[idx] = updated
                            guildNameCache[existing.id] = updated.name
                        }
                        resolvedURL = updated.iconURL
                    } else {
                        resolvedURL = detail.iconURL
                    }
                }
            }

            guard let iconURL = resolvedURL, guildIcons[guild.id] == nil else { continue }
            let imageData = await Self.fetchImageData(from: iconURL)
            guard !Task.isCancelled, connectionState == .connected,
                  let data = imageData,
                  let image = NSImage(data: data) else {
                continue
            }
            guildIcons[guild.id] = image
        }
    }

    private func harvestMentionCandidates(from items: [DiscordMessageItem], guildId: String?) {
        guard let guildId = guildId, !guildId.isEmpty, !items.isEmpty else {
            return
        }

        var harvested: [DiscordMentionCandidate] = []
        for item in items.reversed() {
            if let authorId = item.authorId,
               !authorId.isEmpty,
               !DiscordRPCClient.isDeletedDiscordAccount(
                   username: item.authorUsername,
                   displayName: item.authorName
               ) {
                harvested.append(
                    DiscordMentionCandidate(
                        id: authorId,
                        displayName: item.authorName,
                        username: item.authorUsername,
                        avatarURL: item.authorAvatarURL,
                        isSpecial: false,
                        isBot: item.isBot
                    )
                )
            }
            for mentioned in item.mentionedUsers where !DiscordRPCClient.isDeletedDiscordAccount(
                username: mentioned.username,
                displayName: mentioned.displayName
            ) {
                harvested.append(mentioned)
            }
        }

        mergeMentionCandidates(harvested, intoGuildId: guildId)
    }

    private func harvestMentionCandidates(from participants: [DiscordVoiceParticipant], guildId: String?) {
        guard let guildId = guildId, !guildId.isEmpty, !participants.isEmpty else {
            return
        }

        let harvested = participants.compactMap { participant -> DiscordMentionCandidate? in
            guard !DiscordRPCClient.isDeletedDiscordAccount(
                username: participant.username,
                displayName: participant.displayName
            ) else {
                return nil
            }
            return DiscordMentionCandidate(
                id: participant.id,
                displayName: participant.displayName,
                username: participant.username,
                avatarURL: nil,
                isSpecial: false,
                isBot: false
            )
        }

        mergeMentionCandidates(harvested, intoGuildId: guildId)
    }

    private func loadPersistedMentionCache() {
        guard !Self.isRunningUnderXCTest else { return }
        UserDefaults.standard.removeObject(forKey: Self.legacyMentionCacheDefaultsKey)
        guard let data = UserDefaults.standard.data(forKey: Self.mentionCacheDefaultsKey),
              let decoded = try? JSONDecoder().decode(PersistedMentionCache.self, from: data) else {
            return
        }

        var loadedByGuild: [String: [DiscordMentionCandidate]] = [:]
        for (guildId, entries) in decoded.byGuild.prefix(Self.maxCachedGuildMentions) {
            let cleaned = Array(
                entries
                    .filter {
                        !$0.isSpecial
                            && !DiscordRPCClient.isDeletedDiscordAccount(
                                username: $0.username,
                                displayName: $0.displayName
                            )
                    }
                    .prefix(Self.maxMentionsPerGuild)
            )
            if !cleaned.isEmpty {
                loadedByGuild[guildId] = cleaned
            }
        }
        mentionCandidatesByGuildId = loadedByGuild
    }

    private func schedulePersistedMentionCacheSave() {
        guard !Self.isRunningUnderXCTest else { return }
        mentionCacheSaveTask?.cancel()
        mentionCacheSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self = self else { return }
            self.mentionCacheSaveTask = nil
            self.persistMentionCacheNow()
        }
    }

    private func persistMentionCacheNow() {
        guard !Self.isRunningUnderXCTest else { return }

        var preferredGuildIds: [String] = []
        if let selected = selectedGuildId, mentionCandidatesByGuildId[selected] != nil {
            preferredGuildIds.append(selected)
        }
        for guild in guilds where !preferredGuildIds.contains(guild.id) && mentionCandidatesByGuildId[guild.id] != nil {
            preferredGuildIds.append(guild.id)
        }
        for guildId in mentionCandidatesByGuildId.keys.sorted() where !preferredGuildIds.contains(guildId) {
            preferredGuildIds.append(guildId)
        }

        var boundedByGuild: [String: [DiscordMentionCandidate]] = [:]
        for guildId in preferredGuildIds.prefix(Self.maxCachedGuildMentions) {
            guard let entries = mentionCandidatesByGuildId[guildId], !entries.isEmpty else { continue }
            let cleaned = Array(
                entries
                    .filter {
                        !$0.isSpecial
                            && !DiscordRPCClient.isDeletedDiscordAccount(
                                username: $0.username,
                                displayName: $0.displayName
                            )
                    }
                    .prefix(Self.maxMentionsPerGuild)
            )
            if !cleaned.isEmpty {
                boundedByGuild[guildId] = cleaned
            }
        }

        let payload = PersistedMentionCache(byGuild: boundedByGuild)
        if let encoded = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(encoded, forKey: Self.mentionCacheDefaultsKey)
        }
    }

    private func loadPersistedDiscoveredChannels() {
        guard !Self.isRunningUnderXCTest else { return }
        guard let data = UserDefaults.standard.data(forKey: Self.discoveredChannelsDefaultsKey),
              let decoded = try? JSONDecoder().decode(PersistedDiscoveredChannels.self, from: data) else {
            return
        }

        var loadedThreads: [String: [DiscordChannelSummary]] = [:]
        var loadedChannels: [String: [DiscordChannelSummary]] = [:]
        for (guildId, entry) in decoded.byGuild.prefix(Self.maxCachedDiscoveryGuilds) {
            guard !guildId.isEmpty else { continue }
            let boundedThreads = Array(entry.threads.prefix(Self.maxDiscoveredThreadsPerGuild))
            let boundedChannels = Array(entry.channels.prefix(Self.maxDiscoveredChannelsPerGuild))
            if !boundedThreads.isEmpty {
                loadedThreads[guildId] = boundedThreads
                for thread in boundedThreads {
                    channelToGuildId[thread.id] = guildId
                }
            }
            if !boundedChannels.isEmpty {
                loadedChannels[guildId] = boundedChannels
                for channel in boundedChannels {
                    channelToGuildId[channel.id] = guildId
                }
            }
        }
        discoveredThreadsByGuildId = loadedThreads
        discoveredChannelsByGuildId = loadedChannels
    }

    private func schedulePersistedDiscoveredChannelsSave() {
        guard !Self.isRunningUnderXCTest else { return }
        discoveredChannelsSaveTask?.cancel()
        discoveredChannelsSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self = self else { return }
            self.discoveredChannelsSaveTask = nil
            self.persistDiscoveredChannelsNow()
        }
    }

    private func persistDiscoveredChannelsNow() {
        guard !Self.isRunningUnderXCTest else { return }

        var allGuildIds = Set(discoveredThreadsByGuildId.keys)
        allGuildIds.formUnion(discoveredChannelsByGuildId.keys)

        var preferredGuildIds: [String] = []
        if let selected = selectedGuildId, allGuildIds.contains(selected) {
            preferredGuildIds.append(selected)
        }
        for guild in guilds where !preferredGuildIds.contains(guild.id) && allGuildIds.contains(guild.id) {
            preferredGuildIds.append(guild.id)
        }
        for guildId in allGuildIds.sorted() where !preferredGuildIds.contains(guildId) {
            preferredGuildIds.append(guildId)
        }

        var boundedByGuild: [String: PersistedGuildDiscovery] = [:]
        for guildId in preferredGuildIds.prefix(Self.maxCachedDiscoveryGuilds) {
            let threads = Array((discoveredThreadsByGuildId[guildId] ?? []).prefix(Self.maxDiscoveredThreadsPerGuild))
            let extraChannels = Array((discoveredChannelsByGuildId[guildId] ?? []).prefix(Self.maxDiscoveredChannelsPerGuild))
            if !threads.isEmpty || !extraChannels.isEmpty {
                boundedByGuild[guildId] = PersistedGuildDiscovery(
                    threads: threads,
                    channels: extraChannels
                )
            }
        }

        let payload = PersistedDiscoveredChannels(byGuild: boundedByGuild)
        if let encoded = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(encoded, forKey: Self.discoveredChannelsDefaultsKey)
        }
    }

    private func mergeMentionCandidates(
        _ incoming: [DiscordMentionCandidate],
        intoGuildId guildId: String
    ) {
        guard !incoming.isEmpty else { return }

        let existing = mentionCandidatesByGuildId[guildId] ?? []
        var existingById: [String: DiscordMentionCandidate] = [:]
        existingById.reserveCapacity(existing.count)
        for candidate in existing {
            existingById[candidate.id] = candidate
        }

        var merged: [DiscordMentionCandidate] = []
        var seen: Set<String> = []
        merged.reserveCapacity(min(200, incoming.count + existing.count))

        for candidate in incoming where !candidate.isSpecial {
            guard !DiscordRPCClient.isDeletedDiscordAccount(
                username: candidate.username,
                displayName: candidate.displayName
            ) else {
                continue
            }
            guard seen.insert(candidate.id).inserted else { continue }
            let previous = existingById[candidate.id]
            let resolvedAvatar = candidate.avatarURL ?? previous?.avatarURL
            let resolvedColor = candidate.roleColorHex ?? previous?.roleColorHex
            merged.append(
                DiscordMentionCandidate(
                    id: candidate.id,
                    displayName: candidate.displayName,
                    username: candidate.username,
                    avatarURL: resolvedAvatar,
                    isSpecial: false,
                    isBot: candidate.isBot || (previous?.isBot ?? false),
                    isRole: candidate.isRole,
                    roleColorHex: resolvedColor
                )
            )
        }

        for candidate in existing where seen.insert(candidate.id).inserted {
            guard !DiscordRPCClient.isDeletedDiscordAccount(
                username: candidate.username,
                displayName: candidate.displayName
            ) else {
                continue
            }
            merged.append(candidate)
        }

        if merged.count > 200 {
            merged = Array(merged.prefix(200))
        }

        let didChangeGuild = (merged != existing)
        mentionCandidatesByGuildId[guildId] = merged

        if didChangeGuild {
            schedulePersistedMentionCacheSave()
        }

        prefetchAvatars(for: incoming)

        if guildId == selectedGuildId {
            syncMentionCandidatesForSelectedGuild()
        }
    }

    private func syncMentionCandidatesForSelectedGuild() {
        let currentUserId = (currentUser?.id != "unknown" && currentUser?.id.isEmpty == false)
            ? currentUser?.id
            : nil
        let guildEntries = selectedGuildId.flatMap { mentionCandidatesByGuildId[$0] } ?? []

        var otherGuildHumans: [DiscordMentionCandidate] = []
        var guildRoles: [DiscordMentionCandidate] = []
        var guildBots: [DiscordMentionCandidate] = []
        var currentUserCandidate: DiscordMentionCandidate? = nil
        var seenIds: Set<String> = []

        for entry in guildEntries where !entry.isSpecial {
            guard !DiscordRPCClient.isDeletedDiscordAccount(
                username: entry.username,
                displayName: entry.displayName
            ) else {
                continue
            }
            guard seenIds.insert(entry.id).inserted else { continue }
            if let currentUserId = currentUserId, entry.id == currentUserId {
                currentUserCandidate = entry
            } else if entry.isRole {
                guildRoles.append(entry)
            } else if entry.isBot {
                guildBots.append(entry)
            } else {
                otherGuildHumans.append(entry)
            }
        }

        if currentUserCandidate == nil, let user = currentUser, let currentUserId = currentUserId {
            let avatarURL = DiscordRPCClient.resolveUserAvatarURL(
                userId: currentUserId,
                avatarHash: user.avatarHash
            )
            currentUserCandidate = DiscordMentionCandidate(
                id: currentUserId,
                displayName: user.displayName,
                username: user.username,
                avatarURL: avatarURL,
                isSpecial: false,
                isBot: false
            )
            seenIds.insert(currentUserId)
        }

        var list: [DiscordMentionCandidate] = []
        list.append(contentsOf: otherGuildHumans)
        if let currentUserCandidate = currentUserCandidate {
            list.append(currentUserCandidate)
        }
        list.append(contentsOf: guildRoles)
        list.append(contentsOf: guildBots)

        if mentionCandidates != list {
            mentionCandidates = list
            prefetchAvatars(for: Array(list.prefix(24)))
        }
    }

    private func prefetchAvatars(for candidates: [DiscordMentionCandidate]) {
        var seen: Set<String> = []
        for candidate in candidates {
            guard let avatarURL = candidate.avatarURL,
                  seen.insert(candidate.id).inserted,
                  userAvatars[candidate.id] == nil,
                  avatarTasks[candidate.id] == nil else {
                continue
            }

            let userId = candidate.id
            avatarTasks[userId] = Task { [weak self] in
                let data = await Self.fetchImageData(from: avatarURL)
                guard let self = self, !Task.isCancelled else { return }
                self.avatarTasks.removeValue(forKey: userId)
                guard let data = data, let image = NSImage(data: data) else { return }
                self.storeUserAvatar(image, for: userId)
            }
        }
    }

    private func prefetchAvatars(for items: [DiscordMessageItem]) {
        var seen: Set<String> = []
        for item in items {
            guard let authorId = item.authorId,
                  let avatarURL = item.authorAvatarURL,
                  seen.insert(authorId).inserted,
                  userAvatars[authorId] == nil,
                  avatarTasks[authorId] == nil else {
                continue
            }

            avatarTasks[authorId] = Task { [weak self] in
                let data = await Self.fetchImageData(from: avatarURL)
                guard let self = self, !Task.isCancelled else { return }
                self.avatarTasks.removeValue(forKey: authorId)
                guard let data = data, let image = NSImage(data: data) else { return }
                self.storeUserAvatar(image, for: authorId)
            }
        }
    }

    private func storeUserAvatar(_ image: NSImage, for authorId: String) {
        if userAvatars[authorId] == nil {
            avatarOrder.append(authorId)
        }
        userAvatars[authorId] = image
        while avatarOrder.count > Self.maxCachedAvatars {
            let evicted = avatarOrder.removeFirst()
            userAvatars.removeValue(forKey: evicted)
        }
    }

    private func cancelAttachmentImageTasks() {
        for (_, task) in attachmentImageTasks {
            task.cancel()
        }
        attachmentImageTasks.removeAll()
    }

    private func prefetchAttachmentImages(for items: [DiscordMessageItem]) {
        for message in items.suffix(25).reversed() {
            for attachment in message.attachments where attachment.isImage {
                let primaryURL = attachment.previewURL ?? attachment.url
                let fallbackURL = attachment.url != primaryURL ? attachment.url : nil
                scheduleAttachmentImageFetch(
                    key: attachment.id,
                    primaryURL: primaryURL,
                    fallbackURL: fallbackURL
                )
            }

            if let embedImageURL = message.embedImageURL {
                scheduleAttachmentImageFetch(
                    key: "embed:\(message.id)",
                    primaryURL: embedImageURL,
                    fallbackURL: nil
                )
            }

            for embed in message.embeds {
                if let embedMediaURL = embed.imageURL ?? embed.thumbnailURL {
                    scheduleAttachmentImageFetch(
                        key: "embed:\(message.id):\(embed.id)",
                        primaryURL: embedMediaURL,
                        fallbackURL: nil
                    )
                }
            }

            for card in message.componentCards {
                for block in card.blocks {
                    if case .media(let blockId, let urls) = block {
                        for (idx, url) in urls.enumerated() {
                            scheduleAttachmentImageFetch(
                                key: "comp:\(message.id):\(card.id):\(blockId):\(idx)",
                                primaryURL: url,
                                fallbackURL: nil
                            )
                        }
                    }
                }
            }
        }
    }

    private func scheduleAttachmentImageFetch(
        key: String,
        primaryURL: URL,
        fallbackURL: URL?
    ) {
        guard attachmentImages[key] == nil,
              attachmentImageTasks[key] == nil else {
            return
        }

        attachmentImageTasks[key] = Task { [weak self] in
            var decoded: NSImage? = nil
            if let primaryData = await Self.fetchImageData(
                from: primaryURL,
                timeoutInterval: 12,
                maxBytes: Self.maxAttachmentImageBytes
            ), let image = NSImage(data: primaryData) {
                decoded = image
            } else if let fallbackURL = fallbackURL,
                      !Task.isCancelled,
                      let fallbackData = await Self.fetchImageData(
                          from: fallbackURL,
                          timeoutInterval: 12,
                          maxBytes: Self.maxAttachmentImageBytes
                      ), let image = NSImage(data: fallbackData) {
                decoded = image
            }

            guard let self = self, !Task.isCancelled else { return }
            self.attachmentImageTasks.removeValue(forKey: key)
            guard let image = decoded else { return }
            self.storeAttachmentImage(image, for: key)
        }
    }

    private func storeAttachmentImage(_ image: NSImage, for key: String) {
        if attachmentImages[key] == nil {
            attachmentOrder.append(key)
        }
        attachmentImages[key] = image
        while attachmentOrder.count > Self.maxCachedAttachmentImages {
            let evicted = attachmentOrder.removeFirst()
            attachmentImages.removeValue(forKey: evicted)
        }
    }

    private nonisolated static func fetchImageData(
        from url: URL,
        timeoutInterval: TimeInterval = 10,
        maxBytes: Int? = nil
    ) async -> Data? {
        var request = URLRequest(
            url: url,
            cachePolicy: .returnCacheDataElseLoad,
            timeoutInterval: timeoutInterval
        )
        request.httpMethod = "GET"

        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            return nil
        }
        if let httpResponse = response as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode) {
            return nil
        }
        if data.isEmpty {
            return nil
        }
        if let maxBytes = maxBytes, data.count > maxBytes {
            return nil
        }
        return data
    }

    private func unsubscribeMessageEvents(for channelId: String) async {
        for eventName in Self.messageEvents {
            _ = try? await sendRPC(
                cmd: "UNSUBSCRIBE",
                args: ["channel_id": channelId],
                evt: eventName
            )
        }
    }

    private func loadMessagesAndSubscribe(channelId: String, shouldSubscribe: Bool) async {
        if !grantedScopes.isEmpty && !grantedScopes.contains("messages.read") {
            needsMessageScopeReauth = true
            isLoadingMessages = false
            messages = []
            return
        }

        do {
            let response = try await sendRPC(
                cmd: "GET_CHANNEL",
                args: ["channel_id": channelId]
            )
            guard !Task.isCancelled, selectedChannelId == channelId else { return }
            let data = (response["data"] as? [String: Any]) ?? [:]
            let resolvedGuildId = channel(withId: channelId)?.guildId
                ?? channelToGuildId[channelId]
                ?? selectedGuildId
            if let resolvedGuildId = resolvedGuildId {
                let channelCandidates = DiscordRPCClient.parseChannelMentionCandidates(from: data)
                if !channelCandidates.isEmpty {
                    mergeMentionCandidates(channelCandidates, intoGuildId: resolvedGuildId)
                }
            }
            var parsed = DiscordRPCClient.parseChannelMessages(from: data, channelId: channelId)

            if parsed.isEmpty {
                // Trigger Discord Desktop's lazy cache load without foregrounding the app.
                if let selectResponse = try? await sendRPC(
                    cmd: "SELECT_TEXT_CHANNEL",
                    args: ["channel_id": channelId, "timeout": 5],
                    timeoutSeconds: 10.0
                ) {
                    guard !Task.isCancelled, selectedChannelId == channelId else { return }
                    let selectData = (selectResponse["data"] as? [String: Any]) ?? [:]
                    if let resolvedGuildId = resolvedGuildId {
                        let selectCandidates = DiscordRPCClient.parseChannelMentionCandidates(from: selectData)
                        if !selectCandidates.isEmpty {
                            mergeMentionCandidates(selectCandidates, intoGuildId: resolvedGuildId)
                        }
                    }
                    let hydrated = DiscordRPCClient.parseChannelMessages(from: selectData, channelId: channelId)
                    if !hydrated.isEmpty {
                        parsed = hydrated
                    }
                }

                if parsed.isEmpty {
                    let retryDelaysNs: [UInt64] = [350_000_000, 750_000_000]
                    for delay in retryDelaysNs {
                        try? await Task.sleep(nanoseconds: delay)
                        guard !Task.isCancelled, selectedChannelId == channelId else { return }
                        if let retryResponse = try? await sendRPC(
                            cmd: "GET_CHANNEL",
                            args: ["channel_id": channelId]
                        ) {
                            guard !Task.isCancelled, selectedChannelId == channelId else { return }
                            let retryData = (retryResponse["data"] as? [String: Any]) ?? [:]
                            if let resolvedGuildId = resolvedGuildId {
                                let retryCandidates = DiscordRPCClient.parseChannelMentionCandidates(from: retryData)
                                if !retryCandidates.isEmpty {
                                    mergeMentionCandidates(retryCandidates, intoGuildId: resolvedGuildId)
                                }
                            }
                            let retryParsed = DiscordRPCClient.parseChannelMessages(from: retryData, channelId: channelId)
                            if !retryParsed.isEmpty {
                                parsed = retryParsed
                                break
                            }
                        }
                    }
                }
            }

            if parsed.count > Self.maxCachedMessages {
                messages = Array(parsed.suffix(Self.maxCachedMessages))
            } else {
                messages = parsed
            }
            registerDiscoveredThreads(from: parsed, fallbackParentId: channelId)
            harvestMentionCandidates(
                from: parsed,
                guildId: resolvedGuildId
            )
            needsMessageScopeReauth = false
            lastError = nil
            isLoadingMessages = false
            prefetchAvatars(for: messages)
            prefetchAttachmentImages(for: messages)
        } catch is CancellationError {
            return
        } catch {
            guard selectedChannelId == channelId else { return }
            isLoadingMessages = false
            if Self.isMessagePermissionError(error) {
                needsMessageScopeReauth = true
                return
            }
            lastError = "Failed to load messages: \(error.localizedDescription)"
            return
        }

        if shouldSubscribe {
            do {
                _ = try await sendRPC(
                    cmd: "SUBSCRIBE",
                    args: ["channel_id": channelId],
                    evt: "MESSAGE_CREATE"
                )
                guard !Task.isCancelled, selectedChannelId == channelId else { return }
                subscribedMessageChannelId = channelId
                for eventName in Self.messageEvents where eventName != "MESSAGE_CREATE" {
                    _ = try? await sendRPC(
                        cmd: "SUBSCRIBE",
                        args: ["channel_id": channelId],
                        evt: eventName
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                guard selectedChannelId == channelId else { return }
                if Self.isMessagePermissionError(error) {
                    needsMessageScopeReauth = true
                }
            }
        }
    }

    private static func isAuthorizeScopeError(_ error: Error) -> Bool {
        guard case DiscordRPCError.rpcError(let code, let message) = error else {
            return false
        }
        let lower = message.lowercased()
        if lower.contains("invalid_scope")
            || lower.contains("messages.read")
            || lower.contains("rpc.notifications.read")
            || lower.contains("scope") {
            return true
        }
        return code == 4000 || code == 4006
    }

    private static func isMessagePermissionError(_ error: Error) -> Bool {
        guard case DiscordRPCError.rpcError(let code, let message) = error else {
            return false
        }
        if code == 4000 || code == 4002 || code == 4006 || code == 5000 {
            return true
        }
        let lower = message.lowercased()
        return lower.contains("scope")
            || lower.contains("permission")
            || lower.contains("unauthorized")
            || lower.contains("forbidden")
            || lower.contains("messages.read")
            || lower.contains("rpc.notifications.read")
    }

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
                Task { [weak self] in
                    await self?.fetchAndApplyVoiceState(syncSubscriptions: true)
                }

            case "VOICE_STATE_CREATE", "VOICE_STATE_UPDATE", "VOICE_STATE_DELETE":
                Task { [weak self] in
                    await self?.fetchAndApplyVoiceState(syncSubscriptions: false)
                }

            case "NOTIFICATION_CREATE":
                guard let dataDict = dataDict,
                      let payload = DiscordRPCClient.parseNotificationCreate(
                          from: dataDict,
                          currentUserId: currentUser?.id
                      ) else {
                    return
                }

                if let currentUserId = currentUser?.id,
                   payload.message?.authorId == currentUserId {
                    return
                }

                let knownGuildId = channelToGuildId[payload.channelId]
                    ?? channel(withId: payload.channelId)?.guildId

                recordUnreadMessage(
                    channelId: payload.channelId,
                    guildId: knownGuildId,
                    messageId: payload.message?.id,
                    isMention: payload.isMentionOrDirect
                )

                if let incoming = payload.message {
                    registerDiscoveredThreads(from: [incoming], fallbackParentId: incoming.channelId)
                    harvestMentionCandidates(from: [incoming], guildId: knownGuildId)
                    if payload.channelId == selectedChannelId {
                        if !messages.contains(where: { $0.id == incoming.id }) {
                            messages.append(incoming)
                            if messages.count > Self.maxCachedMessages {
                                messages.removeFirst(messages.count - Self.maxCachedMessages)
                            }
                        }
                        prefetchAvatars(for: [incoming])
                        prefetchAttachmentImages(for: [incoming])
                    }
                }

                if knownGuildId == nil || channel(withId: payload.channelId) == nil {
                    let targetChannelId = payload.channelId
                    let rpcClient = self.rpcClient
                    Task { [weak self] in
                        let fetched = await Self.fetchChannelSummaryAndMentions(
                            client: rpcClient,
                            channelId: targetChannelId,
                            fallbackGuildId: knownGuildId ?? ""
                        )
                        guard let self = self else { return }
                        let resolvedGuildId = (fetched.summary?.guildId?.isEmpty == false ? fetched.summary?.guildId : nil)
                            ?? knownGuildId
                        if let resolvedGuildId = resolvedGuildId, !resolvedGuildId.isEmpty {
                            if !fetched.candidates.isEmpty {
                                self.mergeMentionCandidates(fetched.candidates, intoGuildId: resolvedGuildId)
                            }
                            if !fetched.threads.isEmpty {
                                self.registerDiscoveredThreads(fetched.threads, guildId: resolvedGuildId)
                            }
                        }
                        guard let summary = fetched.summary else {
                            self.recomputeUnreadSummaries()
                            return
                        }
                        if let resolvedGuildId = resolvedGuildId, !resolvedGuildId.isEmpty {
                            var resolvedSummary = summary
                            if resolvedSummary.isThread && resolvedSummary.parentId == nil,
                               let parentName = DiscordRPCClient.extractParentChannelName(fromNotificationTitle: payload.title) {
                                let targetName = parentName.lowercased()
                                let liveMatch = (resolvedGuildId == self.selectedGuildId)
                                    ? self.channels.first(where: { $0.isText && $0.name.lowercased() == targetName })
                                    : nil
                                let cachedMatch = self.guildChannelCache[resolvedGuildId]?.channels.first(where: { $0.isText && $0.name.lowercased() == targetName })
                                let discoveredMatch = self.discoveredChannelsByGuildId[resolvedGuildId]?.first(where: { $0.isText && $0.name.lowercased() == targetName })
                                if let matched = liveMatch ?? cachedMatch ?? discoveredMatch {
                                    resolvedSummary = DiscordChannelSummary(
                                        id: resolvedSummary.id,
                                        guildId: resolvedSummary.guildId,
                                        name: resolvedSummary.name,
                                        type: resolvedSummary.type,
                                        position: resolvedSummary.position,
                                        parentId: matched.id,
                                        messageCount: resolvedSummary.messageCount
                                    )
                                }
                            }

                            self.channelToGuildId[resolvedSummary.id] = resolvedGuildId
                            if resolvedSummary.isThread {
                                self.registerDiscoveredThread(resolvedSummary, guildId: resolvedGuildId)
                            } else if resolvedSummary.isText {
                                self.registerDiscoveredChannel(resolvedSummary, guildId: resolvedGuildId)
                            }

                            if resolvedSummary.isThread,
                               let parentId = resolvedSummary.parentId,
                               !parentId.isEmpty {
                                let hasParentInCache = self.guildChannelCache[resolvedGuildId]?.channels.contains(where: { $0.id == parentId && ($0.isText || $0.isVoice) }) == true
                                let hasParentInDiscovered = self.discoveredChannelsByGuildId[resolvedGuildId]?.contains(where: { $0.id == parentId && ($0.isText || $0.isVoice) }) == true
                                let hasParentInLive = (resolvedGuildId == self.selectedGuildId) && self.channels.contains(where: { $0.id == parentId && ($0.isText || $0.isVoice) })
                                if !hasParentInCache && !hasParentInDiscovered && !hasParentInLive {
                                    let parentFetched = await Self.fetchChannelSummaryAndMentions(
                                        client: rpcClient,
                                        channelId: parentId,
                                        fallbackGuildId: resolvedGuildId
                                    )
                                    guard !Task.isCancelled else { return }
                                    if !parentFetched.candidates.isEmpty {
                                        self.mergeMentionCandidates(parentFetched.candidates, intoGuildId: resolvedGuildId)
                                    }
                                    if let parentSummary = parentFetched.summary {
                                        self.channelToGuildId[parentSummary.id] = resolvedGuildId
                                        self.registerDiscoveredChannel(parentSummary, guildId: resolvedGuildId)
                                    }
                                    if !parentFetched.threads.isEmpty {
                                        self.registerDiscoveredThreads(parentFetched.threads, guildId: resolvedGuildId)
                                    }
                                    self.registerDiscoveredThread(resolvedSummary, guildId: resolvedGuildId)
                                }
                            }
                        }
                        self.recomputeUnreadSummaries()
                    }
                }

            case "MESSAGE_CREATE":
                guard let dataDict = dataDict else { return }
                let fallbackId = (dataDict["channel_id"] as? String)
                    ?? subscribedMessageChannelId
                    ?? selectedChannelId
                    ?? ""
                guard let incoming = DiscordRPCClient.parseSingleMessage(
                    from: dataDict,
                    fallbackChannelId: fallbackId
                ) else {
                    return
                }

                registerDiscoveredThreads(from: [incoming], fallbackParentId: incoming.channelId)
                harvestMentionCandidates(
                    from: [incoming],
                    guildId: channelToGuildId[incoming.channelId] ?? selectedGuildId
                )

                let isFromCurrentUser = currentUser?.id != nil && incoming.authorId == currentUser?.id
                if !isFromCurrentUser {
                    let isMention = DiscordRPCClient.isMessageMentioningUser(
                        in: dataDict,
                        currentUserId: currentUser?.id
                    )
                    recordUnreadMessage(
                        channelId: incoming.channelId,
                        guildId: channelToGuildId[incoming.channelId] ?? selectedGuildId,
                        messageId: incoming.id,
                        isMention: isMention
                    )
                }

                if incoming.channelId == selectedChannelId {
                    if !messages.contains(where: { $0.id == incoming.id }) {
                        messages.append(incoming)
                        if messages.count > Self.maxCachedMessages {
                            messages.removeFirst(messages.count - Self.maxCachedMessages)
                        }
                    }
                    prefetchAvatars(for: [incoming])
                    prefetchAttachmentImages(for: [incoming])
                }

            case "MESSAGE_UPDATE":
                guard let dataDict = dataDict else { return }
                let fallbackId = (dataDict["channel_id"] as? String)
                    ?? subscribedMessageChannelId
                    ?? selectedChannelId
                    ?? ""
                guard let updated = DiscordRPCClient.parseSingleMessage(
                    from: dataDict,
                    fallbackChannelId: fallbackId
                ) else {
                    return
                }
                registerDiscoveredThreads(from: [updated], fallbackParentId: updated.channelId)
                harvestMentionCandidates(
                    from: [updated],
                    guildId: channelToGuildId[updated.channelId] ?? selectedGuildId
                )
                if updated.channelId == selectedChannelId,
                   let index = messages.firstIndex(where: { $0.id == updated.id }) {
                    messages[index] = updated
                    prefetchAvatars(for: [updated])
                    prefetchAttachmentImages(for: [updated])
                }

            case "MESSAGE_DELETE":
                guard let dataDict = dataDict else { return }
                let messageDict = dataDict["message"] as? [String: Any]
                guard let deletedId = (messageDict?["id"] as? String) ?? (dataDict["id"] as? String),
                      !deletedId.isEmpty else {
                    return
                }
                let channelId = (dataDict["channel_id"] as? String)
                    ?? (messageDict?["channel_id"] as? String)
                    ?? subscribedMessageChannelId
                    ?? selectedChannelId
                if channelId == selectedChannelId {
                    messages.removeAll(where: { $0.id == deletedId })
                }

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
