import Foundation

public enum MediaSource: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case appleMusic
    case spotify
    case youtubeMusic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleMusic:
            return "Apple Music"
        case .spotify:
            return "Spotify"
        case .youtubeMusic:
            return "YouTube Music"
        }
    }

    public var assetIconName: String {
        switch self {
        case .appleMusic:
            return "AppleMusicLogo"
        case .spotify:
            return "SpotifyLogo"
        case .youtubeMusic:
            return "YouTubeMusicLogo"
        }
    }

    public var accentHex: String {
        switch self {
        case .appleMusic:
            return "#FA243C"
        case .spotify:
            return "#1DB954"
        case .youtubeMusic:
            return "#FF0033"
        }
    }

    public static func normalizedPriority(_ sources: [MediaSource]) -> [MediaSource] {
        var result: [MediaSource] = []
        result.reserveCapacity(allCases.count)
        for source in sources where !result.contains(source) {
            result.append(source)
        }
        for source in allCases where !result.contains(source) {
            result.append(source)
        }
        return result
    }
}

public struct MediaTrack: Sendable, Equatable {
    public let title: String
    public let artist: String
    public let album: String
    public let artworkData: Data?
    public let artworkURL: URL?
    public let duration: TimeInterval
    public let position: TimeInterval
    public let isPlaying: Bool
    public let source: MediaSource
    public let updatedAt: Date

    public init(
        title: String,
        artist: String,
        album: String = "",
        artworkData: Data? = nil,
        artworkURL: URL? = nil,
        duration: TimeInterval = 0,
        position: TimeInterval = 0,
        isPlaying: Bool = false,
        source: MediaSource,
        updatedAt: Date = Date()
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkData = artworkData
        self.artworkURL = artworkURL
        self.duration = duration
        self.position = position
        self.isPlaying = isPlaying
        self.source = source
        self.updatedAt = updatedAt
    }

    public func updating(
        artworkData: Data? = nil,
        isPlaying: Bool? = nil,
        position: TimeInterval? = nil,
        duration: TimeInterval? = nil,
        updatedAt: Date? = nil
    ) -> MediaTrack {
        MediaTrack(
            title: title,
            artist: artist,
            album: album,
            artworkData: artworkData ?? self.artworkData,
            artworkURL: artworkURL,
            duration: duration ?? self.duration,
            position: position ?? self.position,
            isPlaying: isPlaying ?? self.isPlaying,
            source: source,
            updatedAt: updatedAt ?? self.updatedAt
        )
    }
}

public enum MediaCommand: Sendable, Equatable {
    case playPause
    case play
    case pause
    case next
    case previous
    case seek(Double)
}

public struct YTMusicBridgePayload: Codable, Sendable {
    public let title: String?
    public let artist: String?
    public let album: String?
    public let artworkURL: String?
    public let duration: Double?
    public let position: Double?
    public let isPlaying: Bool?
    public let tabURL: String?
    public let timestamp: Double?

    public init(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        artworkURL: String? = nil,
        duration: Double? = nil,
        position: Double? = nil,
        isPlaying: Bool? = nil,
        tabURL: String? = nil,
        timestamp: Double? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.duration = duration
        self.position = position
        self.isPlaying = isPlaying
        self.tabURL = tabURL
        self.timestamp = timestamp
    }
}
