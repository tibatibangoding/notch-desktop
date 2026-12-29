import CoreGraphics
import Foundation

public enum NotchState: Equatable, Sendable, CaseIterable {
    case idle
    case compactPill
    case expandedStandard
    case expandedDiscord
    case dropZone

    public var referenceSize: CGSize {
        switch self {
        case .idle:
            return CGSize(width: 200, height: 32)
        case .compactPill:
            return CGSize(width: 340, height: 36)
        case .expandedStandard:
            return CGSize(width: 540, height: 240)
        case .expandedDiscord:
            return CGSize(width: 1140, height: 600)
        case .dropZone:
            return CGSize(width: 420, height: 150)
        }
    }

    public var isExpanded: Bool {
        switch self {
        case .expandedStandard, .expandedDiscord:
            return true
        case .idle, .compactPill, .dropZone:
            return false
        }
    }
}

public enum NotchTab: String, CaseIterable, Identifiable, Codable, Sendable {
    case agents
    case media
    case discord
    case converter

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .agents:
            return "Agents"
        case .media:
            return "Media"
        case .discord:
            return "Discord"
        case .converter:
            return "Convert"
        }
    }

    public var iconName: String {
        switch self {
        case .agents:
            return "terminal.fill"
        case .media:
            return "music.note"
        case .discord:
            return "bubble.left.and.bubble.right.fill"
        case .converter:
            return "arrow.triangle.2.circlepath"
        }
    }
}

public struct CompactAlert: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sourceIcon: String
    public let accentHex: String
    public let title: String
    public let subtitle: String
    public let badgeCount: Int
    public let targetTab: NotchTab
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        sourceIcon: String,
        accentHex: String,
        title: String,
        subtitle: String,
        badgeCount: Int = 1,
        targetTab: NotchTab,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sourceIcon = sourceIcon
        self.accentHex = accentHex
        self.title = title
        self.subtitle = subtitle
        self.badgeCount = badgeCount
        self.targetTab = targetTab
        self.createdAt = createdAt
    }
}

public enum DisplayPreference: Codable, Equatable, Sendable, Hashable {
    case builtIn
    case primary
    case mouseScreen
    case specific(id: String)

    public var displayName: String {
        switch self {
        case .builtIn:
            return "Built-in Display"
        case .primary:
            return "Primary Display"
        case .mouseScreen:
            return "Follow Cursor"
        case .specific(let id):
            return "Display (\(id))"
        }
    }
}

public enum FullscreenBehavior: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case show
    case compactOnly
    case hide

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .show:
            return "Show Normally"
        case .compactOnly:
            return "Compact Alerts Only"
        case .hide:
            return "Hide in Fullscreen"
        }
    }
}
