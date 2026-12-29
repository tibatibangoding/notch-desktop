import Carbon.HIToolbox
import Foundation

public struct HotkeyShortcut: Codable, Sendable, Equatable {
    public let keyCode: UInt32
    public let modifiers: UInt32
    public let displayString: String

    public static let defaultShortcut = HotkeyShortcut(
        keyCode: 45,
        modifiers: UInt32(optionKey | shiftKey),
        displayString: "⌥⇧N"
    )

    public init(keyCode: UInt32, modifiers: UInt32, displayString: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayString = displayString
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    // General
    public var launchAtLogin: Bool
    public var displayPreference: DisplayPreference
    public var hoverDelayMs: Int
    public var fullscreenBehavior: FullscreenBehavior
    public var globalHotkey: HotkeyShortcut
    public var showIdleMascot: Bool

    // AI Agents
    public var hookServerPort: Int
    public var hookBearerToken: String
    public var enabledAgents: [AgentKind: Bool]

    // Media
    public var mediaPriority: [MediaSource]
    public var autoHideMediaWhenPaused: Bool

    // Discord
    public var discordNotificationLevel: DiscordNotificationLevel
    public var discordIdleSuspendMinutes: Int
    public var discordWebZoom: Double
    public var discordRouteVoiceToDesktop: Bool
    public var discordClientId: String
    public var discordClientSecret: String
    public var discordRedirectURI: String
    public var discordAccessToken: String
    public var discordRefreshToken: String

    // Converter
    public var converterOutputLocation: ConverterOutputLocation
    public var defaultQualityPreset: QualityPreset
    public var customBinaryPaths: [String: String]

    // About
    public var appcastURL: String
    public var autoCheckUpdates: Bool

    public static let `default` = AppSettings()

    public init(
        launchAtLogin: Bool = false,
        displayPreference: DisplayPreference = .builtIn,
        hoverDelayMs: Int = 220,
        fullscreenBehavior: FullscreenBehavior = .compactOnly,
        globalHotkey: HotkeyShortcut = .defaultShortcut,
        showIdleMascot: Bool = true,
        hookServerPort: Int = 7842,
        hookBearerToken: String = "",
        enabledAgents: [AgentKind: Bool] = AppSettings.defaultEnabledAgents,
        mediaPriority: [MediaSource] = [.appleMusic, .spotify, .youtubeMusic],
        autoHideMediaWhenPaused: Bool = true,
        discordNotificationLevel: DiscordNotificationLevel = .off,
        discordIdleSuspendMinutes: Int = 10,
        discordWebZoom: Double = 0.75,
        discordRouteVoiceToDesktop: Bool = true,
        discordClientId: String = "",
        discordClientSecret: String = "",
        discordRedirectURI: String = "http://127.0.0.1",
        discordAccessToken: String = "",
        discordRefreshToken: String = "",
        converterOutputLocation: ConverterOutputLocation = .custom("~/Downloads/TibaTibaNotch"),
        defaultQualityPreset: QualityPreset = .balanced,
        customBinaryPaths: [String: String] = AppSettings.defaultCustomBinaryPaths,
        appcastURL: String = "https://tibatibangoding.dev/tibatibanotch/appcast.xml",
        autoCheckUpdates: Bool = true
    ) {
        self.launchAtLogin = launchAtLogin
        self.displayPreference = displayPreference
        self.hoverDelayMs = hoverDelayMs
        self.fullscreenBehavior = fullscreenBehavior
        self.globalHotkey = globalHotkey
        self.showIdleMascot = showIdleMascot
        self.hookServerPort = hookServerPort
        self.hookBearerToken = hookBearerToken
        self.enabledAgents = enabledAgents
        self.mediaPriority = mediaPriority
        self.autoHideMediaWhenPaused = autoHideMediaWhenPaused
        self.discordNotificationLevel = discordNotificationLevel
        self.discordIdleSuspendMinutes = discordIdleSuspendMinutes
        self.discordWebZoom = discordWebZoom
        self.discordRouteVoiceToDesktop = discordRouteVoiceToDesktop
        self.discordClientId = discordClientId
        self.discordClientSecret = discordClientSecret
        self.discordRedirectURI = discordRedirectURI
        self.discordAccessToken = discordAccessToken
        self.discordRefreshToken = discordRefreshToken
        self.converterOutputLocation = converterOutputLocation
        self.defaultQualityPreset = defaultQualityPreset
        self.customBinaryPaths = customBinaryPaths
        self.appcastURL = appcastURL
        self.autoCheckUpdates = autoCheckUpdates
    }

    private enum CodingKeys: String, CodingKey {
        case launchAtLogin
        case displayPreference
        case hoverDelayMs
        case fullscreenBehavior
        case globalHotkey
        case showIdleMascot
        case hookServerPort
        case hookBearerToken
        case enabledAgents
        case mediaPriority
        case autoHideMediaWhenPaused
        case discordNotificationLevel
        case discordIdleSuspendMinutes
        case discordWebZoom
        case discordRouteVoiceToDesktop
        case discordClientId
        case discordClientSecret
        case discordRedirectURI
        case discordAccessToken
        case discordRefreshToken
        case converterOutputLocation
        case defaultQualityPreset
        case customBinaryPaths
        case appcastURL
        case autoCheckUpdates
    }

    public init(from decoder: Decoder) throws {
        let defaults = AppSettings.default
        let container = try decoder.container(keyedBy: CodingKeys.self)

        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        self.displayPreference = try container.decodeIfPresent(DisplayPreference.self, forKey: .displayPreference) ?? defaults.displayPreference
        self.hoverDelayMs = try container.decodeIfPresent(Int.self, forKey: .hoverDelayMs) ?? defaults.hoverDelayMs
        self.fullscreenBehavior = try container.decodeIfPresent(FullscreenBehavior.self, forKey: .fullscreenBehavior) ?? defaults.fullscreenBehavior
        self.globalHotkey = try container.decodeIfPresent(HotkeyShortcut.self, forKey: .globalHotkey) ?? defaults.globalHotkey
        self.showIdleMascot = try container.decodeIfPresent(Bool.self, forKey: .showIdleMascot) ?? defaults.showIdleMascot
        self.hookServerPort = try container.decodeIfPresent(Int.self, forKey: .hookServerPort) ?? defaults.hookServerPort
        self.hookBearerToken = try container.decodeIfPresent(String.self, forKey: .hookBearerToken) ?? defaults.hookBearerToken
        self.enabledAgents = try container.decodeIfPresent([AgentKind: Bool].self, forKey: .enabledAgents) ?? defaults.enabledAgents
        self.mediaPriority = try container.decodeIfPresent([MediaSource].self, forKey: .mediaPriority) ?? defaults.mediaPriority
        self.autoHideMediaWhenPaused = try container.decodeIfPresent(Bool.self, forKey: .autoHideMediaWhenPaused) ?? defaults.autoHideMediaWhenPaused
        self.discordNotificationLevel = try container.decodeIfPresent(DiscordNotificationLevel.self, forKey: .discordNotificationLevel) ?? defaults.discordNotificationLevel
        self.discordIdleSuspendMinutes = try container.decodeIfPresent(Int.self, forKey: .discordIdleSuspendMinutes) ?? defaults.discordIdleSuspendMinutes
        self.discordWebZoom = try container.decodeIfPresent(Double.self, forKey: .discordWebZoom) ?? defaults.discordWebZoom
        self.discordRouteVoiceToDesktop = try container.decodeIfPresent(Bool.self, forKey: .discordRouteVoiceToDesktop) ?? defaults.discordRouteVoiceToDesktop
        self.discordClientId = try container.decodeIfPresent(String.self, forKey: .discordClientId) ?? defaults.discordClientId
        self.discordClientSecret = try container.decodeIfPresent(String.self, forKey: .discordClientSecret) ?? defaults.discordClientSecret
        self.discordRedirectURI = try container.decodeIfPresent(String.self, forKey: .discordRedirectURI) ?? defaults.discordRedirectURI
        self.discordAccessToken = try container.decodeIfPresent(String.self, forKey: .discordAccessToken) ?? defaults.discordAccessToken
        self.discordRefreshToken = try container.decodeIfPresent(String.self, forKey: .discordRefreshToken) ?? defaults.discordRefreshToken
        self.converterOutputLocation = try container.decodeIfPresent(ConverterOutputLocation.self, forKey: .converterOutputLocation) ?? defaults.converterOutputLocation
        self.defaultQualityPreset = try container.decodeIfPresent(QualityPreset.self, forKey: .defaultQualityPreset) ?? defaults.defaultQualityPreset
        self.customBinaryPaths = try container.decodeIfPresent([String: String].self, forKey: .customBinaryPaths) ?? defaults.customBinaryPaths
        self.appcastURL = try container.decodeIfPresent(String.self, forKey: .appcastURL) ?? defaults.appcastURL
        self.autoCheckUpdates = try container.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? defaults.autoCheckUpdates
    }

    public static var defaultEnabledAgents: [AgentKind: Bool] {
        var map: [AgentKind: Bool] = [:]
        for agent in AgentKind.allCases {
            map[agent] = true
        }
        return map
    }

    public static let defaultCustomBinaryPaths: [String: String] = [
        "ffmpeg": "",
        "pandoc": "",
        "7zz": "",
        "magick": ""
    ]
}
