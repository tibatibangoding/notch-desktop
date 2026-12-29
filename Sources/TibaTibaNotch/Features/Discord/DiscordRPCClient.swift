import Darwin
import Foundation

public struct DiscordRPCStatus: Sendable, Equatable {
    public let isDesktopAppAvailable: Bool
    public let socketPath: String?
    public let lastCheckedAt: Date

    public init(
        isDesktopAppAvailable: Bool,
        socketPath: String? = nil,
        lastCheckedAt: Date = Date()
    ) {
        self.isDesktopAppAvailable = isDesktopAppAvailable
        self.socketPath = socketPath
        self.lastCheckedAt = lastCheckedAt
    }
}

public enum DiscordIPCOpcode: UInt32, Sendable {
    case handshake = 0
    case frame = 1
    case close = 2
    case ping = 3
    case pong = 4
}

public struct DiscordIPCFrame: Equatable, Sendable {
    public let opcode: DiscordIPCOpcode
    public let payload: Data

    public init(opcode: DiscordIPCOpcode, payload: Data) {
        self.opcode = opcode
        self.payload = payload
    }
}

public enum DiscordIPCEvent: Sendable {
    case frame(cmd: String?, evt: String?, dataJSON: Data?)
    case disconnected(String?)
}

public struct DiscordNotificationPayload: Sendable, Equatable {
    public let channelId: String
    public let title: String
    public let body: String
    public let message: DiscordMessageItem?
    public let isMentionOrDirect: Bool

    public init(
        channelId: String,
        title: String,
        body: String,
        message: DiscordMessageItem? = nil,
        isMentionOrDirect: Bool = false
    ) {
        self.channelId = channelId
        self.title = title
        self.body = body
        self.message = message
        self.isMentionOrDirect = isMentionOrDirect
    }
}

public enum DiscordRPCError: LocalizedError, Sendable {
    case socketNotFound
    case notConnected
    case connectionClosed
    case timeout
    case rpcError(code: Int, message: String)
    case oauthFailed(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .socketNotFound:
            return "Discord Desktop app is not running or its local IPC socket could not be found."
        case .notConnected:
            return "Not connected to Discord Desktop local RPC."
        case .connectionClosed:
            return "The connection to Discord Desktop closed."
        case .timeout:
            return "Timed out waiting for a response from Discord Desktop."
        case .rpcError(let code, let message):
            return "Discord RPC error (\(code)): \(message)"
        case .oauthFailed(let message):
            return "Discord OAuth failed: \(message)"
        case .invalidResponse:
            return "Received an invalid response from Discord Desktop."
        }
    }
}

/// Full binary Unix domain socket Local IPC client for Discord Desktop RPC.
public actor DiscordRPCClient {
    private static let socketRange = 0...9
    private static let headerSize = 8
    private static let maxPayloadSize: UInt32 = 16 * 1024 * 1024
    private static let tokenEndpoint = URL(string: "https://discord.com/api/oauth2/token")!

    private var eventHandler: (@Sendable (DiscordIPCEvent) -> Void)?
    private var transport: DiscordIPCTransport?
    private var readBuffer = Data()
    private var isSessionActive = false
    private var sessionGeneration: UInt64 = 0
    private var eventConsumerTask: Task<Void, Never>?

    private var pendingRequests: [String: CheckedContinuation<Data, Error>] = [:]
    private var pendingTimeoutTasks: [String: Task<Void, Never>] = [:]
    private var readyContinuation: CheckedContinuation<DiscordUserProfile?, Error>?
    private var readyTimeoutTask: Task<Void, Never>?

    public init() {}

    // MARK: - Socket Probe

    public func probe() -> DiscordRPCStatus {
        let now = Date()
        for path in Self.candidateSocketPaths() {
            if Self.isLiveUnixSocket(atPath: path) {
                return DiscordRPCStatus(
                    isDesktopAppAvailable: true,
                    socketPath: path,
                    lastCheckedAt: now
                )
            }
        }
        return DiscordRPCStatus(
            isDesktopAppAvailable: false,
            socketPath: nil,
            lastCheckedAt: now
        )
    }

    // MARK: - Pure Framing & Parsing Helpers

    public nonisolated static func encodeFrame(
        opcode: DiscordIPCOpcode,
        jsonObject: [String: Any]
    ) throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: jsonObject, options: [])
        return encodeFrame(opcode: opcode, payload: payload)
    }

    public nonisolated static func encodeFrame(
        opcode: DiscordIPCOpcode,
        payload: Data
    ) -> Data {
        var rawOpcode = opcode.rawValue.littleEndian
        var rawLength = UInt32(payload.count).littleEndian
        var frame = Data(capacity: headerSize + payload.count)
        withUnsafeBytes(of: &rawOpcode) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: &rawLength) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    public nonisolated static func decodeFrame(from buffer: inout Data) -> DiscordIPCFrame? {
        guard buffer.count >= headerSize else {
            return nil
        }

        let start = buffer.startIndex
        let rawOpcode = readUInt32LE(from: buffer, at: start)
        let payloadLength = readUInt32LE(from: buffer, at: start + 4)

        guard payloadLength <= maxPayloadSize else {
            return nil
        }

        let totalLength = headerSize + Int(payloadLength)
        guard buffer.count >= totalLength else {
            return nil
        }

        guard let opcode = DiscordIPCOpcode(rawValue: rawOpcode) else {
            return nil
        }

        let payloadStart = start + headerSize
        let payloadEnd = payloadStart + Int(payloadLength)
        let payload = Data(buffer[payloadStart..<payloadEnd])

        buffer.removeSubrange(start..<payloadEnd)
        return DiscordIPCFrame(opcode: opcode, payload: payload)
    }

    public nonisolated static func parseReadyUser(from json: [String: Any]) -> DiscordUserProfile? {
        let userDict: [String: Any]?
        if let data = json["data"] as? [String: Any],
           let nestedUser = data["user"] as? [String: Any] {
            userDict = nestedUser
        } else if let directUser = json["user"] as? [String: Any] {
            userDict = directUser
        } else if json["id"] != nil && json["username"] != nil {
            userDict = json
        } else {
            userDict = nil
        }

        guard let user = userDict,
              let id = nonEmptyString(user["id"]),
              let username = nonEmptyString(user["username"]) else {
            return nil
        }

        let displayName = nonEmptyString(user["global_name"])
            ?? nonEmptyString(user["display_name"])
            ?? username
        let avatarHash = nonEmptyString(user["avatar"])

        return DiscordUserProfile(
            id: id,
            username: username,
            displayName: displayName,
            avatarHash: avatarHash
        )
    }

    public nonisolated static func parseAuthenticatedScopes(from json: [String: Any]) -> [String] {
        let rawScopes: [String]?
        if let data = json["data"] as? [String: Any],
           let nested = data["scopes"] as? [String] {
            rawScopes = nested
        } else if let direct = json["scopes"] as? [String] {
            rawScopes = direct
        } else {
            rawScopes = nil
        }

        guard let scopes = rawScopes else {
            return []
        }

        return scopes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public nonisolated static func resolveGuildIconURL(
        guildId: String,
        iconURLString: String?,
        iconHash: String?
    ) -> URL? {
        if let rawURL = nonEmptyString(iconURLString),
           let normalized = normalizeDiscordCDNImageURL(rawURL, defaultSize: 128) {
            return normalized
        }

        if let hash = nonEmptyString(iconHash),
           let trimmedGuildId = nonEmptyString(guildId) {
            return URL(string: "https://cdn.discordapp.com/icons/\(trimmedGuildId)/\(hash).png?size=128")
        }

        return nil
    }

    public nonisolated static func resolveUserAvatarURL(
        userId: String?,
        avatarURLString: String? = nil,
        avatarHash: String?
    ) -> URL? {
        if let rawURL = nonEmptyString(avatarURLString),
           let normalized = normalizeDiscordCDNImageURL(rawURL, defaultSize: 64) {
            return normalized
        }

        if let trimmedUserId = nonEmptyString(userId),
           let hash = nonEmptyString(avatarHash) {
            return URL(string: "https://cdn.discordapp.com/avatars/\(trimmedUserId)/\(hash).png?size=64")
        }

        return nil
    }

    private nonisolated static func normalizeDiscordCDNImageURL(
        _ rawURLString: String,
        defaultSize: Int
    ) -> URL? {
        guard var components = URLComponents(string: rawURLString),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }

        let isDiscordCDN = host.contains("cdn.discordapp.com") || host.contains("media.discordapp.net")
        if isDiscordCDN {
            let ext = (components.path as NSString).pathExtension.lowercased()
            if ext == "webp" || ext == "gif" {
                let basePath = (components.path as NSString).deletingPathExtension
                components.path = "\(basePath).png"
                var items = components.queryItems ?? []
                if let sizeIndex = items.firstIndex(where: { $0.name.lowercased() == "size" }) {
                    items[sizeIndex].value = String(defaultSize)
                } else {
                    items.append(URLQueryItem(name: "size", value: String(defaultSize)))
                }
                components.queryItems = items
            }
        }

        return components.url
    }

    public nonisolated static func parseVoiceSettings(
        from data: [String: Any]
    ) -> (isMuted: Bool, isDeafened: Bool, inputVolume: Double, outputVolume: Double)? {
        let hasMute = data["mute"] is Bool
        let hasDeaf = data["deaf"] is Bool
        let inputDict = data["input"] as? [String: Any]
        let outputDict = data["output"] as? [String: Any]

        guard hasMute || hasDeaf || inputDict != nil || outputDict != nil else {
            return nil
        }

        let isMuted = (data["mute"] as? Bool) ?? false
        let isDeafened = (data["deaf"] as? Bool) ?? false
        let inputVolume = numericValue(inputDict?["volume"]) ?? 100.0
        let outputVolume = numericValue(outputDict?["volume"]) ?? 100.0

        return (
            isMuted: isMuted,
            isDeafened: isDeafened,
            inputVolume: inputVolume,
            outputVolume: outputVolume
        )
    }

    public nonisolated static func parseSelectedVoiceChannel(
        from data: [String: Any]
    ) -> DiscordVoiceState {
        let channelId = nonEmptyString(data["id"])
        let channelName = nonEmptyString(data["name"])
        guard channelId != nil || channelName != nil else {
            return .disconnected
        }

        let guildId = nonEmptyString(data["guild_id"])
        let guildName = nonEmptyString(data["guild_name"])

        var participants: [DiscordVoiceParticipant] = []
        if let rawVoiceStates = data["voice_states"] as? [[String: Any]] {
            participants.reserveCapacity(rawVoiceStates.count)
            for entry in rawVoiceStates {
                guard let user = entry["user"] as? [String: Any],
                      let userId = nonEmptyString(user["id"]) else {
                    continue
                }
                let username = nonEmptyString(user["username"]) ?? userId
                let displayName = nonEmptyString(entry["nick"])
                    ?? nonEmptyString(user["global_name"])
                    ?? nonEmptyString(user["display_name"])
                    ?? username

                let nestedState = entry["voice_state"] as? [String: Any]
                let isMuted = (nestedState?["mute"] as? Bool) ?? (entry["mute"] as? Bool) ?? false
                let isDeafened = (nestedState?["deaf"] as? Bool) ?? (entry["deaf"] as? Bool) ?? false
                let isSelfMuted = (nestedState?["self_mute"] as? Bool) ?? false
                let isSelfDeafened = (nestedState?["self_deaf"] as? Bool) ?? false

                participants.append(
                    DiscordVoiceParticipant(
                        id: userId,
                        username: username,
                        displayName: displayName,
                        isMuted: isMuted,
                        isDeafened: isDeafened,
                        isSelfMuted: isSelfMuted,
                        isSelfDeafened: isSelfDeafened
                    )
                )
            }
        }

        return DiscordVoiceState(
            isConnected: true,
            channelName: channelName,
            guildName: guildName,
            isMuted: false,
            isDeafened: false,
            channelId: channelId,
            guildId: guildId,
            participants: participants
        )
    }

    public nonisolated static func parseGuilds(from data: [String: Any]) -> [DiscordGuildSummary] {
        guard let rawGuilds = data["guilds"] as? [[String: Any]] else {
            return []
        }

        var results: [DiscordGuildSummary] = []
        results.reserveCapacity(rawGuilds.count)

        for entry in rawGuilds {
            guard let id = nonEmptyString(entry["id"]),
                  let name = nonEmptyString(entry["name"]) else {
                continue
            }
            let iconHash = nonEmptyString(entry["icon"])
            let iconURLString = nonEmptyString(entry["icon_url"])
            let iconURL = resolveGuildIconURL(
                guildId: id,
                iconURLString: iconURLString,
                iconHash: iconHash
            )
            let initials = makeGuildInitials(from: name)
            results.append(
                DiscordGuildSummary(
                    id: id,
                    name: name,
                    iconHash: iconHash,
                    iconURL: iconURL,
                    initials: initials
                )
            )
        }

        return results
    }

    public nonisolated static func parseGuildDetail(
        from data: [String: Any]
    ) -> (id: String, name: String, iconHash: String?, iconURL: URL?)? {
        guard let id = nonEmptyString(data["id"]),
              let name = nonEmptyString(data["name"]) else {
            return nil
        }

        let iconHash = nonEmptyString(data["icon"])
        let iconURLString = nonEmptyString(data["icon_url"])
        let iconURL = resolveGuildIconURL(
            guildId: id,
            iconURLString: iconURLString,
            iconHash: iconHash
        )

        return (id: id, name: name, iconHash: iconHash, iconURL: iconURL)
    }

    public nonisolated static func parseSingleChannelSummary(
        from data: [String: Any],
        fallbackGuildId: String
    ) -> DiscordChannelSummary? {
        guard let id = nonEmptyString(data["id"]),
              let name = nonEmptyString(data["name"]),
              let type = intValue(data["type"]) else {
            return nil
        }
        // Keep text (0), announcement (5), voice (2), stage (13), category (4), and thread (10, 11, 12) channels.
        guard type == 0 || type == 5 || type == 2 || type == 13 || type == 4
                || type == 10 || type == 11 || type == 12 else {
            return nil
        }
        let resolvedGuildId = nonEmptyString(data["guild_id"]) ?? fallbackGuildId
        let position = intValue(data["position"])
        var parentId = nonEmptyString(data["parent_id"]) ?? nonEmptyString(data["parentId"])
        if parentId == nil, (type == 10 || type == 11 || type == 12),
           let messages = data["messages"] as? [[String: Any]] {
            for msg in messages {
                if intValue(msg["type"]) == 21,
                   let ref = msg["message_reference"] as? [String: Any],
                   let refChannelId = nonEmptyString(ref["channel_id"]),
                   refChannelId != id {
                    parentId = refChannelId
                    break
                }
            }
        }
        let messageCount = intValue(data["message_count"])
        return DiscordChannelSummary(
            id: id,
            guildId: resolvedGuildId,
            name: name,
            type: type,
            position: position,
            parentId: parentId,
            messageCount: messageCount
        )
    }

    public nonisolated static func extractParentChannelName(
        fromNotificationTitle title: String
    ) -> String? {
        let scalars = Array(title.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "#" {
                let isValidBoundary: Bool
                if i == 0 {
                    isValidBoundary = true
                } else {
                    let prev = scalars[i - 1]
                    isValidBoundary = prev.properties.isWhitespace || prev == "("
                }

                if isValidBoundary {
                    let slugStart = i + 1
                    var j = slugStart
                    var hasASCIILetter = false
                    while j < scalars.count {
                        let s = scalars[j]
                        let isUpper = (s.value >= 0x41 && s.value <= 0x5A)
                        let isLower = (s.value >= 0x61 && s.value <= 0x7A)
                        let isDigit = (s.value >= 0x30 && s.value <= 0x39)
                        let isPunct = (s == "_" || s == "-")
                        if isUpper || isLower {
                            hasASCIILetter = true
                            j += 1
                        } else if isDigit || isPunct {
                            j += 1
                        } else {
                            break
                        }
                    }
                    let length = j - slugStart
                    if length >= 1 && length <= 100 && hasASCIILetter {
                        var result = String.UnicodeScalarView()
                        result.append(contentsOf: scalars[slugStart..<j])
                        return String(result)
                    }
                    i = j
                    continue
                }
            }
            i += 1
        }
        return nil
    }

    public nonisolated static func mergeHydratedChannel(
        base: DiscordChannelSummary,
        hydrated: DiscordChannelSummary
    ) -> DiscordChannelSummary {
        DiscordChannelSummary(
            id: base.id,
            guildId: hydrated.guildId ?? base.guildId,
            name: hydrated.name.isEmpty ? base.name : hydrated.name,
            type: hydrated.type,
            position: hydrated.position ?? base.position,
            parentId: hydrated.parentId ?? base.parentId,
            messageCount: hydrated.messageCount ?? base.messageCount
        )
    }

    public nonisolated static func parseDiscoveredThreads(
        from data: [String: Any],
        fallbackParentId: String,
        fallbackGuildId: String
    ) -> [DiscordChannelSummary] {
        guard let rawMessages = data["messages"] as? [[String: Any]] else {
            return []
        }

        let normalizedFallbackParentId = nonEmptyTrimmed(fallbackParentId)
        let normalizedFallbackGuildId = nonEmptyTrimmed(fallbackGuildId)

        var orderedIds: [String] = []
        var byId: [String: DiscordChannelSummary] = [:]

        func record(_ candidate: DiscordChannelSummary) {
            guard let existing = byId[candidate.id] else {
                orderedIds.append(candidate.id)
                byId[candidate.id] = candidate
                return
            }
            let preferCandidateParent = nonEmptyTrimmed(existing.parentId ?? "") == nil
                && nonEmptyTrimmed(candidate.parentId ?? "") != nil
            let preferCandidateCount = existing.messageCount == nil && candidate.messageCount != nil
            let preferred = (preferCandidateParent || preferCandidateCount) ? candidate : existing
            let secondary = (preferCandidateParent || preferCandidateCount) ? existing : candidate
            byId[candidate.id] = DiscordChannelSummary(
                id: preferred.id,
                guildId: nonEmptyTrimmed(preferred.guildId ?? "") ?? nonEmptyTrimmed(secondary.guildId ?? ""),
                name: nonEmptyTrimmed(preferred.name) ?? nonEmptyTrimmed(secondary.name) ?? preferred.name,
                type: preferred.type,
                position: preferred.position ?? secondary.position,
                parentId: nonEmptyTrimmed(preferred.parentId ?? "") ?? nonEmptyTrimmed(secondary.parentId ?? ""),
                messageCount: preferred.messageCount ?? secondary.messageCount
            )
        }

        for entry in rawMessages {
            if let threadDict = entry["thread"] as? [String: Any],
               let threadId = nonEmptyString(threadDict["id"]),
               let threadName = nonEmptyString(threadDict["name"]) {
                let thread = DiscordChannelSummary(
                    id: threadId,
                    guildId: nonEmptyString(threadDict["guild_id"]) ?? normalizedFallbackGuildId,
                    name: threadName,
                    type: intValue(threadDict["type"]) ?? 11,
                    position: intValue(threadDict["position"]),
                    parentId: nonEmptyString(threadDict["parent_id"])
                        ?? nonEmptyString(threadDict["parentId"])
                        ?? normalizedFallbackParentId,
                    messageCount: intValue(threadDict["message_count"])
                )
                record(thread)
            } else if intValue(entry["type"]) == 18,
                      let ref = entry["message_reference"] as? [String: Any],
                      let threadId = nonEmptyString(ref["channel_id"]),
                      let threadName = nonEmptyString(entry["content"]) {
                let thread = DiscordChannelSummary(
                    id: threadId,
                    guildId: nonEmptyString(ref["guild_id"]) ?? normalizedFallbackGuildId,
                    name: threadName,
                    type: 11,
                    parentId: normalizedFallbackParentId
                )
                record(thread)
            }
        }

        return orderedIds.compactMap { byId[$0] }
    }

    public nonisolated static func mergeChannelSummaries(
        primary: [DiscordChannelSummary],
        discoveredChannels: [DiscordChannelSummary],
        discoveredThreads: [DiscordChannelSummary]
    ) -> [DiscordChannelSummary] {
        var orderedIds: [String] = []
        var byId: [String: DiscordChannelSummary] = [:]

        func merge(_ incoming: DiscordChannelSummary) {
            guard let existing = byId[incoming.id] else {
                orderedIds.append(incoming.id)
                byId[incoming.id] = incoming
                return
            }
            byId[incoming.id] = DiscordChannelSummary(
                id: existing.id,
                guildId: nonEmptyTrimmed(existing.guildId ?? "") ?? nonEmptyTrimmed(incoming.guildId ?? ""),
                name: nonEmptyTrimmed(existing.name) ?? nonEmptyTrimmed(incoming.name) ?? existing.name,
                type: existing.type,
                position: existing.position ?? incoming.position,
                parentId: nonEmptyTrimmed(existing.parentId ?? "") ?? nonEmptyTrimmed(incoming.parentId ?? ""),
                messageCount: existing.messageCount ?? incoming.messageCount
            )
        }

        for item in primary {
            merge(item)
        }
        for item in discoveredChannels {
            merge(item)
        }
        for item in discoveredThreads {
            merge(item)
        }

        return orderedIds.compactMap { byId[$0] }
    }

    private nonisolated static func compareOptionalPositionAndId(
        lhsPos: Int?,
        lhsId: String,
        lhsOffset: Int,
        rhsPos: Int?,
        rhsId: String,
        rhsOffset: Int
    ) -> Bool {
        switch (lhsPos, rhsPos) {
        case let (l?, r?):
            if l != r {
                return l < r
            }
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            break
        }

        if let lhsSnowflake = UInt64(lhsId),
           let rhsSnowflake = UInt64(rhsId),
           lhsSnowflake != rhsSnowflake {
            return lhsSnowflake < rhsSnowflake
        }

        return lhsOffset < rhsOffset
    }

    public nonisolated static func organizeThreadsByParent(
        from channels: [DiscordChannelSummary]
    ) -> (threadsByParentId: [String: [DiscordChannelSummary]], orphanThreads: [DiscordChannelSummary]) {
        typealias IndexedThread = (offset: Int, thread: DiscordChannelSummary)

        let primaryChannelIds = Set(
            channels
                .filter { $0.isText || $0.isVoice }
                .map(\.id)
        )

        var seenThreadIds: Set<String> = []
        var grouped: [String: [IndexedThread]] = [:]
        var orphans: [IndexedThread] = []

        for (offset, summary) in channels.enumerated() {
            guard summary.isThread, seenThreadIds.insert(summary.id).inserted else {
                continue
            }
            if let parentId = summary.parentId, primaryChannelIds.contains(parentId) {
                grouped[parentId, default: []].append((offset: offset, thread: summary))
            } else {
                orphans.append((offset: offset, thread: summary))
            }
        }

        func sortThreads(_ items: [IndexedThread]) -> [DiscordChannelSummary] {
            items.sorted { lhs, rhs in
                compareOptionalPositionAndId(
                    lhsPos: lhs.thread.position,
                    lhsId: lhs.thread.id,
                    lhsOffset: lhs.offset,
                    rhsPos: rhs.thread.position,
                    rhsId: rhs.thread.id,
                    rhsOffset: rhs.offset
                )
            }
            .map(\.thread)
        }

        var sortedByParent: [String: [DiscordChannelSummary]] = [:]
        for (parentId, items) in grouped {
            sortedByParent[parentId] = sortThreads(items)
        }

        return (
            threadsByParentId: sortedByParent,
            orphanThreads: sortThreads(orphans)
        )
    }

    public nonisolated static func organizeChannelSections(
        channels: [DiscordChannelSummary],
        extraCategories: [DiscordChannelSummary] = []
    ) -> (channels: [DiscordChannelSummary], sections: [DiscordChannelSection], missingParentIds: [String]) {
        typealias IndexedChannel = (offset: Int, channel: DiscordChannelSummary)

        var categoryById: [String: IndexedChannel] = [:]
        var leafChannels: [IndexedChannel] = []
        leafChannels.reserveCapacity(channels.count)

        for (offset, summary) in channels.enumerated() {
            if summary.isCategory {
                if categoryById[summary.id] == nil {
                    categoryById[summary.id] = (offset: offset, channel: summary)
                }
            } else if !summary.isThread {
                leafChannels.append((offset: offset, channel: summary))
            }
        }

        let extraBaseOffset = channels.count
        for (extraIndex, category) in extraCategories.enumerated() {
            guard category.isCategory else { continue }
            if categoryById[category.id] == nil {
                categoryById[category.id] = (offset: extraBaseOffset + extraIndex, channel: category)
            }
        }

        func sortLeafChannels(_ items: [IndexedChannel]) -> [DiscordChannelSummary] {
            items.sorted { lhs, rhs in
                let lhsIsText = lhs.channel.isText
                let rhsIsText = rhs.channel.isText
                if lhsIsText != rhsIsText {
                    return lhsIsText
                }
                return compareOptionalPositionAndId(
                    lhsPos: lhs.channel.position,
                    lhsId: lhs.channel.id,
                    lhsOffset: lhs.offset,
                    rhsPos: rhs.channel.position,
                    rhsId: rhs.channel.id,
                    rhsOffset: rhs.offset
                )
            }
            .map(\.channel)
        }

        let sortedCategories = categoryById.values
            .sorted { lhs, rhs in
                compareOptionalPositionAndId(
                    lhsPos: lhs.channel.position,
                    lhsId: lhs.channel.id,
                    lhsOffset: lhs.offset,
                    rhsPos: rhs.channel.position,
                    rhsId: rhs.channel.id,
                    rhsOffset: rhs.offset
                )
            }
            .map(\.channel)

        var missingParentIds: [String] = []
        var seenMissingParentIds: Set<String> = []
        for item in leafChannels {
            guard let parentId = item.channel.parentId else { continue }
            if categoryById[parentId] == nil && seenMissingParentIds.insert(parentId).inserted {
                missingParentIds.append(parentId)
            }
        }

        let threadGroups = organizeThreadsByParent(from: channels)
        let orphanThreads = threadGroups.orphanThreads

        let hasMatchedCategory = !sortedCategories.isEmpty && leafChannels.contains { item in
            guard let parentId = item.channel.parentId else { return false }
            return categoryById[parentId] != nil
        }

        if hasMatchedCategory {
            var sections: [DiscordChannelSection] = []
            var uncategorized: [IndexedChannel] = []
            var childrenByCategoryId: [String: [IndexedChannel]] = [:]

            for item in leafChannels {
                if let parentId = item.channel.parentId, categoryById[parentId] != nil {
                    childrenByCategoryId[parentId, default: []].append(item)
                } else {
                    uncategorized.append(item)
                }
            }

            if !uncategorized.isEmpty {
                sections.append(
                    DiscordChannelSection(
                        id: "uncategorized",
                        title: nil,
                        channels: sortLeafChannels(uncategorized)
                    )
                )
            }

            for category in sortedCategories {
                guard let children = childrenByCategoryId[category.id], !children.isEmpty else {
                    continue
                }
                sections.append(
                    DiscordChannelSection(
                        id: category.id,
                        title: category.name,
                        channels: sortLeafChannels(children)
                    )
                )
            }

            if !orphanThreads.isEmpty {
                sections.append(
                    DiscordChannelSection(
                        id: "threads",
                        title: "THREADS",
                        channels: orphanThreads
                    )
                )
            }

            let orderedChannels = sections.flatMap(\.channels)
            return (channels: orderedChannels, sections: sections, missingParentIds: missingParentIds)
        } else {
            let sortedText = sortLeafChannels(leafChannels.filter { $0.channel.isText })
            let sortedVoice = sortLeafChannels(leafChannels.filter { $0.channel.isVoice })

            var sections: [DiscordChannelSection] = []
            if !sortedText.isEmpty {
                sections.append(
                    DiscordChannelSection(
                        id: "text",
                        title: "TEXT CHANNELS",
                        channels: sortedText
                    )
                )
            }
            if !orphanThreads.isEmpty {
                sections.append(
                    DiscordChannelSection(
                        id: "threads",
                        title: "THREADS",
                        channels: orphanThreads
                    )
                )
            }
            if !sortedVoice.isEmpty {
                sections.append(
                    DiscordChannelSection(
                        id: "voice",
                        title: "VOICE CHANNELS",
                        channels: sortedVoice
                    )
                )
            }

            return (
                channels: sortedText + orphanThreads + sortedVoice,
                sections: sections,
                missingParentIds: missingParentIds
            )
        }
    }

    public nonisolated static func parseChannelSections(
        from data: [String: Any],
        guildId: String,
        extraCategories: [DiscordChannelSummary] = []
    ) -> (channels: [DiscordChannelSummary], sections: [DiscordChannelSection], missingParentIds: [String]) {
        guard let rawChannels = data["channels"] as? [[String: Any]] else {
            return (channels: [], sections: [], missingParentIds: [])
        }

        let parsed = rawChannels.compactMap { entry in
            parseSingleChannelSummary(from: entry, fallbackGuildId: guildId)
        }
        return organizeChannelSections(channels: parsed, extraCategories: extraCategories)
    }

    public nonisolated static func parseChannels(
        from data: [String: Any],
        guildId: String
    ) -> [DiscordChannelSummary] {
        parseChannelSections(from: data, guildId: guildId).channels
    }

    public nonisolated static func parseChannelMessages(
        from data: [String: Any],
        channelId: String
    ) -> [DiscordMessageItem] {
        guard let rawMessages = data["messages"] as? [[String: Any]] else {
            return []
        }

        let indexed = rawMessages.enumerated().compactMap { offset, entry -> (offset: Int, item: DiscordMessageItem)? in
            guard let item = parseMessageDictionary(entry, fallbackChannelId: channelId) else {
                return nil
            }
            return (offset: offset, item: item)
        }

        let sorted = indexed.sorted { lhs, rhs in
            if let lhsDate = lhs.item.timestamp, let rhsDate = rhs.item.timestamp {
                if lhsDate != rhsDate {
                    return lhsDate < rhsDate
                }
            }
            if lhs.item.id.count == rhs.item.id.count && lhs.item.id != rhs.item.id {
                return lhs.item.id < rhs.item.id
            }
            return lhs.offset < rhs.offset
        }

        return sorted.map(\.item)
    }

    public nonisolated static func parseSingleMessage(
        from data: [String: Any],
        fallbackChannelId: String
    ) -> DiscordMessageItem? {
        guard let messageDict = data["message"] as? [String: Any] else {
            return nil
        }
        return parseMessageDictionary(messageDict, fallbackChannelId: fallbackChannelId)
    }

    public nonisolated static func isMessageMentioningUser(
        in data: [String: Any],
        currentUserId: String?
    ) -> Bool {
        let messageDict = (data["message"] as? [String: Any]) ?? data
        if (messageDict["mention_everyone"] as? Bool) == true {
            return true
        }
        if let targetId = nonEmptyString(currentUserId),
           let mentions = messageDict["mentions"] as? [[String: Any]],
           mentions.contains(where: { nonEmptyString($0["id"]) == targetId }) {
            return true
        }
        return false
    }

    public nonisolated static func parseNotificationCreate(
        from data: [String: Any],
        currentUserId: String? = nil
    ) -> DiscordNotificationPayload? {
        guard let channelId = nonEmptyString(data["channel_id"]) else {
            return nil
        }

        let title = nonEmptyString(data["title"]) ?? "Discord"
        let body = nonEmptyString(data["body"]) ?? ""
        let message = parseSingleMessage(from: data, fallbackChannelId: channelId)

        var isMentionOrDirect = false
        if let messageDict = data["message"] as? [String: Any] {
            if isMessageMentioningUser(in: data, currentUserId: currentUserId) {
                isMentionOrDirect = true
            } else if nonEmptyString(messageDict["guild_id"]) == nil && !title.contains("#") {
                isMentionOrDirect = true
            }
        }

        return DiscordNotificationPayload(
            channelId: channelId,
            title: title,
            body: body,
            message: message,
            isMentionOrDirect: isMentionOrDirect
        )
    }

    public nonisolated static func parseGuildMentionCandidates(
        from data: [String: Any],
        guildId: String
    ) -> [DiscordMentionCandidate] {
        var results: [DiscordMentionCandidate] = []
        var indexById: [String: Int] = [:]
        var hasNickById: [String: Bool] = [:]

        func appendOrEnrich(_ candidate: DiscordMentionCandidate, hasServerNick: Bool) {
            if let existingIndex = indexById[candidate.id] {
                let existing = results[existingIndex]
                let existingHasNick = hasNickById[candidate.id] ?? false
                let mergedAvatar = existing.avatarURL ?? candidate.avatarURL
                let useIncomingDisplay = !existingHasNick && hasServerNick
                let mergedDisplay = useIncomingDisplay ? candidate.displayName : existing.displayName
                let mergedUsername = existing.username == existing.id ? candidate.username : existing.username
                let mergedRoleColor = existing.roleColorHex ?? candidate.roleColorHex
                results[existingIndex] = DiscordMentionCandidate(
                    id: existing.id,
                    displayName: mergedDisplay,
                    username: mergedUsername,
                    avatarURL: mergedAvatar,
                    isSpecial: existing.isSpecial,
                    isBot: existing.isBot || candidate.isBot,
                    isRole: existing.isRole,
                    roleColorHex: mergedRoleColor
                )
                if useIncomingDisplay {
                    hasNickById[candidate.id] = true
                }
                return
            }
            indexById[candidate.id] = results.count
            hasNickById[candidate.id] = hasServerNick
            results.append(candidate)
        }

        if let rawMembers = data["members"] as? [[String: Any]] {
            for entry in rawMembers {
                let userDict = (entry["user"] as? [String: Any]) ?? entry
                let nick = nonEmptyString(entry["nick"])
                if let candidate = parseUserMentionCandidate(from: userDict, nickOverride: nick) {
                    appendOrEnrich(candidate, hasServerNick: nick != nil)
                }
            }
        }

        if let rawRecipients = data["recipients"] as? [[String: Any]] {
            for userDict in rawRecipients {
                if let candidate = parseUserMentionCandidate(from: userDict) {
                    appendOrEnrich(candidate, hasServerNick: false)
                }
            }
        }

        if let rawVoiceStates = data["voice_states"] as? [[String: Any]] {
            for entry in rawVoiceStates {
                let memberDict = entry["member"] as? [String: Any]
                guard let userDict = (entry["user"] as? [String: Any]) ?? (memberDict?["user"] as? [String: Any]) else {
                    continue
                }
                let nick = nonEmptyString(entry["nick"]) ?? nonEmptyString(memberDict?["nick"])
                if let candidate = parseUserMentionCandidate(from: userDict, nickOverride: nick) {
                    appendOrEnrich(candidate, hasServerNick: nick != nil)
                }
            }
        }

        if let rawRoles = data["roles"] as? [[String: Any]] {
            for role in rawRoles {
                guard let roleId = nonEmptyString(role["id"]),
                      let name = nonEmptyString(role["name"]),
                      roleId != guildId,
                      name != "@everyone",
                      (role["mentionable"] as? Bool) == true else {
                    continue
                }
                let roleCandidate = DiscordMentionCandidate(
                    id: "role:\(roleId)",
                    displayName: name,
                    username: name,
                    avatarURL: nil,
                    isSpecial: false,
                    isBot: false,
                    isRole: true,
                    roleColorHex: parseColorHex(from: role["color"])
                )
                appendOrEnrich(roleCandidate, hasServerNick: false)
            }
        }

        return results
    }

    public nonisolated static func parseChannelMentionCandidates(
        from data: [String: Any]
    ) -> [DiscordMentionCandidate] {
        var results: [DiscordMentionCandidate] = []
        var indexById: [String: Int] = [:]
        var hasNickById: [String: Bool] = [:]

        func appendOrEnrich(_ candidate: DiscordMentionCandidate, hasServerNick: Bool) {
            if let existingIndex = indexById[candidate.id] {
                let existing = results[existingIndex]
                let existingHasNick = hasNickById[candidate.id] ?? false
                let mergedAvatar = existing.avatarURL ?? candidate.avatarURL
                let useIncomingDisplay = !existingHasNick && hasServerNick
                let mergedDisplay = useIncomingDisplay ? candidate.displayName : existing.displayName
                let mergedUsername = existing.username == existing.id ? candidate.username : existing.username
                results[existingIndex] = DiscordMentionCandidate(
                    id: existing.id,
                    displayName: mergedDisplay,
                    username: mergedUsername,
                    avatarURL: mergedAvatar,
                    isSpecial: existing.isSpecial,
                    isBot: existing.isBot || candidate.isBot,
                    isRole: existing.isRole,
                    roleColorHex: existing.roleColorHex ?? candidate.roleColorHex
                )
                if useIncomingDisplay {
                    hasNickById[candidate.id] = true
                }
                return
            }
            indexById[candidate.id] = results.count
            hasNickById[candidate.id] = hasServerNick
            results.append(candidate)
        }

        func harvestMessageAuthorsAndMentions(_ entry: [String: Any]) {
            let webhookId = nonEmptyString(entry["webhook_id"])
            let memberDict = entry["member"] as? [String: Any]
            let nick = nonEmptyString(entry["nick"]) ?? nonEmptyString(memberDict?["nick"])

            if let authorDict = entry["author"] as? [String: Any],
               let authorId = nonEmptyString(authorDict["id"]),
               !(webhookId != nil && authorId == webhookId) {
                let effectiveNick = nick ?? nonEmptyString(authorDict["nick"])
                if let authorCandidate = parseUserMentionCandidate(from: authorDict, nickOverride: effectiveNick) {
                    appendOrEnrich(authorCandidate, hasServerNick: effectiveNick != nil)
                }
            }

            if let rawMentions = entry["mentions"] as? [[String: Any]] {
                for rawMention in rawMentions {
                    let mentionNick = nonEmptyString(rawMention["nick"])
                        ?? nonEmptyString((rawMention["member"] as? [String: Any])?["nick"])
                    if let mentionCandidate = parseUserMentionCandidate(from: rawMention, nickOverride: mentionNick) {
                        appendOrEnrich(mentionCandidate, hasServerNick: mentionNick != nil)
                    }
                }
            }
        }

        if let rawRecipients = data["recipients"] as? [[String: Any]] {
            for userDict in rawRecipients {
                if let candidate = parseUserMentionCandidate(from: userDict) {
                    appendOrEnrich(candidate, hasServerNick: false)
                }
            }
        }

        if let rawVoiceStates = data["voice_states"] as? [[String: Any]] {
            for entry in rawVoiceStates {
                let memberDict = entry["member"] as? [String: Any]
                guard let userDict = (entry["user"] as? [String: Any]) ?? (memberDict?["user"] as? [String: Any]) else {
                    continue
                }
                let nick = nonEmptyString(entry["nick"]) ?? nonEmptyString(memberDict?["nick"])
                if let candidate = parseUserMentionCandidate(from: userDict, nickOverride: nick) {
                    appendOrEnrich(candidate, hasServerNick: nick != nil)
                }
            }
        }

        if let rawMessages = data["messages"] as? [[String: Any]] {
            for entry in rawMessages.reversed() {
                harvestMessageAuthorsAndMentions(entry)

                if let referencedMessage = entry["referenced_message"] as? [String: Any] {
                    harvestMessageAuthorsAndMentions(referencedMessage)
                }

                if let interaction = entry["interaction"] as? [String: Any],
                   let userDict = interaction["user"] as? [String: Any] {
                    let memberNick = nonEmptyString((interaction["member"] as? [String: Any])?["nick"])
                    if let candidate = parseUserMentionCandidate(from: userDict, nickOverride: memberNick) {
                        appendOrEnrich(candidate, hasServerNick: memberNick != nil)
                    }
                }

                if let interactionMeta = entry["interaction_metadata"] as? [String: Any],
                   let userDict = interactionMeta["user"] as? [String: Any] {
                    let memberNick = nonEmptyString((interactionMeta["member"] as? [String: Any])?["nick"])
                    if let candidate = parseUserMentionCandidate(from: userDict, nickOverride: memberNick) {
                        appendOrEnrich(candidate, hasServerNick: memberNick != nil)
                    }
                }
            }
        }

        return results
    }

    public nonisolated static func isDeletedDiscordAccount(username: String, displayName: String) -> Bool {
        let normalizedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedUsername == "deleted user" || normalizedUsername.hasPrefix("deleted_user_") {
            return true
        }
        let normalizedDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalizedDisplayName == "deleted user"
    }

    private nonisolated static func parseUserMentionCandidate(
        from userDict: [String: Any],
        nickOverride: String? = nil
    ) -> DiscordMentionCandidate? {
        guard let id = nonEmptyString(userDict["id"]) else {
            return nil
        }

        let username = nonEmptyString(userDict["username"]) ?? id
        let displayName = nickOverride
            ?? nonEmptyString(userDict["nick"])
            ?? nonEmptyString(userDict["global_name"])
            ?? nonEmptyString(userDict["display_name"])
            ?? username
        guard !isDeletedDiscordAccount(username: username, displayName: displayName) else {
            return nil
        }
        let avatarURL = resolveUserAvatarURL(
            userId: id,
            avatarURLString: nonEmptyString(userDict["avatar_url"]),
            avatarHash: nonEmptyString(userDict["avatar"])
        )
        let isBot = (userDict["bot"] as? Bool) ?? false

        return DiscordMentionCandidate(
            id: id,
            displayName: displayName,
            username: username,
            avatarURL: avatarURL,
            isSpecial: false,
            isBot: isBot
        )
    }

    public nonisolated static func parseMentionedUsers(
        from rawMentions: [[String: Any]]?
    ) -> [DiscordMentionCandidate] {
        guard let rawMentions = rawMentions, !rawMentions.isEmpty else {
            return []
        }

        var results: [DiscordMentionCandidate] = []
        var seen: Set<String> = []
        results.reserveCapacity(rawMentions.count)

        for mention in rawMentions {
            guard let id = nonEmptyString(mention["id"]),
                  seen.insert(id).inserted else {
                continue
            }

            let nick = nonEmptyString(mention["nick"])
                ?? nonEmptyString((mention["member"] as? [String: Any])?["nick"])
            if let candidate = parseUserMentionCandidate(from: mention, nickOverride: nick),
               !isDeletedDiscordAccount(username: candidate.username, displayName: candidate.displayName) {
                results.append(candidate)
            }
        }

        return results
    }

    public nonisolated static func activeMentionQuery(
        in draft: String
    ) -> (range: Range<String.Index>, query: String)? {
        guard let atIndex = draft.lastIndex(of: "@") else {
            return nil
        }

        if atIndex != draft.startIndex {
            let previousIndex = draft.index(before: atIndex)
            guard draft[previousIndex].isWhitespace else {
                return nil
            }
        }

        let queryStart = draft.index(after: atIndex)
        let query = String(draft[queryStart...])
        guard !query.contains("\n"), query.count <= 32 else {
            return nil
        }

        return (range: atIndex..<draft.endIndex, query: query)
    }

    public nonisolated static func filterMentionCandidates(
        _ candidates: [DiscordMentionCandidate],
        query: String
    ) -> [DiscordMentionCandidate] {
        var deduped: [DiscordMentionCandidate] = []
        var seen: Set<String> = []
        deduped.reserveCapacity(candidates.count + 2)

        for candidate in candidates {
            if seen.insert(candidate.id).inserted {
                deduped.append(candidate)
            }
        }
        for special in [DiscordMentionCandidate.everyone, DiscordMentionCandidate.here] {
            if seen.insert(special.id).inserted {
                deduped.append(special)
            }
        }

        if query.isEmpty {
            let guildHumans = deduped.filter { !$0.isSpecial && !$0.isBot && !$0.isRole }
            let guildRoles = deduped.filter { $0.isRole }
            let guildBots = deduped.filter { $0.isBot && !$0.isRole }
            return Array((guildHumans + guildRoles + guildBots).prefix(12)) + [.everyone, .here]
        }

        let loweredQuery = query.lowercased()
        let endsWithWhitespace = query.last?.isWhitespace == true

        var scored: [(matchRank: Int, specialRank: Int, roleRank: Int, botRank: Int, offset: Int, candidate: DiscordMentionCandidate)] = []
        scored.reserveCapacity(deduped.count)

        for (offset, candidate) in deduped.enumerated() {
            let displayLower = candidate.displayName.lowercased()
            let usernameLower = candidate.username.lowercased()
            let isPrefixMatch = displayLower.hasPrefix(loweredQuery) || usernameLower.hasPrefix(loweredQuery)

            let matchRank: Int
            if endsWithWhitespace {
                guard isPrefixMatch else { continue }
                matchRank = 0
            } else if isPrefixMatch {
                matchRank = 0
            } else if displayLower.contains(loweredQuery) || usernameLower.contains(loweredQuery) {
                matchRank = 1
            } else {
                continue
            }

            scored.append((
                matchRank: matchRank,
                specialRank: candidate.isSpecial ? 1 : 0,
                roleRank: candidate.isRole ? 1 : 0,
                botRank: candidate.isBot ? 1 : 0,
                offset: offset,
                candidate: candidate
            ))
        }

        scored.sort { lhs, rhs in
            if lhs.matchRank != rhs.matchRank {
                return lhs.matchRank < rhs.matchRank
            }
            if lhs.specialRank != rhs.specialRank {
                return lhs.specialRank < rhs.specialRank
            }
            if lhs.roleRank != rhs.roleRank {
                return lhs.roleRank < rhs.roleRank
            }
            if lhs.botRank != rhs.botRank {
                return lhs.botRank < rhs.botRank
            }
            return lhs.offset < rhs.offset
        }

        return scored.prefix(10).map(\.candidate)
    }

    public nonisolated static func applyMentionReplacements(
        in text: String,
        replacements: [String: String]
    ) -> String {
        guard !replacements.isEmpty, text.contains("@") else {
            return text
        }

        let sortedEntries = replacements.sorted { lhs, rhs in
            if lhs.key.count != rhs.key.count {
                return lhs.key.count > rhs.key.count
            }
            return lhs.key < rhs.key
        }

        var result = text
        for (displayToken, wireToken) in sortedEntries {
            guard !displayToken.isEmpty else { continue }
            result = result.replacingOccurrences(of: displayToken, with: wireToken)
        }
        return result
    }

    public nonisolated static func resolveOutgoingMentions(
        in text: String,
        explicitReplacements: [String: String],
        knownCandidates: [DiscordMentionCandidate]
    ) -> String {
        let afterExplicit = applyMentionReplacements(in: text, replacements: explicitReplacements)
        guard afterExplicit.contains("@"), !knownCandidates.isEmpty else {
            return afterExplicit
        }

        var dedupedCandidates: [DiscordMentionCandidate] = []
        var seenIds: Set<String> = []
        for candidate in knownCandidates where !candidate.isSpecial {
            if seenIds.insert(candidate.id).inserted {
                dedupedCandidates.append(candidate)
            }
        }
        guard !dedupedCandidates.isEmpty else {
            return afterExplicit
        }

        var displayMatches: [String: [DiscordMentionCandidate]] = [:]
        var usernameMatches: [String: [DiscordMentionCandidate]] = [:]
        for candidate in dedupedCandidates {
            let displayLower = candidate.displayName.lowercased()
            if !displayLower.isEmpty {
                displayMatches[displayLower, default: []].append(candidate)
            }
            let usernameLower = candidate.username.lowercased()
            if !usernameLower.isEmpty {
                usernameMatches[usernameLower, default: []].append(candidate)
            }
        }

        var tokenMap: [String: (token: String, wireToken: String)] = [:]
        for (key, matches) in displayMatches where matches.count == 1 {
            let candidate = matches[0]
            tokenMap[key] = (token: candidate.displayName, wireToken: candidate.wireToken)
        }
        // Unique username matches always win (and override ambiguous display names).
        for (key, matches) in usernameMatches where matches.count == 1 {
            let candidate = matches[0]
            tokenMap[key] = (token: candidate.username, wireToken: candidate.wireToken)
        }

        let sortedTokens = tokenMap.values.sorted { lhs, rhs in
            if lhs.token.count != rhs.token.count {
                return lhs.token.count > rhs.token.count
            }
            return lhs.token < rhs.token
        }
        guard !sortedTokens.isEmpty else {
            return afterExplicit
        }

        var output = ""
        output.reserveCapacity(afterExplicit.count + 16)
        var index = afterExplicit.startIndex
        let endIndex = afterExplicit.endIndex

        while index < endIndex {
            let ch = afterExplicit[index]

            // Skip already-formatted <@...> / <@!...> / <@&...> mentions untouched.
            if ch == "<" {
                let afterOpen = afterExplicit.index(after: index)
                if afterOpen < endIndex, afterExplicit[afterOpen] == "@" {
                    var scan = afterExplicit.index(after: afterOpen)
                    if scan < endIndex, (afterExplicit[scan] == "!" || afterExplicit[scan] == "&") {
                        scan = afterExplicit.index(after: scan)
                    }
                    let idStart = scan
                    while scan < endIndex, afterExplicit[scan].isASCII && afterExplicit[scan].isNumber {
                        scan = afterExplicit.index(after: scan)
                    }
                    if scan > idStart, scan < endIndex, afterExplicit[scan] == ">" {
                        let afterClose = afterExplicit.index(after: scan)
                        output.append(contentsOf: afterExplicit[index..<afterClose])
                        index = afterClose
                        continue
                    }
                }
            }

            if ch == "@" {
                let precededByAlnum: Bool
                if index > afterExplicit.startIndex {
                    let prev = afterExplicit[afterExplicit.index(before: index)]
                    precededByAlnum = prev.isLetter || prev.isNumber
                } else {
                    precededByAlnum = false
                }

                if !precededByAlnum {
                    let afterAt = afterExplicit.index(after: index)
                    var matched: (end: String.Index, wireToken: String)? = nil

                    for entry in sortedTokens {
                        let tokenLength = entry.token.count
                        guard let candidateEnd = afterExplicit.index(afterAt, offsetBy: tokenLength, limitedBy: endIndex) else {
                            continue
                        }
                        if afterExplicit[afterAt..<candidateEnd].caseInsensitiveCompare(entry.token) == .orderedSame {
                            let validTrailingBoundary: Bool
                            if candidateEnd < endIndex {
                                let next = afterExplicit[candidateEnd]
                                validTrailingBoundary = !(next.isLetter || next.isNumber || next == "_")
                            } else {
                                validTrailingBoundary = true
                            }
                            if validTrailingBoundary {
                                matched = (end: candidateEnd, wireToken: entry.wireToken)
                                break
                            }
                        }
                    }

                    if let matched = matched {
                        output.append(matched.wireToken)
                        index = matched.end
                        continue
                    }
                }
            }

            output.append(ch)
            index = afterExplicit.index(after: index)
        }

        return output
    }

    public nonisolated static func resolveUserMentions(
        in content: String,
        mentions: [[String: Any]]?
    ) -> String {
        guard let mentions = mentions, !mentions.isEmpty, content.contains("<@") else {
            return content
        }

        var lookup: [String: String] = [:]
        lookup.reserveCapacity(mentions.count)
        for mention in mentions {
            guard let id = nonEmptyString(mention["id"]),
                  let displayName = nonEmptyString(mention["nick"])
                    ?? nonEmptyString((mention["member"] as? [String: Any])?["nick"])
                    ?? nonEmptyString(mention["global_name"])
                    ?? nonEmptyString(mention["display_name"])
                    ?? nonEmptyString(mention["username"]) else {
                continue
            }
            lookup[id] = displayName
        }

        guard !lookup.isEmpty else {
            return content
        }

        var resolved = content
        for (id, displayName) in lookup {
            resolved = resolved
                .replacingOccurrences(of: "<@!\(id)>", with: "@\(displayName)")
                .replacingOccurrences(of: "<@\(id)>", with: "@\(displayName)")
        }
        return resolved
    }

    public nonisolated static func resolveAttachmentPreviewURL(
        proxyURLString: String?,
        rawURLString: String?,
        isImage: Bool
    ) -> URL? {
        guard isImage else {
            return nil
        }
        guard let baseURL = validHTTPURL(from: proxyURLString) ?? validHTTPURL(from: rawURLString) else {
            return nil
        }

        if let host = baseURL.host?.lowercased(), host.contains("media.discordapp.net") {
            guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
                return baseURL
            }
            var items = components.queryItems ?? []
            if !items.contains(where: { $0.name.lowercased() == "format" }) {
                items.append(URLQueryItem(name: "format", value: "png"))
            }
            if !items.contains(where: { $0.name.lowercased() == "width" }) {
                items.append(URLQueryItem(name: "width", value: "480"))
            }
            components.queryItems = items
            return components.url ?? baseURL
        }

        return baseURL
    }

    public nonisolated static func parseAttachments(
        from rawAttachments: [[String: Any]]?
    ) -> [DiscordMessageAttachment] {
        guard let rawAttachments = rawAttachments, !rawAttachments.isEmpty else {
            return []
        }

        var results: [DiscordMessageAttachment] = []
        results.reserveCapacity(rawAttachments.count)

        for (idx, dict) in rawAttachments.enumerated() {
            let urlString = nonEmptyString(dict["url"])
            let proxyURLString = nonEmptyString(dict["proxy_url"])
            guard let openURL = validHTTPURL(from: urlString) ?? validHTTPURL(from: proxyURLString) else {
                continue
            }

            let id = nonEmptyString(dict["id"]) ?? "\(openURL.absoluteString)-\(idx)"
            let fallbackFilename = openURL.lastPathComponent.isEmpty ? "attachment" : openURL.lastPathComponent
            let filename = nonEmptyString(dict["filename"]) ?? fallbackFilename
            let contentType = nonEmptyString(dict["content_type"])
            let sizeBytes = intValue(dict["size"])
            let width = intValue(dict["width"])
            let height = intValue(dict["height"])

            let nameExt = (filename as NSString).pathExtension.lowercased()
            let fileExtension = nameExt.isEmpty ? openURL.pathExtension.lowercased() : nameExt
            let isImage = DiscordMessageAttachment.classifyIsImage(
                contentType: contentType,
                fileExtension: fileExtension,
                width: width,
                height: height
            )
            let previewURL = resolveAttachmentPreviewURL(
                proxyURLString: proxyURLString,
                rawURLString: urlString,
                isImage: isImage
            )

            results.append(
                DiscordMessageAttachment(
                    id: id,
                    filename: filename,
                    url: openURL,
                    previewURL: previewURL,
                    contentType: contentType,
                    sizeBytes: sizeBytes,
                    width: width,
                    height: height
                )
            )
        }

        return results
    }

    public nonisolated static func extractParsedASTText(_ raw: Any?) -> String {
        guard let raw = raw else { return "" }

        if let string = raw as? String {
            return string
        }

        if let array = raw as? [Any] {
            return array.map { extractParsedASTText($0) }.joined()
        }

        if let dict = raw as? [String: Any] {
            if (dict["type"] as? String)?.lowercased() == "br" {
                return "\n"
            }

            if let contentValue = dict["content"] {
                let extracted = extractParsedASTText(contentValue)
                if !extracted.isEmpty {
                    return extracted
                }
            }

            for key in ["text", "value", "name", "target"] {
                if let fallbackValue = dict[key] {
                    let extracted = extractParsedASTText(fallbackValue)
                    if !extracted.isEmpty {
                        return extracted
                    }
                }
            }
        }

        return ""
    }

    public nonisolated static func parseColorHex(from raw: Any?) -> String? {
        guard let raw = raw else { return nil }

        if !(raw is Bool), let intColor = intValue(raw), (1...0xFFFFFF).contains(intColor) {
            return String(format: "#%06X", intColor)
        }

        guard let string = nonEmptyString(raw) else { return nil }

        if string.allSatisfy({ $0.isASCII && $0.isNumber }),
           let decimalColor = Int(string),
           (1...0xFFFFFF).contains(decimalColor) {
            return String(format: "#%06X", decimalColor)
        }

        if string.hasPrefix("#") {
            let body = String(string.dropFirst())
            guard (body.count == 3 || body.count == 6),
                  body.allSatisfy({ $0.isHexDigit }) else {
                return nil
            }
            return "#\(body.uppercased())"
        }

        let lower = string.lowercased()
        let isRGBA = lower.hasPrefix("rgba(") && lower.hasSuffix(")")
        let isRGB = lower.hasPrefix("rgb(") && lower.hasSuffix(")")
        guard isRGB || isRGBA else { return nil }

        let prefixCount = isRGBA ? 5 : 4
        let start = lower.index(lower.startIndex, offsetBy: prefixCount)
        let end = lower.index(before: lower.endIndex)
        let inner = lower[start..<end]
        let parts = inner.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let expectedCount = isRGBA ? 4 : 3
        guard parts.count == expectedCount,
              let rVal = Double(parts[0]),
              let gVal = Double(parts[1]),
              let bVal = Double(parts[2]),
              rVal.isFinite, gVal.isFinite, bVal.isFinite else {
            return nil
        }

        if isRGBA {
            guard let aVal = Double(parts[3]), aVal.isFinite, (0.0...1.0).contains(aVal) else {
                return nil
            }
        }

        let r = max(0, min(255, Int(rVal.rounded())))
        let g = max(0, min(255, Int(gVal.rounded())))
        let b = max(0, min(255, Int(bVal.rounded())))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    public nonisolated static func parseEmbeds(
        from rawEmbeds: [[String: Any]]?,
        mentions: [[String: Any]]?
    ) -> [DiscordMessageEmbed] {
        guard let rawEmbeds = rawEmbeds, !rawEmbeds.isEmpty else {
            return []
        }

        var results: [DiscordMessageEmbed] = []
        results.reserveCapacity(rawEmbeds.count)

        for (index, embed) in rawEmbeds.enumerated() {
            let authorDict = embed["author"] as? [String: Any]
            let authorName = nonEmptyString(authorDict?["name"])
                ?? nonEmptyTrimmed(extractParsedASTText(authorDict?["name"]))

            let rawTitle = nonEmptyString(embed["rawTitle"])
                ?? nonEmptyString(embed["title"])
                ?? nonEmptyTrimmed(extractParsedASTText(embed["title"]))
            let title = rawTitle.map { resolveUserMentions(in: $0, mentions: mentions) }

            let url = validHTTPURL(from: nonEmptyString(embed["url"]))

            let rawDescription = nonEmptyString(embed["rawDescription"])
                ?? nonEmptyString(embed["description"])
                ?? nonEmptyTrimmed(extractParsedASTText(embed["description"]))
            let description = rawDescription.map { resolveUserMentions(in: $0, mentions: mentions) }

            var fields: [DiscordEmbedField] = []
            if let rawFields = embed["fields"] as? [[String: Any]] {
                fields.reserveCapacity(rawFields.count)
                for (fieldIndex, fieldDict) in rawFields.enumerated() {
                    let name = nonEmptyString(fieldDict["rawName"])
                        ?? nonEmptyString(fieldDict["name"])
                        ?? nonEmptyTrimmed(extractParsedASTText(fieldDict["name"]))
                        ?? ""
                    let rawValue = nonEmptyString(fieldDict["rawValue"])
                        ?? nonEmptyString(fieldDict["value"])
                        ?? nonEmptyTrimmed(extractParsedASTText(fieldDict["value"]))
                        ?? ""
                    let value = rawValue.isEmpty
                        ? ""
                        : resolveUserMentions(in: rawValue, mentions: mentions)
                    let inline = (fieldDict["inline"] as? Bool) ?? false

                    if !name.isEmpty || !value.isEmpty {
                        fields.append(
                            DiscordEmbedField(
                                id: "field-\(index)-\(fieldIndex)",
                                name: name,
                                value: value,
                                inline: inline
                            )
                        )
                    }
                }
            }

            let footerDict = embed["footer"] as? [String: Any]
            let footerText = nonEmptyString(footerDict?["text"])
                ?? nonEmptyTrimmed(extractParsedASTText(footerDict?["text"]))

            let colorHex = parseColorHex(from: embed["color"])

            var imageURL: URL? = nil
            if let imageDict = embed["image"] as? [String: Any] {
                let proxy = nonEmptyString(imageDict["proxy_url"])
                    ?? nonEmptyString(imageDict["proxyURL"])
                let raw = nonEmptyString(imageDict["url"])
                imageURL = resolveAttachmentPreviewURL(
                    proxyURLString: proxy,
                    rawURLString: raw,
                    isImage: true
                )
            }

            var thumbnailURL: URL? = nil
            if let thumbnailDict = embed["thumbnail"] as? [String: Any] {
                let proxy = nonEmptyString(thumbnailDict["proxy_url"])
                    ?? nonEmptyString(thumbnailDict["proxyURL"])
                let raw = nonEmptyString(thumbnailDict["url"])
                thumbnailURL = resolveAttachmentPreviewURL(
                    proxyURLString: proxy,
                    rawURLString: raw,
                    isImage: true
                )
            }

            let parsedEmbed = DiscordMessageEmbed(
                id: nonEmptyString(embed["id"]) ?? "embed-\(index)",
                authorName: authorName,
                title: title,
                url: url,
                description: description,
                fields: fields,
                footerText: footerText,
                colorHex: colorHex,
                imageURL: imageURL,
                thumbnailURL: thumbnailURL
            )
            if parsedEmbed.hasVisibleContent {
                results.append(parsedEmbed)
            }
        }

        return results
    }

    public nonisolated static func parseComponents(
        from rawComponents: [[String: Any]]?,
        mentions: [[String: Any]]?
    ) -> (cards: [DiscordComponentCard], topLevelButtons: [DiscordComponentButton]) {
        guard let rawComponents = rawComponents, !rawComponents.isEmpty else {
            return (cards: [], topLevelButtons: [])
        }

        var cards: [DiscordComponentCard] = []
        var topLevelButtons: [DiscordComponentButton] = []

        for (index, dict) in rawComponents.enumerated() {
            let componentType = intValue(dict["type"]) ?? 0
            if componentType == 17 {
                let cardId = componentIdentifier(from: dict, fallback: "card-\(index)")
                let accentColorHex = parseColorHex(from: dict["accent_color"] ?? dict["accentColor"])
                var blocks: [DiscordComponentBlock] = []
                if let children = dict["components"] as? [[String: Any]] {
                    collectContainerBlocks(
                        from: children,
                        mentions: mentions,
                        idPrefix: cardId,
                        into: &blocks
                    )
                }
                let card = DiscordComponentCard(
                    id: cardId,
                    accentColorHex: accentColorHex,
                    blocks: blocks
                )
                if card.hasVisibleContent {
                    cards.append(card)
                }
            } else if componentType == 1 {
                let rowId = componentIdentifier(from: dict, fallback: "row-\(index)")
                let buttons = parseActionRowButtons(from: dict, idPrefix: rowId)
                topLevelButtons.append(contentsOf: buttons)
            }
        }

        return (cards: cards, topLevelButtons: topLevelButtons)
    }

    private nonisolated static func collectContainerBlocks(
        from components: [[String: Any]],
        mentions: [[String: Any]]?,
        idPrefix: String,
        into blocks: inout [DiscordComponentBlock]
    ) {
        for (index, child) in components.enumerated() {
            let childType = intValue(child["type"]) ?? 0
            let blockId = componentIdentifier(from: child, fallback: "\(idPrefix)-b\(index)")

            switch childType {
            case 10: // TextDisplay
                let rawText = nonEmptyString(child["content"])
                    ?? nonEmptyTrimmed(extractParsedASTText(child["content_parsed"]))
                if let rawText = rawText {
                    let resolved = resolveUserMentions(in: rawText, mentions: mentions)
                    blocks.append(.text(id: blockId, content: resolved))
                }

            case 9: // Section
                if let sectionChildren = child["components"] as? [[String: Any]] {
                    collectContainerBlocks(
                        from: sectionChildren,
                        mentions: mentions,
                        idPrefix: blockId,
                        into: &blocks
                    )
                }
                if let accessory = child["accessory"] as? [String: Any] {
                    let accType = intValue(accessory["type"]) ?? 0
                    let accId = componentIdentifier(from: accessory, fallback: "\(blockId)-acc")
                    switch accType {
                    case 2:
                        if let button = parseComponentButton(from: accessory, fallbackId: accId) {
                            blocks.append(.buttons(id: accId, buttons: [button]))
                        }
                    case 11:
                        if let mediaURL = resolveComponentMediaURL(from: accessory["media"] as? [String: Any]) {
                            blocks.append(.media(id: accId, urls: [mediaURL]))
                        }
                    case 10:
                        let rawText = nonEmptyString(accessory["content"])
                            ?? nonEmptyTrimmed(extractParsedASTText(accessory["content_parsed"]))
                        if let rawText = rawText {
                            let resolved = resolveUserMentions(in: rawText, mentions: mentions)
                            blocks.append(.text(id: accId, content: resolved))
                        }
                    default:
                        break
                    }
                }

            case 14: // Separator
                let showDivider = (child["divider"] as? Bool) ?? true
                let largeSpacing = intValue(child["spacing"]) == 2
                blocks.append(.separator(id: blockId, showDivider: showDivider, largeSpacing: largeSpacing))

            case 1: // ActionRow
                let buttons = parseActionRowButtons(from: child, idPrefix: blockId)
                if !buttons.isEmpty {
                    blocks.append(.buttons(id: blockId, buttons: buttons))
                }

            case 12: // MediaGallery
                if let items = child["items"] as? [[String: Any]] {
                    var urls: [URL] = []
                    urls.reserveCapacity(items.count)
                    for item in items {
                        if let mediaURL = resolveComponentMediaURL(from: item["media"] as? [String: Any]) {
                            urls.append(mediaURL)
                        }
                    }
                    if !urls.isEmpty {
                        blocks.append(.media(id: blockId, urls: urls))
                    }
                }

            case 17: // Defensive nested Container
                if let nested = child["components"] as? [[String: Any]] {
                    collectContainerBlocks(
                        from: nested,
                        mentions: mentions,
                        idPrefix: blockId,
                        into: &blocks
                    )
                }

            default:
                break
            }
        }
    }

    private nonisolated static func parseActionRowButtons(
        from row: [String: Any],
        idPrefix: String
    ) -> [DiscordComponentButton] {
        guard let children = row["components"] as? [[String: Any]] else {
            return []
        }
        var buttons: [DiscordComponentButton] = []
        buttons.reserveCapacity(children.count)
        for (idx, child) in children.enumerated() {
            if let button = parseComponentButton(from: child, fallbackId: "\(idPrefix)-btn\(idx)") {
                buttons.append(button)
            }
        }
        return buttons
    }

    private nonisolated static func parseComponentButton(
        from dict: [String: Any],
        fallbackId: String
    ) -> DiscordComponentButton? {
        guard intValue(dict["type"]) == 2 else { return nil }
        let label = nonEmptyString(dict["label"])
            ?? nonEmptyTrimmed(extractParsedASTText(dict["label"]))
            ?? ""
        let emoji = (dict["emoji"] as? [String: Any]).flatMap { nonEmptyString($0["name"]) }
        guard !label.isEmpty || emoji != nil else { return nil }

        let url = validHTTPURL(from: nonEmptyString(dict["url"]))
        let style = intValue(dict["style"]) ?? (url != nil ? 5 : 2)
        let isDisabled = (dict["disabled"] as? Bool) ?? false
        let id = nonEmptyString(dict["id"])
            ?? intValue(dict["id"]).map(String.init)
            ?? nonEmptyString(dict["custom_id"])
            ?? fallbackId

        return DiscordComponentButton(
            id: id,
            label: label,
            url: url,
            style: style,
            isDisabled: isDisabled,
            emoji: emoji
        )
    }

    private nonisolated static func resolveComponentMediaURL(from mediaDict: [String: Any]?) -> URL? {
        guard let mediaDict = mediaDict else { return nil }
        let proxy = nonEmptyString(mediaDict["proxy_url"]) ?? nonEmptyString(mediaDict["proxyURL"])
        let raw = nonEmptyString(mediaDict["url"])
        return resolveAttachmentPreviewURL(proxyURLString: proxy, rawURLString: raw, isImage: true)
    }

    private nonisolated static func componentIdentifier(from dict: [String: Any], fallback: String) -> String {
        if let stringId = nonEmptyString(dict["id"]) {
            return stringId
        }
        if let numericId = intValue(dict["id"]) {
            return String(numericId)
        }
        return fallback
    }

    public nonisolated static func extractComponentsText(from rawComponents: [[String: Any]]?) -> String {
        guard let rawComponents = rawComponents, !rawComponents.isEmpty else {
            return ""
        }

        var lines: [String] = []
        collectComponentText(from: rawComponents, into: &lines)
        return lines.joined(separator: "\n")
    }

    private nonisolated static func collectComponentText(
        from components: [[String: Any]],
        into lines: inout [String]
    ) {
        for component in components {
            if let content = nonEmptyString(component["content"]) {
                lines.append(content)
            }
            if let nested = component["components"] as? [[String: Any]] {
                collectComponentText(from: nested, into: &lines)
            }
            if let accessory = component["accessory"] as? [String: Any] {
                collectComponentText(from: [accessory], into: &lines)
            }
        }
    }

    private nonisolated static func validHTTPURL(from raw: String?) -> URL? {
        guard let trimmed = nonEmptyString(raw),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return components.url
    }

    private nonisolated static func parseMessageDictionary(
        _ entry: [String: Any],
        fallbackChannelId: String
    ) -> DiscordMessageItem? {
        guard let id = nonEmptyString(entry["id"]) else {
            return nil
        }

        let channelId = nonEmptyString(entry["channel_id"]) ?? fallbackChannelId
        let authorDict = entry["author"] as? [String: Any]
        let memberDict = entry["member"] as? [String: Any]
        let webhookId = nonEmptyString(entry["webhook_id"])
        let isBot = (authorDict?["bot"] as? Bool == true) || webhookId != nil

        let username = nonEmptyString(authorDict?["username"]) ?? "unknown"
        let authorName = nonEmptyString(entry["nick"])
            ?? nonEmptyString(memberDict?["nick"])
            ?? nonEmptyString(authorDict?["nick"])
            ?? nonEmptyString(authorDict?["global_name"])
            ?? nonEmptyString(authorDict?["display_name"])
            ?? nonEmptyString(authorDict?["username"])
            ?? "Unknown"

        let authorId = nonEmptyString(authorDict?["id"]) ?? webhookId
        let authorAvatarHash = nonEmptyString(authorDict?["avatar"])
        let authorAvatarURLString = nonEmptyString(authorDict?["avatar_url"])
        let authorAvatarURL = resolveUserAvatarURL(
            userId: authorId,
            avatarURLString: authorAvatarURLString,
            avatarHash: authorAvatarHash
        )

        let mentions = entry["mentions"] as? [[String: Any]]
        let mentionedUsers = parseMentionedUsers(from: mentions)
        let firstSnapshotMessage = ((entry["message_snapshots"] as? [[String: Any]])?.first)?["message"] as? [String: Any]
        let pollQuestionText = ((entry["poll"] as? [String: Any])?["question"] as? [String: Any])?["text"] as? String

        let directComponents = entry["components"] as? [[String: Any]]
        let rawComponents: [[String: Any]]?
        if let directComponents = directComponents, !directComponents.isEmpty {
            rawComponents = directComponents
        } else {
            rawComponents = firstSnapshotMessage?["components"] as? [[String: Any]]
        }
        let parsedComponents = parseComponents(from: rawComponents, mentions: mentions)
        let isEdited = nonEmptyString(entry["edited_timestamp"]) != nil

        var content = ""
        var isComponentsFallbackContent = false
        if let directContent = entry["content"] as? String,
           !directContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            content = directContent
        } else {
            let astText = extractParsedASTText(entry["content_parsed"])
            if !astText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                content = astText
            } else {
                let componentsText = extractComponentsText(from: rawComponents)
                if !componentsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    content = componentsText
                    if !parsedComponents.cards.isEmpty {
                        isComponentsFallbackContent = true
                    }
                } else if let snapshotContent = firstSnapshotMessage?["content"] as? String,
                          !snapshotContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    content = snapshotContent
                } else if let pollText = pollQuestionText,
                          !pollText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    content = pollText
                }
            }
        }
        content = resolveUserMentions(
            in: content,
            mentions: mentions
        )

        var embeds = parseEmbeds(
            from: entry["embeds"] as? [[String: Any]],
            mentions: mentions
        )
        if embeds.isEmpty,
           let snapshotEmbeds = firstSnapshotMessage?["embeds"] as? [[String: Any]] {
            embeds = parseEmbeds(from: snapshotEmbeds, mentions: mentions)
        }

        let embedTitle = embeds.first?.title ?? embeds.first?.authorName
        let embedDescription = embeds.first?.description
        let embedImageURL = embeds.first?.imageURL ?? embeds.first?.thumbnailURL

        let stickerNames = (entry["sticker_items"] as? [[String: Any]])?
            .compactMap { nonEmptyString($0["name"]) } ?? []

        let timestamp = parseISO8601Date(nonEmptyString(entry["timestamp"]))
        var rawAttachments = entry["attachments"] as? [[String: Any]]
        if (rawAttachments == nil || rawAttachments?.isEmpty == true),
           let snapshotAttachments = firstSnapshotMessage?["attachments"] as? [[String: Any]],
           !snapshotAttachments.isEmpty {
            rawAttachments = snapshotAttachments
        }
        let attachments = parseAttachments(from: rawAttachments)
        let attachmentCount = rawAttachments?.count ?? 0

        var thread: DiscordChannelSummary? = nil
        if let threadDict = entry["thread"] as? [String: Any],
           let threadId = nonEmptyString(threadDict["id"]),
           let threadName = nonEmptyString(threadDict["name"]) {
            thread = DiscordChannelSummary(
                id: threadId,
                guildId: nonEmptyString(threadDict["guild_id"]),
                name: threadName,
                type: intValue(threadDict["type"]) ?? 11,
                position: intValue(threadDict["position"]),
                parentId: nonEmptyString(threadDict["parent_id"])
                    ?? nonEmptyString(threadDict["parentId"])
                    ?? channelId,
                messageCount: intValue(threadDict["message_count"])
            )
        } else if intValue(entry["type"]) == 18,
                  let ref = entry["message_reference"] as? [String: Any],
                  let threadId = nonEmptyString(ref["channel_id"]),
                  let threadName = nonEmptyString(entry["content"]) {
            thread = DiscordChannelSummary(
                id: threadId,
                guildId: nonEmptyString(ref["guild_id"]),
                name: threadName,
                type: 11,
                parentId: channelId
            )
        }

        return DiscordMessageItem(
            id: id,
            channelId: channelId,
            authorName: authorName,
            authorUsername: username,
            content: content,
            timestamp: timestamp,
            attachmentCount: attachmentCount,
            authorId: authorId,
            authorAvatarURL: authorAvatarURL,
            embedTitle: embedTitle,
            embedDescription: embedDescription,
            stickerNames: stickerNames,
            attachments: attachments,
            embedImageURL: embedImageURL,
            thread: thread,
            isBot: isBot,
            embeds: embeds,
            mentionedUsers: mentionedUsers,
            componentCards: parsedComponents.cards,
            actionButtons: parsedComponents.topLevelButtons,
            isComponentsFallbackContent: isComponentsFallbackContent,
            isEdited: isEdited
        )
    }

    private nonisolated static func makeGuildInitials(from name: String) -> String {
        let words = name
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        if words.count >= 2,
           let first = words[0].first,
           let second = words[1].first {
            return "\(first)\(second)".uppercased()
        }

        if let firstWord = words.first, let first = firstWord.first {
            return String(first).uppercased()
        }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first {
            return String(first).uppercased()
        }
        return "?"
    }

    private nonisolated static func parseISO8601Date(_ raw: String?) -> Date? {
        guard let raw = raw, !raw.isEmpty else { return nil }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) {
            return date
        }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }

    private nonisolated static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int {
            return value
        }
        if let value = raw as? NSNumber {
            return value.intValue
        }
        return nil
    }

    // MARK: - Event Handler

    public func setEventHandler(_ handler: (@Sendable (DiscordIPCEvent) -> Void)?) {
        self.eventHandler = handler
    }

    // MARK: - Connection Lifecycle

    public func connect(clientId: String) async throws -> DiscordUserProfile? {
        let trimmedClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientId.isEmpty else {
            throw DiscordRPCError.oauthFailed("Client ID is empty.")
        }

        await teardownSession(reason: nil, emitEvent: false)

        guard let fd = Self.openFirstAvailableSocket() else {
            throw DiscordRPCError.socketNotFound
        }

        sessionGeneration &+= 1
        let generation = sessionGeneration
        readBuffer.removeAll(keepingCapacity: true)
        isSessionActive = true

        let newTransport = DiscordIPCTransport(fd: fd)
        self.transport = newTransport

        var streamContinuation: AsyncStream<TransportEvent>.Continuation?
        let stream = AsyncStream<TransportEvent> { continuation in
            streamContinuation = continuation
        }
        let continuation = streamContinuation
        eventConsumerTask = Task { [weak self] in
            for await event in stream {
                guard let self = self else { break }
                switch event {
                case .data(let chunk):
                    await self.handleIncomingData(chunk, generation: generation)
                case .closed(let errorMessage):
                    await self.handleTransportClosed(message: errorMessage, generation: generation)
                }
            }
        }

        newTransport.startReading(
            onData: { chunk in
                continuation?.yield(.data(chunk))
            },
            onClose: { errorMessage in
                continuation?.yield(.closed(errorMessage))
                continuation?.finish()
            }
        )

        let handshakePayload: [String: Any] = [
            "v": 1,
            "client_id": trimmedClientId
        ]

        do {
            let handshakeFrame = try Self.encodeFrame(opcode: .handshake, jsonObject: handshakePayload)
            guard newTransport.send(handshakeFrame) else {
                throw DiscordRPCError.connectionClosed
            }
        } catch {
            await teardownSession(reason: nil, emitEvent: false)
            throw error
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.readyContinuation = continuation
                self.readyTimeoutTask?.cancel()
                self.readyTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    guard !Task.isCancelled else { return }
                    await self?.failReadyIfPending(with: DiscordRPCError.timeout, generation: generation)
                }
            }
        } onCancel: {
            Task { await self.disconnect() }
        }
    }

    public func disconnect() {
        Task {
            await teardownSession(reason: nil, emitEvent: false)
        }
    }

    /// Async variant of disconnect for callers that want deterministic teardown before reconnecting.
    public func closeConnection() async {
        await teardownSession(reason: nil, emitEvent: false)
    }

    public func sendRequest(
        cmd: String,
        args: [String: Any] = [:],
        evt: String? = nil,
        timeoutSeconds: TimeInterval = 30.0
    ) async throws -> sending [String: Any] {
        let argsJSON: Data?
        if args.isEmpty {
            argsJSON = nil
        } else {
            argsJSON = try JSONSerialization.data(withJSONObject: args, options: [])
        }
        let responseData = try await sendRequestData(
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

    public func sendRequestData(
        cmd: String,
        argsJSON: Data? = nil,
        evt: String? = nil,
        timeoutSeconds: TimeInterval = 30.0
    ) async throws -> Data {
        guard isSessionActive, let activeTransport = transport else {
            throw DiscordRPCError.notConnected
        }

        let argsObject: Any
        if let argsJSON = argsJSON {
            argsObject = try JSONSerialization.jsonObject(with: argsJSON)
        } else {
            argsObject = [String: Any]()
        }

        let nonce = UUID().uuidString
        var payload: [String: Any] = [
            "cmd": cmd,
            "args": argsObject,
            "nonce": nonce
        ]
        if let evt = evt {
            payload["evt"] = evt
        }

        let frameData = try Self.encodeFrame(opcode: .frame, jsonObject: payload)
        let generation = sessionGeneration

        let responseData = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                self.pendingRequests[nonce] = continuation
                self.pendingTimeoutTasks[nonce] = Task { [weak self] in
                    let clampedSeconds = max(1.0, timeoutSeconds)
                    let nanos = UInt64(clampedSeconds * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanos)
                    guard !Task.isCancelled else { return }
                    await self?.failPendingRequest(
                        nonce: nonce,
                        error: DiscordRPCError.timeout,
                        generation: generation
                    )
                }

                if !activeTransport.send(frameData) {
                    self.pendingTimeoutTasks.removeValue(forKey: nonce)?.cancel()
                    self.pendingRequests.removeValue(forKey: nonce)
                    continuation.resume(throwing: DiscordRPCError.connectionClosed)
                }
            }
        } onCancel: {
            Task { await self.cancelPendingRequest(nonce: nonce) }
        }

        guard let parsed = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] else {
            throw DiscordRPCError.invalidResponse
        }

        if let responseEvt = parsed["evt"] as? String, responseEvt == "ERROR" {
            let errorData = parsed["data"] as? [String: Any]
            let code = (errorData?["code"] as? Int) ?? -1
            let message = (errorData?["message"] as? String) ?? "Unknown Discord RPC error"
            throw DiscordRPCError.rpcError(code: code, message: message)
        }

        return responseData
    }

    // MARK: - OAuth2 Token Helpers

    public nonisolated static func exchangeAuthorizationCode(
        code: String,
        clientId: String,
        clientSecret: String,
        redirectURI: String
    ) async throws -> (accessToken: String, refreshToken: String?) {
        var params: [(String, String)] = [
            ("client_id", clientId.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("client_secret", clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("grant_type", "authorization_code"),
            ("code", code)
        ]
        let trimmedRedirectURI = redirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRedirectURI.isEmpty {
            params.append(("redirect_uri", trimmedRedirectURI))
        }
        return try await performTokenRequest(parameters: params)
    }

    public nonisolated static func refreshAccessToken(
        refreshToken: String,
        clientId: String,
        clientSecret: String
    ) async throws -> (accessToken: String, refreshToken: String?) {
        let params: [(String, String)] = [
            ("client_id", clientId.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("client_secret", clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken)
        ]
        return try await performTokenRequest(parameters: params)
    }

    private nonisolated static func performTokenRequest(
        parameters: [(String, String)]
    ) async throws -> (accessToken: String, refreshToken: String?) {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20.0
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formURLEncode(parameters).data(using: .utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw DiscordRPCError.oauthFailed(error.localizedDescription)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]

        guard (200..<300).contains(statusCode) else {
            let description = nonEmptyString(json["error_description"])
                ?? nonEmptyString(json["error"])
                ?? "HTTP \(statusCode)"
            throw DiscordRPCError.oauthFailed(description)
        }

        guard let accessToken = nonEmptyString(json["access_token"]) else {
            throw DiscordRPCError.oauthFailed("Missing access_token in response.")
        }
        let refreshToken = nonEmptyString(json["refresh_token"])
        return (accessToken: accessToken, refreshToken: refreshToken)
    }

    private nonisolated static func formURLEncode(_ pairs: [(String, String)]) -> String {
        pairs.map { key, value in
            "\(percentEncodeFormComponent(key))=\(percentEncodeFormComponent(value))"
        }.joined(separator: "&")
    }

    private nonisolated static func percentEncodeFormComponent(_ string: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    // MARK: - Internal Frame Handling

    private func handleIncomingData(_ chunk: Data, generation: UInt64) {
        guard generation == sessionGeneration, isSessionActive else {
            return
        }

        readBuffer.append(chunk)

        while true {
            if readBuffer.count >= Self.headerSize {
                let start = readBuffer.startIndex
                let rawOpcode = Self.readUInt32LE(from: readBuffer, at: start)
                let length = Self.readUInt32LE(from: readBuffer, at: start + 4)
                if length > Self.maxPayloadSize || DiscordIPCOpcode(rawValue: rawOpcode) == nil {
                    Task {
                        await self.teardownSession(reason: "Protocol framing error", emitEvent: true)
                    }
                    return
                }
            }

            guard let frame = Self.decodeFrame(from: &readBuffer) else {
                break
            }
            processFrame(frame, generation: generation)
        }
    }

    private func processFrame(_ frame: DiscordIPCFrame, generation: UInt64) {
        switch frame.opcode {
        case .ping:
            let pong = Self.encodeFrame(opcode: .pong, payload: frame.payload)
            _ = transport?.send(pong)

        case .pong:
            break

        case .close:
            let reason = parseCloseReason(from: frame.payload)
            Task {
                await self.teardownSession(reason: reason, emitEvent: true)
            }

        case .handshake, .frame:
            guard let object = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any] else {
                return
            }

            let cmd = object["cmd"] as? String
            let evt = object["evt"] as? String
            let nonce = object["nonce"] as? String

            if evt == "READY" {
                let user = Self.parseReadyUser(from: object)
                resolveReadyIfPending(user: user)
            } else if evt == "ERROR", let pendingReady = readyContinuation, nonce == nil {
                readyTimeoutTask?.cancel()
                readyTimeoutTask = nil
                readyContinuation = nil
                let errorData = object["data"] as? [String: Any]
                let code = (errorData?["code"] as? Int) ?? -1
                let message = (errorData?["message"] as? String) ?? "Handshake rejected"
                pendingReady.resume(throwing: DiscordRPCError.rpcError(code: code, message: message))
            }

            if let nonce = nonce, let continuation = pendingRequests.removeValue(forKey: nonce) {
                pendingTimeoutTasks.removeValue(forKey: nonce)?.cancel()
                continuation.resume(returning: frame.payload)
                return
            }

            guard generation == sessionGeneration else { return }
            var dataJSON: Data? = nil
            if let dataObject = object["data"] {
                if dataObject is NSNull {
                    dataJSON = nil
                } else {
                    dataJSON = try? JSONSerialization.data(withJSONObject: dataObject, options: [])
                }
            }
            eventHandler?(.frame(cmd: cmd, evt: evt, dataJSON: dataJSON))
        }
    }

    private func handleTransportClosed(message: String?, generation: UInt64) {
        guard generation == sessionGeneration else { return }
        Task {
            await self.teardownSession(reason: message, emitEvent: true)
        }
    }

    private func teardownSession(reason: String?, emitEvent: Bool) async {
        guard isSessionActive || transport != nil || readyContinuation != nil || !pendingRequests.isEmpty else {
            return
        }

        isSessionActive = false
        sessionGeneration &+= 1

        eventConsumerTask?.cancel()
        eventConsumerTask = nil

        let activeTransport = transport
        transport = nil
        activeTransport?.stop()

        readBuffer.removeAll(keepingCapacity: false)

        let closeError = DiscordRPCError.connectionClosed

        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        if let continuation = readyContinuation {
            readyContinuation = nil
            continuation.resume(throwing: closeError)
        }

        for (_, task) in pendingTimeoutTasks {
            task.cancel()
        }
        pendingTimeoutTasks.removeAll()

        let requests = pendingRequests
        pendingRequests.removeAll()
        for (_, continuation) in requests {
            continuation.resume(throwing: closeError)
        }

        if emitEvent {
            eventHandler?(.disconnected(reason))
        }
    }

    private func resolveReadyIfPending(user: DiscordUserProfile?) {
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        if let continuation = readyContinuation {
            readyContinuation = nil
            continuation.resume(returning: user)
        }
    }

    private func failReadyIfPending(with error: Error, generation: UInt64) {
        guard generation == sessionGeneration else { return }
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        if let continuation = readyContinuation {
            readyContinuation = nil
            continuation.resume(throwing: error)
        }
    }

    private func failPendingRequest(nonce: String, error: Error, generation: UInt64) {
        guard generation == sessionGeneration else { return }
        pendingTimeoutTasks.removeValue(forKey: nonce)?.cancel()
        if let continuation = pendingRequests.removeValue(forKey: nonce) {
            continuation.resume(throwing: error)
        }
    }

    private func cancelPendingRequest(nonce: String) {
        pendingTimeoutTasks.removeValue(forKey: nonce)?.cancel()
        if let continuation = pendingRequests.removeValue(forKey: nonce) {
            continuation.resume(throwing: CancellationError())
        }
    }

    private func parseCloseReason(from payload: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            return nil
        }
        return Self.nonEmptyString(object["message"])
    }

    // MARK: - Socket Discovery & POSIX Helpers

    private nonisolated static func candidateSocketPaths() -> [String] {
        var paths: [String] = []
        for directory in candidateDirectories() {
            for index in socketRange {
                paths.append("\(directory)/discord-ipc-\(index)")
            }
        }
        return paths
    }

    private nonisolated static func candidateDirectories() -> [String] {
        var candidates: [String] = []
        if let envTmp = ProcessInfo.processInfo.environment["TMPDIR"], !envTmp.isEmpty {
            candidates.append(normalizeDirectory(envTmp))
        }
        let nsTmp = NSTemporaryDirectory()
        if !nsTmp.isEmpty {
            candidates.append(normalizeDirectory(nsTmp))
        }
        candidates.append("/tmp")

        var unique: [String] = []
        var seen: Set<String> = []
        for dir in candidates where !dir.isEmpty && seen.insert(dir).inserted {
            unique.append(dir)
        }
        return unique
    }

    private nonisolated static func normalizeDirectory(_ path: String) -> String {
        var trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private nonisolated static func openFirstAvailableSocket() -> Int32? {
        for path in candidateSocketPaths() {
            if let fd = connectUnixSocket(atPath: path, timeoutMs: 1500) {
                return fd
            }
        }
        return nil
    }

    private nonisolated static func isLiveUnixSocket(atPath path: String) -> Bool {
        guard let fd = connectUnixSocket(atPath: path, timeoutMs: 300) else {
            return false
        }
        close(fd)
        return true
    }

    private nonisolated static func connectUnixSocket(atPath path: String, timeoutMs: Int32) -> Int32? {
        var fileStat = stat()
        guard stat(path, &fileStat) == 0 else {
            return nil
        }
        guard (fileStat.st_mode & S_IFMT) == S_IFSOCK else {
            return nil
        }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)

        let pathBytes = path.utf8CString
        let maxLength = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= maxLength else {
            return nil
        }

        withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
            pathBytes.withUnsafeBytes { sourceBytes in
                rawBuffer.copyMemory(from: sourceBytes)
            }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return nil
        }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let existingFlags = fcntl(fd, F_GETFL, 0)
        guard existingFlags >= 0, fcntl(fd, F_SETFL, existingFlags | O_NONBLOCK) == 0 else {
            close(fd)
            return nil
        }

        let addrLength = socklen_t(MemoryLayout.size(ofValue: address))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPointer in
                Darwin.connect(fd, sockAddrPointer, addrLength)
            }
        }

        if result == 0 {
            return fd
        }

        let code = errno
        if code == EISCONN {
            return fd
        }
        guard code == EINPROGRESS else {
            close(fd)
            return nil
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollResult = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollResult > 0 else {
            close(fd)
            return nil
        }

        var socketError: Int32 = 0
        var errorLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &errorLen) == 0, socketError == 0 else {
            close(fd)
            return nil
        }

        return fd
    }

    // MARK: - Utilities

    private nonisolated static func readUInt32LE(from data: Data, at index: Data.Index) -> UInt32 {
        let b0 = UInt32(data[index])
        let b1 = UInt32(data[index + 1]) << 8
        let b2 = UInt32(data[index + 2]) << 16
        let b3 = UInt32(data[index + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private nonisolated static func nonEmptyString(_ raw: Any?) -> String? {
        guard let string = raw as? String else { return nil }
        return nonEmptyTrimmed(string)
    }

    private nonisolated static func nonEmptyTrimmed(_ string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated static func numericValue(_ raw: Any?) -> Double? {
        if let value = raw as? Double {
            return value
        }
        if let value = raw as? Float {
            return Double(value)
        }
        if let value = raw as? Int {
            return Double(value)
        }
        if let value = raw as? NSNumber {
            return value.doubleValue
        }
        return nil
    }
}

// MARK: - Dedicated Poll-Based Unix Socket Transport

private enum TransportEvent: Sendable {
    case data(Data)
    case closed(String?)
}

/// Owns a connected Unix domain socket fd and performs poll()-based reads on a dedicated serial queue
/// (never blocking Swift's cooperative thread pool).
private final class DiscordIPCTransport: @unchecked Sendable {
    private let lock = NSLock()
    private let readQueue = DispatchQueue(
        label: "com.tibatibangoding.tibatibanotch.discord-ipc",
        qos: .userInitiated
    )

    private var socketFD: Int32
    private var wakeReadFD: Int32 = -1
    private var wakeWriteFD: Int32 = -1
    private var stopped = false
    private var started = false

    init(fd: Int32) {
        self.socketFD = fd

        var wakeFDs: [Int32] = [-1, -1]
        if pipe(&wakeFDs) == 0 {
            self.wakeReadFD = wakeFDs[0]
            self.wakeWriteFD = wakeFDs[1]
            let readFlags = fcntl(self.wakeReadFD, F_GETFL, 0)
            if readFlags >= 0 {
                _ = fcntl(self.wakeReadFD, F_SETFL, readFlags | O_NONBLOCK)
            }
            let writeFlags = fcntl(self.wakeWriteFD, F_GETFL, 0)
            if writeFlags >= 0 {
                _ = fcntl(self.wakeWriteFD, F_SETFL, writeFlags | O_NONBLOCK)
            }
        }
    }

    deinit {
        stop()
    }

    func startReading(
        onData: @escaping @Sendable (Data) -> Void,
        onClose: @escaping @Sendable (String?) -> Void
    ) {
        lock.lock()
        guard !started, !stopped, socketFD >= 0 else {
            lock.unlock()
            return
        }
        started = true
        let fd = socketFD
        let wakeFD = wakeReadFD
        lock.unlock()

        readQueue.async { [weak self] in
            self?.runReadLoop(fd: fd, wakeFD: wakeFD, onData: onData, onClose: onClose)
        }
    }

    func send(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }

        var totalWritten = 0
        let totalBytes = data.count

        while totalWritten < totalBytes {
            lock.lock()
            let fd = socketFD
            let isStopped = stopped
            guard !isStopped, fd >= 0 else {
                lock.unlock()
                return false
            }

            let written: Int = data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return -1 }
                let ptr = base.advanced(by: totalWritten)
                return Darwin.write(fd, ptr, totalBytes - totalWritten)
            }
            let err = errno
            lock.unlock()

            if written > 0 {
                totalWritten += written
            } else if written == -1 && err == EINTR {
                continue
            } else if written == -1 && (err == EAGAIN || err == EWOULDBLOCK) {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT | POLLERR | POLLHUP), revents: 0)
                let res = Darwin.poll(&pfd, 1, 250)
                if res < 0 && errno != EINTR {
                    return false
                }
                if (pfd.revents & Int16(POLLERR | POLLHUP)) != 0 {
                    return false
                }
            } else {
                return false
            }
        }

        return true
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let fd = socketFD
        let wakeWrite = wakeWriteFD
        let shouldCloseImmediately = !started
        if shouldCloseImmediately {
            socketFD = -1
            wakeReadFD = -1
            wakeWriteFD = -1
        }
        let wakeRead = wakeReadFD
        lock.unlock()

        if wakeWrite >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(wakeWrite, &byte, 1)
        }
        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
        }

        if shouldCloseImmediately {
            if fd >= 0 { close(fd) }
            if wakeRead >= 0 { close(wakeRead) }
            if wakeWrite >= 0 { close(wakeWrite) }
        }
    }

    private func runReadLoop(
        fd: Int32,
        wakeFD: Int32,
        onData: @escaping @Sendable (Data) -> Void,
        onClose: @escaping @Sendable (String?) -> Void
    ) {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var closeReason: String? = nil

        defer {
            closeAllDescriptors()
            let wasStopped = isStopped()
            if !wasStopped {
                onClose(closeReason)
            }
        }

        while !isStopped() {
            var descriptors: [pollfd] = [
                pollfd(fd: fd, events: Int16(POLLIN | POLLERR | POLLHUP), revents: 0)
            ]
            if wakeFD >= 0 {
                descriptors.append(pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0))
            }

            let count = nfds_t(descriptors.count)
            let pollResult = descriptors.withUnsafeMutableBufferPointer { buf in
                Darwin.poll(buf.baseAddress, count, 250)
            }

            if pollResult < 0 {
                if errno == EINTR {
                    continue
                }
                closeReason = "IPC socket poll failed."
                break
            }

            if pollResult == 0 {
                continue
            }

            if descriptors.count > 1 && (descriptors[1].revents & Int16(POLLIN)) != 0 {
                break
            }

            let socketEvents = descriptors[0].revents
            if (socketEvents & Int16(POLLIN)) != 0 {
                let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                    guard let base = rawBuffer.baseAddress else { return -1 }
                    return Darwin.read(fd, base, rawBuffer.count)
                }

                if bytesRead > 0 {
                    onData(Data(buffer[0..<bytesRead]))
                } else if bytesRead == 0 {
                    closeReason = nil
                    break
                } else {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
                        continue
                    }
                    closeReason = "IPC socket read error."
                    break
                }
            } else if (socketEvents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                closeReason = nil
                break
            }
        }
    }

    private func isStopped() -> Bool {
        lock.lock()
        let value = stopped
        lock.unlock()
        return value
    }

    private func closeAllDescriptors() {
        lock.lock()
        stopped = true
        let fd = socketFD
        let wakeRead = wakeReadFD
        let wakeWrite = wakeWriteFD
        socketFD = -1
        wakeReadFD = -1
        wakeWriteFD = -1
        lock.unlock()

        if fd >= 0 { close(fd) }
        if wakeRead >= 0 { close(wakeRead) }
        if wakeWrite >= 0 { close(wakeWrite) }
    }
}
