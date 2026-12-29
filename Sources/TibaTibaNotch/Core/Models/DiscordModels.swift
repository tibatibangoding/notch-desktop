import Foundation

public enum DiscordNotificationLevel: String, CaseIterable, Codable, Sendable, Identifiable {
    case all
    case mentionsAndDMs
    case off

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all:
            return "All Messages"
        case .mentionsAndDMs:
            return "Mentions & DMs"
        case .off:
            return "Off"
        }
    }
}

public struct DiscordUserProfile: Sendable, Equatable {
    public let id: String
    public let username: String
    public let displayName: String
    public let avatarHash: String?

    public init(
        id: String,
        username: String,
        displayName: String,
        avatarHash: String? = nil
    ) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.avatarHash = avatarHash
    }
}

public struct DiscordVoiceParticipant: Identifiable, Sendable, Equatable {
    public let id: String
    public let username: String
    public let displayName: String
    public let isMuted: Bool
    public let isDeafened: Bool
    public let isSelfMuted: Bool
    public let isSelfDeafened: Bool

    public init(
        id: String,
        username: String,
        displayName: String,
        isMuted: Bool = false,
        isDeafened: Bool = false,
        isSelfMuted: Bool = false,
        isSelfDeafened: Bool = false
    ) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.isMuted = isMuted
        self.isDeafened = isDeafened
        self.isSelfMuted = isSelfMuted
        self.isSelfDeafened = isSelfDeafened
    }
}

public enum DiscordRPCConnectionState: Equatable, Sendable {
    case disconnected
    case desktopNotRunning
    case needsConfiguration
    case connecting
    case authorizing
    case connected
    case error(String)
}

public struct DiscordVoiceState: Sendable, Equatable {
    public let isConnected: Bool
    public let channelName: String?
    public let guildName: String?
    public let isMuted: Bool
    public let isDeafened: Bool
    public let channelId: String?
    public let guildId: String?
    public let participants: [DiscordVoiceParticipant]
    public let inputVolume: Double
    public let outputVolume: Double

    public static let disconnected = DiscordVoiceState(
        isConnected: false,
        channelName: nil,
        guildName: nil,
        isMuted: false,
        isDeafened: false
    )

    public init(
        isConnected: Bool,
        channelName: String? = nil,
        guildName: String? = nil,
        isMuted: Bool = false,
        isDeafened: Bool = false,
        channelId: String? = nil,
        guildId: String? = nil,
        participants: [DiscordVoiceParticipant] = [],
        inputVolume: Double = 100,
        outputVolume: Double = 100
    ) {
        self.isConnected = isConnected
        self.channelName = channelName
        self.guildName = guildName
        self.isMuted = isMuted
        self.isDeafened = isDeafened
        self.channelId = channelId
        self.guildId = guildId
        self.participants = participants
        self.inputVolume = inputVolume
        self.outputVolume = outputVolume
    }
}
