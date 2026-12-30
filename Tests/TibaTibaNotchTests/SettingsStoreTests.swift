import AppKit
import Carbon.HIToolbox
import Foundation
import SwiftUI
import XCTest
@testable import TibaTibaNotch

final class SettingsStoreTests: XCTestCase {
    private var suiteName: String!
    private var userDefaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "test.tibatibanotch.settings.\(UUID().uuidString)"
        userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        if let suiteName = suiteName {
            userDefaults?.removePersistentDomain(forName: suiteName)
        }
        userDefaults = nil
        suiteName = nil
        try super.tearDownWithError()
    }

    func testSettingsPersistenceRoundTrip() async throws {
        let suite = try XCTUnwrap(suiteName)
        try await Self.verifySettingsPersistenceRoundTrip(suiteName: suite)
    }

    @MainActor
    private static func verifySettingsPersistenceRoundTrip(suiteName: String) throws {
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = SettingsStore(userDefaults: userDefaults)

        // General
        store.settings.launchAtLogin = true
        store.settings.displayPreference = .specific(id: "DELL-U2723QE")
        store.settings.hoverDelayMs = 450
        store.settings.fullscreenBehavior = .show
        store.settings.globalHotkey = HotkeyShortcut(
            keyCode: 46,
            modifiers: UInt32(cmdKey | shiftKey),
            displayString: "⌘⇧M"
        )
        store.settings.mascotAppearance = MascotAppearance(
            bodyTopHex: "#191B2E",
            bodyBottomHex: "#0B0C16",
            rimHex: "#00E5FF",
            glowHex: "#00E5FF",
            leftEyeHex: "#00E5FF",
            rightEyeHex: "#FF2E93",
            winkEyeHex: "#FFF176",
            mouthHex: "#E2F1FF",
            sparkHex: "#FFEA00",
            dizzyAccentHex: "#FF2E93",
            pendingBadgeHex: "#00E5FF",
            useMediaAccentWhenPlaying: false
        )

        // Agents
        store.settings.hookServerPort = 9876
        store.settings.hookBearerToken = "secret-bearer-token"
        store.settings.enabledAgents = [
            .claudeCode: true,
            .codex: false,
            .antigravity: true,
            .opencode: false,
            .hermes: true
        ]

        // Media
        store.settings.mediaPriority = [.youtubeMusic, .spotify, .appleMusic]
        store.settings.autoHideMediaWhenPaused = false

        // Discord
        store.settings.discordNotificationLevel = .all
        store.settings.discordIdleSuspendMinutes = 25
        store.settings.discordWebZoom = 0.90
        store.settings.discordRouteVoiceToDesktop = false
        store.settings.discordClientId = "1234567890"
        store.settings.discordClientSecret = "super-secret"
        store.settings.discordRedirectURI = "http://127.0.0.1:8080/callback"

        // Converter
        store.settings.converterOutputLocation = .sameAsSource
        store.settings.defaultQualityPreset = .webOptimized
        store.settings.customBinaryPaths = [
            "ffmpeg": "/opt/homebrew/bin/ffmpeg",
            "pandoc": "/usr/local/bin/pandoc",
            "7zz": "/opt/homebrew/bin/7zz",
            "magick": "/opt/homebrew/bin/magick"
        ]

        // About
        store.settings.appcastURL = "https://example.com/appcast.xml"
        store.settings.autoCheckUpdates = false

        let expected = store.settings
        let reloaded = SettingsStore(userDefaults: userDefaults)

        // General
        XCTAssertEqual(reloaded.settings.launchAtLogin, expected.launchAtLogin)
        XCTAssertEqual(reloaded.settings.displayPreference, expected.displayPreference)
        XCTAssertEqual(reloaded.settings.hoverDelayMs, expected.hoverDelayMs)
        XCTAssertEqual(reloaded.settings.fullscreenBehavior, expected.fullscreenBehavior)
        XCTAssertEqual(reloaded.settings.globalHotkey, expected.globalHotkey)
        XCTAssertEqual(reloaded.settings.mascotAppearance, expected.mascotAppearance)

        // Agents
        XCTAssertEqual(reloaded.settings.hookServerPort, expected.hookServerPort)
        XCTAssertEqual(reloaded.settings.hookBearerToken, expected.hookBearerToken)
        XCTAssertEqual(reloaded.settings.enabledAgents, expected.enabledAgents)

        // Media
        XCTAssertEqual(reloaded.settings.mediaPriority, expected.mediaPriority)
        XCTAssertEqual(reloaded.settings.autoHideMediaWhenPaused, expected.autoHideMediaWhenPaused)

        // Discord
        XCTAssertEqual(reloaded.settings.discordNotificationLevel, expected.discordNotificationLevel)
        XCTAssertEqual(reloaded.settings.discordIdleSuspendMinutes, expected.discordIdleSuspendMinutes)
        XCTAssertEqual(reloaded.settings.discordWebZoom, expected.discordWebZoom, accuracy: 0.0001)
        XCTAssertEqual(reloaded.settings.discordRouteVoiceToDesktop, expected.discordRouteVoiceToDesktop)
        XCTAssertEqual(reloaded.settings.discordClientId, expected.discordClientId)
        XCTAssertEqual(reloaded.settings.discordClientSecret, expected.discordClientSecret)
        XCTAssertEqual(reloaded.settings.discordRedirectURI, expected.discordRedirectURI)

        // Converter
        XCTAssertEqual(reloaded.settings.converterOutputLocation, expected.converterOutputLocation)
        XCTAssertEqual(reloaded.settings.defaultQualityPreset, expected.defaultQualityPreset)
        XCTAssertEqual(reloaded.settings.customBinaryPaths, expected.customBinaryPaths)

        // About
        XCTAssertEqual(reloaded.settings.appcastURL, expected.appcastURL)
        XCTAssertEqual(reloaded.settings.autoCheckUpdates, expected.autoCheckUpdates)
        XCTAssertEqual(reloaded.settings, expected)
    }

    func testSettingsBackwardCompatibleDecodingMissingDiscordRPCFields() throws {
        let legacyJSON = """
        {
          "launchAtLogin": true,
          "hoverDelayMs": 320,
          "discordNotificationLevel": "all",
          "discordIdleSuspendMinutes": 15
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)

        XCTAssertTrue(decoded.launchAtLogin)
        XCTAssertEqual(decoded.hoverDelayMs, 320)
        XCTAssertEqual(decoded.discordNotificationLevel, .all)
        XCTAssertEqual(decoded.discordIdleSuspendMinutes, 15)
        XCTAssertEqual(decoded.discordWebZoom, 0.75, accuracy: 0.0001)
        XCTAssertTrue(decoded.discordRouteVoiceToDesktop)
        XCTAssertEqual(decoded.discordClientId, "")
        XCTAssertEqual(decoded.discordClientSecret, "")
        XCTAssertEqual(decoded.discordRedirectURI, "http://127.0.0.1")
        XCTAssertEqual(decoded.discordAccessToken, "")
        XCTAssertEqual(decoded.discordRefreshToken, "")
        XCTAssertTrue(decoded.showIdleMascot)
        XCTAssertEqual(decoded.mascotAppearance, MascotAppearance.default)
    }

    func testShowIdleMascotDefaultPersistenceAndLegacyDecode() async throws {
        let suite = try XCTUnwrap(suiteName)
        try await Self.verifyShowIdleMascotPersistence(suiteName: suite)
    }

    @MainActor
    private static func verifyShowIdleMascotPersistence(suiteName: String) throws {
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = SettingsStore(userDefaults: userDefaults)
        XCTAssertTrue(store.settings.showIdleMascot)

        store.settings.showIdleMascot = false
        store.flush()

        let reloaded = SettingsStore(userDefaults: userDefaults)
        XCTAssertFalse(reloaded.settings.showIdleMascot)

        let legacyJSON = #"{"hoverDelayMs": 200}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.showIdleMascot)
        XCTAssertEqual(decoded.mascotAppearance, MascotAppearance.default)
    }

    func testResetToDefaultsAndIsAgentEnabled() async throws {
        let suite = try XCTUnwrap(suiteName)
        try await Self.verifyResetToDefaultsAndIsAgentEnabled(suiteName: suite)
    }

    @MainActor
    private static func verifyResetToDefaultsAndIsAgentEnabled(suiteName: String) throws {
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = SettingsStore(userDefaults: userDefaults)

        store.settings.enabledAgents[.codex] = false
        store.settings.enabledAgents[.hermes] = false
        store.settings.hookServerPort = 9001
        store.settings.autoHideMediaWhenPaused = false
        store.settings.defaultQualityPreset = .lossless

        XCTAssertTrue(store.isAgentEnabled(.claudeCode))
        XCTAssertFalse(store.isAgentEnabled(.codex))
        XCTAssertTrue(store.isAgentEnabled(.antigravity))
        XCTAssertTrue(store.isAgentEnabled(.opencode))
        XCTAssertFalse(store.isAgentEnabled(.hermes))

        store.resetToDefaults()

        XCTAssertEqual(store.settings, AppSettings.default)
        for agent in AgentKind.allCases {
            XCTAssertTrue(store.isAgentEnabled(agent), "Expected \(agent.rawValue) to be enabled after reset")
        }
    }

    func testHookInstallerConfigSnippetsInterpolatePortAndToken() async {
        await MainActor.run {
            let customPort = 9876
            let customToken = "secret-tok"

            for agent in AgentKind.allCases {
                let snippet = HookInstallerService.configSnippet(
                    for: agent,
                    port: customPort,
                    bearerToken: customToken
                )
                XCTAssertTrue(
                    snippet.contains(String(customPort)),
                    "Expected snippet for \(agent.rawValue) to contain port \(customPort)"
                )
                XCTAssertTrue(
                    snippet.contains(customToken),
                    "Expected snippet for \(agent.rawValue) to contain token '\(customToken)'"
                )
            }
        }
    }

    func testResourcesHookScriptsExistAndParse() throws {
        // Resolve <repo>/Resources/Hooks relative to this test file path.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TibaTibaNotchTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let hooksDir = repoRoot
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("Hooks", isDirectory: true)

        guard FileManager.default.fileExists(atPath: hooksDir.path) else {
            throw XCTSkip("Resources/Hooks directory not reachable from test sandbox at \(hooksDir.path)")
        }

        let shellScripts = [
            "ttn-hook.sh",
            "codex-hook.sh",
            "antigravity-hook.sh",
            "opencode-hook.sh",
            "hermes-hook.sh"
        ]

        for name in shellScripts {
            let scriptURL = hooksDir.appendingPathComponent(name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: scriptURL.path), "Missing hook script: \(name)")

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-n", scriptURL.path]
            let stderrPipe = Pipe()
            process.standardError = stderrPipe
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()

            let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(process.terminationStatus, 0, "bash -n failed for \(name): \(stderr)")
        }

        let claudeJSONURL = hooksDir.appendingPathComponent("claude-code-hook.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: claudeJSONURL.path), "Missing claude-code-hook.json")
        let jsonData = try Data(contentsOf: claudeJSONURL)
        let parsed = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        XCTAssertNotNil(parsed?["hooks"] as? [String: Any], "Expected top-level 'hooks' object in claude-code-hook.json")
    }

    func testSettingsStoreDebounceAndFlush() async throws {
        let suite = try XCTUnwrap(suiteName)
        try await Self.verifySettingsStoreDebounceAndFlush(suiteName: suite)
    }

    @MainActor
    private static func verifySettingsStoreDebounceAndFlush(suiteName: String) throws {
        final class RecordingDefaults: UserDefaults {
            private let targetKey: String
            var setCallCount = 0

            init?(suiteName suitename: String?, targetKey: String) {
                self.targetKey = targetKey
                super.init(suiteName: suitename)
            }

            override func set(_ value: Any?, forKey defaultName: String) {
                if defaultName == targetKey {
                    setCallCount += 1
                }
                super.set(value, forKey: defaultName)
            }
        }

        let recording = try XCTUnwrap(RecordingDefaults(suiteName: suiteName, targetKey: SettingsStore.storageKey))
        let store = SettingsStore(userDefaults: recording, debounceInterval: 1.0)

        // Assigning the identical value must skip persisting.
        let currentDelay = store.settings.hoverDelayMs
        store.settings.hoverDelayMs = currentDelay
        store.flush()
        XCTAssertEqual(recording.setCallCount, 0)

        // Rapid edits are debounced and not written immediately until flush().
        store.settings.hoverDelayMs = 240
        store.settings.hoverDelayMs = 360
        XCTAssertEqual(recording.setCallCount, 0)

        store.flush()
        XCTAssertEqual(recording.setCallCount, 1)

        // Flushing again when clean must be a no-op.
        store.flush()
        XCTAssertEqual(recording.setCallCount, 1)

        let reloaded = SettingsStore(userDefaults: recording, debounceInterval: 0)
        XCTAssertEqual(reloaded.settings.hoverDelayMs, 360)
    }

    func testAgentKindOfficialLogoAssetsExist() {
        let assetNames = AgentKind.allCases.map(\.assetIconName)
        XCTAssertEqual(Set(assetNames).count, AgentKind.allCases.count, "Each agent must have a unique logo asset name")

        for agent in AgentKind.allCases {
            XCTAssertFalse(agent.assetIconName.isEmpty)
            XCTAssertNotNil(
                NSImage(named: agent.assetIconName),
                "Missing official SVG asset '\(agent.assetIconName)' for agent \(agent.rawValue)"
            )
        }
    }

    func testMascotAppearancePresetsHexNormalizationAndColorRoundTrip() {
        XCTAssertEqual(MascotAppearance.normalizedHex("#a1b2c3", fallback: "#000000"), "#A1B2C3")
        XCTAssertEqual(MascotAppearance.normalizedHex("a1b2c3", fallback: "#000000"), "#A1B2C3")
        XCTAssertEqual(MascotAppearance.normalizedHex("#0af", fallback: "#000000"), "#00AAFF")
        XCTAssertEqual(MascotAppearance.normalizedHex("invalid", fallback: "#123456"), "#123456")
        XCTAssertEqual(MascotAppearance.normalizedHex("#12345", fallback: "#123456"), "#123456")

        XCTAssertTrue(MascotAppearance.isValidHex("#0af"))
        XCTAssertTrue(MascotAppearance.isValidHex("0A84FF"))
        XCTAssertFalse(MascotAppearance.isValidHex("GGGGGG"))

        XCTAssertEqual(Color(hex: "#0A84FF").toHexString(), "#0A84FF")
        XCTAssertEqual(Color(hex: "#FFB81C").toHexString(), "#FFB81C")

        XCTAssertEqual(MascotColorPreset.allCases.count, 10)
        XCTAssertEqual(MascotColorPreset.tibaClassic.appearance, .default)
        XCTAssertEqual(MascotColorPreset.matching(.default), .tibaClassic)
        XCTAssertNotEqual(
            MascotColorPreset.cyberNeon.appearance.leftEyeHex,
            MascotColorPreset.cyberNeon.appearance.rightEyeHex
        )

        var custom = MascotAppearance.default
        custom.useMediaAccentWhenPlaying = false
        let applied = custom.applyingColors(from: MascotColorPreset.sakuraNight.appearance)
        XCTAssertFalse(applied.useMediaAccentWhenPlaying)
        XCTAssertTrue(applied.matchesColors(of: MascotColorPreset.sakuraNight.appearance))
        XCTAssertEqual(MascotColorPreset.matching(applied), .sakuraNight)

        let randomized = MascotAppearance.randomized(preservingMediaSync: false)
        XCTAssertFalse(randomized.useMediaAccentWhenPlaying)
        for hex in [
            randomized.bodyTopHex,
            randomized.bodyBottomHex,
            randomized.rimHex,
            randomized.glowHex,
            randomized.leftEyeHex,
            randomized.rightEyeHex,
            randomized.winkEyeHex,
            randomized.mouthHex,
            randomized.sparkHex,
            randomized.dizzyAccentHex,
            randomized.pendingBadgeHex
        ] {
            XCTAssertEqual(hex.count, 7, "Expected #RRGGBB format, got \(hex)")
            XCTAssertTrue(hex.hasPrefix("#"))
            XCTAssertTrue(MascotAppearance.isValidHex(hex))
        }
    }

    func testAppBundleIncludesCompiledAppIcon() throws {
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
            "Tiba Tiba Notch"
        )
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
            "Tiba Tiba Notch"
        )
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String,
            "Tiba Tiba Notch"
        )
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String,
            "com.tibatibangoding.tibatibanotch"
        )
        XCTAssertEqual(
            Bundle.main.bundleURL.lastPathComponent,
            "Tiba Tiba Notch.app"
        )
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
            "AppIcon"
        )
        let icnsURL = try XCTUnwrap(Bundle.main.url(forResource: "AppIcon", withExtension: "icns"))
        let iconImage = try XCTUnwrap(NSImage(contentsOf: icnsURL))
        XCTAssertGreaterThan(iconImage.size.width, 0)
        XCTAssertGreaterThan(iconImage.size.height, 0)
    }

    @MainActor
    func testMenuBarTemplateIcon() {
        let menuIcon = AppDelegate.makeMenuBarIconImage()
        XCTAssertTrue(menuIcon.isTemplate)
        XCTAssertEqual(menuIcon.size.width, 24, accuracy: 0.001)
        XCTAssertEqual(menuIcon.size.height, 18, accuracy: 0.001)

        let defaultEquiv = AppDelegate.menuKeyEquivalent(for: .defaultShortcut)
        XCTAssertEqual(defaultEquiv.keyEquivalent, "n")
        XCTAssertEqual(defaultEquiv.modifierMask, [.option, .shift])

        let spaceEquiv = AppDelegate.menuKeyEquivalent(
            for: HotkeyShortcut(
                keyCode: UInt32(kVK_Space),
                modifiers: UInt32(controlKey | optionKey),
                displayString: "⌃⌥Space"
            )
        )
        XCTAssertEqual(spaceEquiv.keyEquivalent, " ")
        XCTAssertEqual(spaceEquiv.modifierMask, [.control, .option])

        let cmdShiftJ = AppDelegate.menuKeyEquivalent(
            for: HotkeyShortcut(
                keyCode: UInt32(kVK_ANSI_J),
                modifiers: UInt32(cmdKey | shiftKey),
                displayString: "⌘⇧J"
            )
        )
        XCTAssertEqual(cmdShiftJ.keyEquivalent, "j")
        XCTAssertEqual(cmdShiftJ.modifierMask, [.command, .shift])
    }

    @MainActor
    func testHotkeyShortcutValidationFormattingAndRecorderPause() throws {
        // Valid shortcuts
        let optCmdK = try XCTUnwrap(
            HotkeyShortcut.make(
                keyCode: UInt32(kVK_ANSI_K),
                carbonModifiers: UInt32(optionKey | cmdKey)
            )
        )
        XCTAssertEqual(optCmdK.displayString, "⌥⌘K")
        XCTAssertEqual(optCmdK.keyCode, UInt32(kVK_ANSI_K))
        XCTAssertEqual(optCmdK.modifiers, UInt32(optionKey | cmdKey))
        XCTAssertNil(
            HotkeyShortcut.validate(
                keyCode: UInt32(kVK_ANSI_K),
                carbonModifiers: UInt32(optionKey | cmdKey)
            )
        )

        let f6Shortcut = try XCTUnwrap(
            HotkeyShortcut.make(
                keyCode: UInt32(kVK_F6),
                carbonModifiers: 0
            )
        )
        XCTAssertEqual(f6Shortcut.displayString, "F6")
        XCTAssertEqual(f6Shortcut.modifiers, 0)

        // Rejected shortcuts
        XCTAssertNil(HotkeyShortcut.make(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: 0))
        XCTAssertNotNil(HotkeyShortcut.validate(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: 0))

        XCTAssertNil(HotkeyShortcut.make(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(shiftKey)))
        XCTAssertNotNil(HotkeyShortcut.validate(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(shiftKey)))

        XCTAssertNil(HotkeyShortcut.make(keyCode: UInt32(kVK_ANSI_Q), carbonModifiers: UInt32(cmdKey)))
        let reservedMsg = try XCTUnwrap(
            HotkeyShortcut.validate(keyCode: UInt32(kVK_ANSI_Q), carbonModifiers: UInt32(cmdKey))
        )
        XCTAssertTrue(
            reservedMsg.localizedCaseInsensitiveContains("reserved"),
            "Expected reserved message, got: \(reservedMsg)"
        )

        XCTAssertNil(HotkeyShortcut.make(keyCode: UInt32(kVK_Command), carbonModifiers: UInt32(cmdKey)))
        XCTAssertNotNil(HotkeyShortcut.validate(keyCode: UInt32(kVK_Command), carbonModifiers: UInt32(cmdKey)))

        // Menu bar key equivalents for function and navigation keys
        let f6Equiv = AppDelegate.menuKeyEquivalent(for: f6Shortcut)
        let expectedF6 = try XCTUnwrap(UnicodeScalar(NSF6FunctionKey)).description
        XCTAssertEqual(f6Equiv.keyEquivalent, expectedF6)
        XCTAssertEqual(f6Equiv.modifierMask, [])

        let upShortcut = try XCTUnwrap(
            HotkeyShortcut.make(
                keyCode: UInt32(kVK_UpArrow),
                carbonModifiers: UInt32(controlKey | optionKey)
            )
        )
        let upEquiv = AppDelegate.menuKeyEquivalent(for: upShortcut)
        let expectedUp = try XCTUnwrap(UnicodeScalar(NSUpArrowFunctionKey)).description
        XCTAssertEqual(upEquiv.keyEquivalent, expectedUp)
        XCTAssertEqual(upEquiv.modifierMask, [.control, .option])

        // GlobalHotkeyManager pause/resume lifecycle
        let manager = GlobalHotkeyManager()
        defer { manager.unregister() }

        manager.register(shortcut: optCmdK)
        let registeredBeforePause = manager.registeredShortcut
        XCTAssertEqual(registeredBeforePause, optCmdK)

        manager.pauseForRecording()
        XCTAssertTrue(manager.isRecordingPaused)
        XCTAssertNil(manager.registeredShortcut)

        // Calling register while paused defers registration until resume.
        manager.register(shortcut: f6Shortcut)
        XCTAssertTrue(manager.isRecordingPaused)
        XCTAssertNil(manager.registeredShortcut)

        manager.resumeAfterRecording()
        XCTAssertFalse(manager.isRecordingPaused)
        XCTAssertEqual(manager.registeredShortcut, f6Shortcut)
    }
}
