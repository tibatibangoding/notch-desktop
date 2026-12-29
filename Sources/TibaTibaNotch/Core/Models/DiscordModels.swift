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

    public var effectiveMuted: Bool {
        isMuted || isSelfMuted || effectiveDeafened
    }

    public var effectiveDeafened: Bool {
        isDeafened || isSelfDeafened
    }

    public var initials: String {
        let source = displayName.isEmpty ? username : displayName
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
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

public struct DiscordAlertEvent: Sendable, Equatable {
    public let author: String
    public let channel: String
    public let preview: String
    public let isMentionOrDM: Bool
    public let unreadCount: Int

    public init(
        author: String,
        channel: String,
        preview: String,
        isMentionOrDM: Bool,
        unreadCount: Int
    ) {
        self.author = author
        self.channel = channel
        self.preview = preview
        self.isMentionOrDM = isMentionOrDM
        self.unreadCount = unreadCount
    }
}

public struct DiscordGuildSummary: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let iconHash: String?
    public let iconURL: URL?
    public let initials: String

    public init(
        id: String,
        name: String,
        iconHash: String? = nil,
        iconURL: URL? = nil,
        initials: String
    ) {
        self.id = id
        self.name = name
        self.iconHash = iconHash
        self.iconURL = iconURL
        self.initials = initials
    }
}

public struct DiscordChannelSummary: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let guildId: String?
    public let name: String
    public let type: Int
    public let position: Int?
    public let parentId: String?
    public let messageCount: Int?

    public var isVoice: Bool {
        type == 2 || type == 13
    }

    public var isText: Bool {
        type == 0 || type == 5
    }

    public var isCategory: Bool {
        type == 4
    }

    public var isThread: Bool {
        type == 10 || type == 11 || type == 12
    }

    public var isPrivateThread: Bool {
        type == 12
    }

    public var isMessageable: Bool {
        isText || isThread
    }

    public init(
        id: String,
        guildId: String? = nil,
        name: String,
        type: Int,
        position: Int? = nil,
        parentId: String? = nil,
        messageCount: Int? = nil
    ) {
        self.id = id
        self.guildId = guildId
        self.name = name
        self.type = type
        self.position = position
        self.parentId = parentId
        self.messageCount = messageCount
    }
}

public struct DiscordChannelSection: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String?
    public let channels: [DiscordChannelSummary]

    public init(
        id: String,
        title: String?,
        channels: [DiscordChannelSummary]
    ) {
        self.id = id
        self.title = title
        self.channels = channels
    }
}

public struct DiscordMessageAttachment: Identifiable, Sendable, Equatable {
    private static let videoExtensions: Set<String> = ["mp4", "mov", "webm", "mkv", "avi", "m4v"]
    private static let audioExtensions: Set<String> = ["mp3", "wav", "flac", "ogg", "m4a", "opus", "aac"]
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif"
    ]

    public let id: String
    public let filename: String
    public let url: URL
    public let previewURL: URL?
    public let contentType: String?
    public let sizeBytes: Int?
    public let width: Int?
    public let height: Int?

    public init(
        id: String,
        filename: String,
        url: URL,
        previewURL: URL? = nil,
        contentType: String? = nil,
        sizeBytes: Int? = nil,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.id = id
        self.filename = filename
        self.url = url
        self.previewURL = previewURL
        self.contentType = contentType
        self.sizeBytes = sizeBytes
        self.width = width
        self.height = height
    }

    public static func classifyIsVideo(contentType: String?, fileExtension: String) -> Bool {
        if let mime = contentType?.lowercased(), mime.hasPrefix("video/") {
            return true
        }
        return videoExtensions.contains(fileExtension.lowercased())
    }

    public static func classifyIsAudio(contentType: String?, fileExtension: String) -> Bool {
        if let mime = contentType?.lowercased(), mime.hasPrefix("audio/") {
            return true
        }
        return audioExtensions.contains(fileExtension.lowercased())
    }

    public static func classifyIsImage(
        contentType: String?,
        fileExtension: String,
        width: Int?,
        height: Int?
    ) -> Bool {
        if classifyIsVideo(contentType: contentType, fileExtension: fileExtension)
            || classifyIsAudio(contentType: contentType, fileExtension: fileExtension) {
            return false
        }
        if let mime = contentType?.lowercased(), mime.hasPrefix("image/") {
            return true
        }
        if imageExtensions.contains(fileExtension.lowercased()) {
            return true
        }
        return width != nil && height != nil
    }

    private var fileExtension: String {
        let nameExt = (filename as NSString).pathExtension.lowercased()
        if !nameExt.isEmpty {
            return nameExt
        }
        return url.pathExtension.lowercased()
    }

    public var isVideo: Bool {
        Self.classifyIsVideo(contentType: contentType, fileExtension: fileExtension)
    }

    public var isAudio: Bool {
        Self.classifyIsAudio(contentType: contentType, fileExtension: fileExtension)
    }

    public var isImage: Bool {
        Self.classifyIsImage(
            contentType: contentType,
            fileExtension: fileExtension,
            width: width,
            height: height
        )
    }

    public var formattedSize: String? {
        guard let bytes = sizeBytes, bytes > 0 else {
            return nil
        }
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let kilobytes = Double(bytes) / 1024.0
        if bytes < 1024 * 1024 {
            return "\(Int(kilobytes.rounded())) KB"
        }
        let megabytes = kilobytes / 1024.0
        if bytes < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", locale: Locale(identifier: "en_US_POSIX"), megabytes)
        }
        let gigabytes = megabytes / 1024.0
        return String(format: "%.1f GB", locale: Locale(identifier: "en_US_POSIX"), gigabytes)
    }
}

public struct DiscordEmbedField: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let value: String
    public let inline: Bool

    public init(
        id: String,
        name: String,
        value: String,
        inline: Bool = false
    ) {
        self.id = id
        self.name = name
        self.value = value
        self.inline = inline
    }
}

public struct DiscordMessageEmbed: Identifiable, Sendable, Equatable {
    public let id: String
    public let authorName: String?
    public let title: String?
    public let url: URL?
    public let description: String?
    public let fields: [DiscordEmbedField]
    public let footerText: String?
    public let colorHex: String?
    public let imageURL: URL?
    public let thumbnailURL: URL?

    public init(
        id: String,
        authorName: String? = nil,
        title: String? = nil,
        url: URL? = nil,
        description: String? = nil,
        fields: [DiscordEmbedField] = [],
        footerText: String? = nil,
        colorHex: String? = nil,
        imageURL: URL? = nil,
        thumbnailURL: URL? = nil
    ) {
        self.id = id
        self.authorName = authorName
        self.title = title
        self.url = url
        self.description = description
        self.fields = fields
        self.footerText = footerText
        self.colorHex = colorHex
        self.imageURL = imageURL
        self.thumbnailURL = thumbnailURL
    }

    public var hasVisibleContent: Bool {
        authorName != nil
            || title != nil
            || description != nil
            || !fields.isEmpty
            || footerText != nil
            || imageURL != nil
            || thumbnailURL != nil
    }
}

public struct DiscordMentionCandidate: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let username: String
    public let avatarURL: URL?
    public let isSpecial: Bool
    public let isBot: Bool
    public let isRole: Bool
    public let roleColorHex: String?

    public init(
        id: String,
        displayName: String,
        username: String,
        avatarURL: URL? = nil,
        isSpecial: Bool = false,
        isBot: Bool = false,
        isRole: Bool = false,
        roleColorHex: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.username = username
        self.avatarURL = avatarURL
        self.isSpecial = isSpecial
        self.isBot = isBot
        self.isRole = isRole
        self.roleColorHex = roleColorHex
    }

    public var insertText: String {
        isSpecial ? "@\(username)" : "@\(displayName)"
    }

    public var wireToken: String {
        if isSpecial {
            return "@\(username)"
        }
        if isRole {
            let rawRoleId = id.hasPrefix("role:") ? String(id.dropFirst(5)) : id
            return "<@&\(rawRoleId)>"
        }
        return "<@\(id)>"
    }

    public var subtitle: String {
        if id == "everyone" {
            return "Notify everyone in this channel"
        }
        if id == "here" {
            return "Notify online members"
        }
        if isRole {
            return "Role"
        }
        return "@\(username)"
    }

    public static let everyone = DiscordMentionCandidate(
        id: "everyone",
        displayName: "everyone",
        username: "everyone",
        isSpecial: true
    )

    public static let here = DiscordMentionCandidate(
        id: "here",
        displayName: "here",
        username: "here",
        isSpecial: true
    )
}

public struct DiscordComponentButton: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let url: URL?
    public let style: Int
    public let isDisabled: Bool
    public let emoji: String?

    public init(
        id: String,
        label: String,
        url: URL? = nil,
        style: Int = 2,
        isDisabled: Bool = false,
        emoji: String? = nil
    ) {
        self.id = id
        self.label = label
        self.url = url
        self.style = style
        self.isDisabled = isDisabled
        self.emoji = emoji
    }

    public var isLink: Bool {
        url != nil || style == 5
    }
}

public enum DiscordComponentBlock: Identifiable, Sendable, Equatable {
    case text(id: String, content: String)
    case separator(id: String, showDivider: Bool, largeSpacing: Bool)
    case buttons(id: String, buttons: [DiscordComponentButton])
    case media(id: String, urls: [URL])

    public var id: String {
        switch self {
        case .text(let id, _),
             .separator(let id, _, _),
             .buttons(let id, _),
             .media(let id, _):
            return id
        }
    }
}

public struct DiscordComponentCard: Identifiable, Sendable, Equatable {
    public let id: String
    public let accentColorHex: String?
    public let blocks: [DiscordComponentBlock]

    public init(
        id: String,
        accentColorHex: String? = nil,
        blocks: [DiscordComponentBlock] = []
    ) {
        self.id = id
        self.accentColorHex = accentColorHex
        self.blocks = blocks
    }

    public var hasVisibleContent: Bool {
        !blocks.isEmpty
    }
}

public struct DiscordMessageItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let channelId: String
    public let authorName: String
    public let authorUsername: String
    public let content: String
    public let timestamp: Date?
    public let attachmentCount: Int
    public let authorId: String?
    public let authorAvatarURL: URL?
    public let embedTitle: String?
    public let embedDescription: String?
    public let stickerNames: [String]
    public let attachments: [DiscordMessageAttachment]
    public let embedImageURL: URL?
    public let thread: DiscordChannelSummary?
    public let isBot: Bool
    public let embeds: [DiscordMessageEmbed]
    public let mentionedUsers: [DiscordMentionCandidate]
    public let componentCards: [DiscordComponentCard]
    public let actionButtons: [DiscordComponentButton]
    public let isComponentsFallbackContent: Bool
    public let isEdited: Bool

    public init(
        id: String,
        channelId: String,
        authorName: String,
        authorUsername: String,
        content: String,
        timestamp: Date? = nil,
        attachmentCount: Int = 0,
        authorId: String? = nil,
        authorAvatarURL: URL? = nil,
        embedTitle: String? = nil,
        embedDescription: String? = nil,
        stickerNames: [String] = [],
        attachments: [DiscordMessageAttachment] = [],
        embedImageURL: URL? = nil,
        thread: DiscordChannelSummary? = nil,
        isBot: Bool = false,
        embeds: [DiscordMessageEmbed] = [],
        mentionedUsers: [DiscordMentionCandidate] = [],
        componentCards: [DiscordComponentCard] = [],
        actionButtons: [DiscordComponentButton] = [],
        isComponentsFallbackContent: Bool = false,
        isEdited: Bool = false
    ) {
        self.id = id
        self.channelId = channelId
        self.authorName = authorName
        self.authorUsername = authorUsername
        self.content = content
        self.timestamp = timestamp
        self.attachmentCount = attachmentCount
        self.authorId = authorId
        self.authorAvatarURL = authorAvatarURL
        self.embedTitle = embedTitle
        self.embedDescription = embedDescription
        self.stickerNames = stickerNames
        self.attachments = attachments
        self.embedImageURL = embedImageURL
        self.thread = thread
        self.isBot = isBot
        self.embeds = embeds
        self.mentionedUsers = mentionedUsers
        self.componentCards = componentCards
        self.actionButtons = actionButtons
        self.isComponentsFallbackContent = isComponentsFallbackContent
        self.isEdited = isEdited
    }
}
