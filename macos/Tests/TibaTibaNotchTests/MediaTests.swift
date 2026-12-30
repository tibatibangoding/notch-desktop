import AppKit
import Foundation
import XCTest
@testable import TibaTibaNotch

final class MediaTests: XCTestCase {
    // MARK: - MediaControllerManager & YouTubeMusicProvider

    func testMediaControllerPriorityAndManualSelection() async throws {
        try await Self.verifyMediaControllerPriorityAndManualSelection()
    }

    @MainActor
    private static func verifyMediaControllerPriorityAndManualSelection() async throws {
        let suiteName = "test.tibatibanotch.media.priority.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState()
        let settingsStore = SettingsStore(userDefaults: defaults)
        settingsStore.settings.mediaPriority = [.appleMusic, .spotify, .youtubeMusic]

        let mockApple = MockMediaProvider(source: .appleMusic)
        let mockSpotify = MockMediaProvider(source: .spotify)
        let mockYT = MockMediaProvider(source: .youtubeMusic)

        mockApple.currentTrack = MediaTrack(title: "AM Paused", artist: "A", isPlaying: false, source: .appleMusic)
        mockSpotify.currentTrack = MediaTrack(title: "SP Playing", artist: "B", isPlaying: true, source: .spotify)
        mockYT.currentTrack = MediaTrack(title: "YT Paused", artist: "C", isPlaying: false, source: .youtubeMusic)

        let manager = MediaControllerManager(
            appState: appState,
            settingsStore: settingsStore,
            customProviders: [
                .appleMusic: mockApple,
                .spotify: mockSpotify,
                .youtubeMusic: mockYT
            ]
        )

        await manager.refreshAll()
        // Playing lower-priority source beats paused higher-priority source.
        XCTAssertEqual(manager.activeSource, .spotify)
        XCTAssertEqual(manager.activeTrack?.title, "SP Playing")

        // When both are playing, higher priority in settings wins.
        mockApple.currentTrack = MediaTrack(title: "AM Playing", artist: "A", isPlaying: true, source: .appleMusic)
        await manager.refreshAll()
        XCTAssertEqual(manager.activeSource, .appleMusic)
        XCTAssertEqual(manager.activeTrack?.title, "AM Playing")

        // Reordering priority changes automatic winner.
        settingsStore.settings.mediaPriority = [.spotify, .appleMusic, .youtubeMusic]
        manager.recomputeActiveSource()
        XCTAssertEqual(manager.activeSource, .spotify)

        // Manual selection overrides automatic priority.
        manager.selectSource(.youtubeMusic)
        XCTAssertEqual(manager.activeSource, .youtubeMusic)
        XCTAssertEqual(manager.activeTrack?.title, "YT Paused")

        manager.stop()
    }

    func testMediaControllerAutoHideWhenPaused() async throws {
        try await Self.verifyMediaControllerAutoHideWhenPaused()
    }

    @MainActor
    private static func verifyMediaControllerAutoHideWhenPaused() async throws {
        let suiteName = "test.tibatibanotch.media.autohide.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState()
        let settingsStore = SettingsStore(userDefaults: defaults)
        settingsStore.settings.autoHideMediaWhenPaused = true

        let mockApple = MockMediaProvider(source: .appleMusic)
        mockApple.currentTrack = MediaTrack(title: "Paused Song", artist: "Artist", isPlaying: false, source: .appleMusic)

        let manager = MediaControllerManager(
            appState: appState,
            settingsStore: settingsStore,
            customProviders: [
                .appleMusic: mockApple,
                .spotify: MockMediaProvider(source: .spotify),
                .youtubeMusic: MockMediaProvider(source: .youtubeMusic)
            ]
        )

        await manager.refreshAll()
        XCTAssertFalse(appState.isMediaPlaying, "Paused track should hide media indicator when autoHideMediaWhenPaused is true")

        settingsStore.settings.autoHideMediaWhenPaused = false
        manager.recomputeActiveSource()
        XCTAssertTrue(appState.isMediaPlaying, "Loaded paused track should keep isMediaPlaying true when autoHideMediaWhenPaused is false")

        manager.stop()
    }

    func testYouTubeMusicBridgePayloadAndFIFOCommandDrain() async {
        await Self.verifyYouTubeMusicBridgePayloadAndFIFOCommandDrain()
    }

    @MainActor
    private static func verifyYouTubeMusicBridgePayloadAndFIFOCommandDrain() async {
        let provider = YouTubeMusicProvider()
        XCTAssertFalse(provider.isBridgeConnected)

        let payload = YTMusicBridgePayload(
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            artworkURL: nil,
            duration: 243.0,
            position: 12.5,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=123",
            timestamp: 1_700_000_000
        )

        let initialDrained = provider.ingestBridgePayload(payload)
        XCTAssertTrue(initialDrained.isEmpty)
        XCTAssertTrue(provider.isBridgeConnected)
        XCTAssertTrue(provider.isAvailable)
        XCTAssertEqual(provider.currentTrack?.title, "Midnight City")
        XCTAssertEqual(provider.currentTrack?.artist, "M83")
        XCTAssertEqual(provider.currentTrack?.album, "Hurry Up, We're Dreaming")
        XCTAssertEqual(provider.currentTrack?.duration ?? 0, 243.0, accuracy: 0.001)
        XCTAssertEqual(provider.currentTrack?.position ?? 0, 12.5, accuracy: 0.001)
        XCTAssertEqual(provider.currentTrack?.isPlaying, true)
        XCTAssertEqual(provider.currentTrack?.source, .youtubeMusic)

        await provider.send(.playPause)
        await provider.send(.next)
        await provider.send(.seek(42.5))

        let drained = provider.ingestBridgePayload(payload)
        XCTAssertEqual(drained, ["play_pause", "next", "seek:42.50"])

        let secondDrain = provider.ingestBridgePayload(payload)
        XCTAssertTrue(secondDrain.isEmpty)

        provider.stopObserving()
    }

    func testYouTubeMusicWaitForBridgeCommandsWakesImmediately() async {
        await Self.verifyYouTubeMusicWaitForBridgeCommandsWakesImmediately()
    }

    @MainActor
    private static func verifyYouTubeMusicWaitForBridgeCommandsWakesImmediately() async {
        let provider = YouTubeMusicProvider()
        let payload = YTMusicBridgePayload(
            title: "Instant Track",
            artist: "Test Artist",
            album: "Test Album",
            artworkURL: nil,
            duration: 180.0,
            position: 5.0,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=456",
            timestamp: 1_700_000_000
        )

        _ = provider.ingestBridgePayload(payload)
        XCTAssertTrue(provider.isBridgeConnected)

        let startedAt = CFAbsoluteTimeGetCurrent()
        let waiterTask = Task {
            await provider.waitForBridgeCommands(timeoutSeconds: 5.0)
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        await provider.send(.playPause)

        let commands = await waiterTask.value
        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt

        XCTAssertEqual(commands, ["play_pause"])
        XCTAssertLessThan(elapsed, 0.5, "Expected long-poll waiter to wake immediately, took \(elapsed)s")

        provider.stopObserving()
    }

    func testYouTubeMusicBrowserClassification() {
        // Chromium family
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.google.Chrome", appName: "Google Chrome"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.google.Chrome.canary", appName: "Google Chrome Canary"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "company.thebrowser.Browser", appName: "Arc"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.brave.Browser", appName: "Brave Browser"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.microsoft.edgemac", appName: "Microsoft Edge"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.vivaldi.Vivaldi", appName: "Vivaldi"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.operasoftware.Opera", appName: "Opera"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.operasoftware.OperaGX", appName: "Opera GX"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "company.thebrowser.dia", appName: "Dia"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.customdia", appName: "Dia"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "ai.perplexity.comet", appName: "Comet"), .chromium)

        // Safari / WebKit scripting family
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.apple.Safari", appName: "Safari"), .safari)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.apple.SafariTechnologyPreview", appName: "Safari Technology Preview"), .safari)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.kagi.kagimacOS", appName: "Orion"), .safari)

        // Non-AppleScript-JS browsers
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "org.mozilla.firefox", appName: "Firefox"), .other)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "app.zen-browser.zen", appName: "Zen Browser"), .other)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "io.gitlab.librewolf-community.librewolf", appName: "LibreWolf"), .other)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "one.ablaze.floorp", appName: "Floorp"), .other)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.duckduckgo.macos.browser", appName: "DuckDuckGo"), .other)

        // Unknown browser fallback via .sdef content
        let chromiumSdef = #"<command name="execute" code="CrSuExJa"><parameter name="javascript" code="JvSc" type="text"/></command>"#
        let safariSdef = #"<command name="do JavaScript" code="sfriDoJS"><direct-parameter type="text"/></command>"#
        let genericSdef = #"<command name="open location" code="GURLGURL"/>"#

        XCTAssertEqual(
            YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.chromiumfork", appName: "CustomChrome", sdefContent: chromiumSdef),
            .chromium
        )
        XCTAssertEqual(
            YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.webkitfork", appName: "CustomWebKit", sdefContent: safariSdef),
            .safari
        )
        XCTAssertEqual(
            YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.otherbrowser", appName: "CustomOther", sdefContent: genericSdef),
            .other
        )
        XCTAssertEqual(
            YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.unknown", appName: "UnknownBrowser", sdefContent: nil),
            .other
        )
    }

    func testYouTubeMusicWindowAndTabTitleParsing() {
        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Blinding Lights - YouTube Music"),
            "Blinding Lights"
        )
        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Song Title – YouTube Music - Google Chrome"),
            "Song Title"
        )
        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Track Name — YouTube Music — Mozilla Firefox"),
            "Track Name"
        )
        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle("YouTube Music"))
        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle(""))
        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle("YouTube Music - Zen Browser"))
        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle("Regular Webpage - Google Chrome"))
    }

    func testChromeWindowTitleParsingAndAudioPlayingHint() {
        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Shape of My Heart - YouTube Music - Google Chrome"),
            "Shape of My Heart"
        )
        XCTAssertFalse(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("Shape of My Heart - YouTube Music - Google Chrome")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Shape of My Heart - YouTube Music - Audio playing - Google Chrome - Naufal"),
            "Shape of My Heart"
        )
        XCTAssertTrue(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("Shape of My Heart - YouTube Music - Audio playing - Google Chrome - Naufal")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("▶ Shape of My Heart - YouTube Music"),
            "Shape of My Heart"
        )
        XCTAssertTrue(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("▶ Shape of My Heart - YouTube Music")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("(2) Shape of My Heart - YouTube Music"),
            "Shape of My Heart"
        )
        XCTAssertFalse(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("(2) Shape of My Heart - YouTube Music")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("🔊 Shape of My Heart - YouTube Music"),
            "Shape of My Heart"
        )
        XCTAssertTrue(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("🔊 Shape of My Heart - YouTube Music")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("❚❚ Shape of My Heart - YouTube Music"),
            "Shape of My Heart"
        )
        XCTAssertFalse(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("❚❚ Shape of My Heart - YouTube Music")
        )

        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle("YouTube Music - Google Chrome"))
        XCTAssertFalse(YouTubeMusicProvider.detectTitleAudioPlayingHint("YouTube Music - Google Chrome"))
    }

    func testAppleScriptAutomationDeniedErrorDetection() {
        XCTAssertTrue(
            AppleScriptRunner.isAutomationDeniedError(stderr: "execution error: Google Chrome got an error: Not authorized to send Apple events to Google Chrome. (-1743)")
        )
        XCTAssertTrue(
            AppleScriptRunner.isAutomationDeniedError(stderr: "osascript error (-1743)")
        )
        XCTAssertTrue(
            AppleScriptRunner.isAutomationDeniedError(stderr: "Not authorized to send Apple events to Google Chrome.")
        )
        XCTAssertFalse(
            AppleScriptRunner.isAutomationDeniedError(stderr: "Executing JavaScript through AppleScript is turned off.")
        )
        XCTAssertFalse(AppleScriptRunner.isAutomationDeniedError(stderr: ""))
        XCTAssertFalse(AppleScriptRunner.isAutomationDeniedError(stderr: nil))
    }

    func testAppleScriptRunnerSupportsUserInitiatedQoS() async {
        let result = await AppleScriptRunner.runDetailed(
            "return \"ok\"",
            timeoutSeconds: 2.0,
            qualityOfService: .userInitiated
        )
        XCTAssertEqual(result.output, "ok")
        XCTAssertEqual(result.exitStatus, 0)
        XCTAssertFalse(result.timedOut)
    }

    func testYouTubeMusicJavascriptCommandWithStateProbeForAllCommands() {
        let probeCommands: [MediaCommand] = [.playPause, .play, .pause, .seek(42.5)]
        for command in probeCommands {
            let js = YouTubeMusicProvider.javascriptCommandWithStateProbe(for: command)
            XCTAssertFalse(js.isEmpty, "Expected non-empty JS for \(command)")
            XCTAssertTrue(js.hasPrefix("(function(){"), "Expected IIFE prefix for \(command)")
            XCTAssertTrue(js.hasSuffix("})()"), "Expected IIFE suffix for \(command)")
            XCTAssertTrue(js.contains("navigator.mediaSession"), "Expected state probe in JS for \(command)")
            XCTAssertTrue(js.contains(#"const sep='\x1f'"#), "Expected unit separator in JS for \(command)")
            XCTAssertTrue(js.contains("playing?'playing':'paused'"), "Expected playback state in JS for \(command)")
            if case .seek = command {
                XCTAssertTrue(js.contains("42.50"), "Expected POSIX dot decimal 42.50 in seek JS, got: \(js)")
            }
        }

        let navCommands: [MediaCommand] = [.next, .previous]
        for command in navCommands {
            let js = YouTubeMusicProvider.javascriptCommandWithStateProbe(for: command)
            XCTAssertFalse(js.isEmpty, "Expected non-empty JS for \(command)")
            XCTAssertTrue(js.hasPrefix("(function(){"), "Expected IIFE prefix for \(command)")
            XCTAssertTrue(js.hasSuffix("})();"), "Expected plain command IIFE suffix for \(command)")
            XCTAssertFalse(js.contains("navigator.mediaSession"), "Did not expect inline state probe for \(command)")
        }

        XCTAssertTrue(YouTubeMusicProvider.javascriptCommandWithStateProbe(for: .next).contains(".next-button"))
        XCTAssertTrue(YouTubeMusicProvider.javascriptCommandWithStateProbe(for: .previous).contains(".previous-button"))
    }

    func testYouTubeMusicStickyFrontmostTitleRetainedAcrossFocusChange() async {
        await Self.verifyYouTubeMusicStickyFrontmostTitleRetainedAcrossFocusChange()
    }

    @MainActor
    private static func verifyYouTubeMusicStickyFrontmostTitleRetainedAcrossFocusChange() async {
        let provider = YouTubeMusicProvider()

        let zenPaused = YTMusicBridgePayload(
            title: "Zen Paused Track",
            artist: "Zen Artist",
            album: "Zen Album",
            artworkURL: nil,
            duration: 210,
            position: 45,
            isPlaying: false,
            tabURL: "https://music.youtube.com/watch?v=zen1",
            timestamp: 1_700_000_000
        )
        _ = provider.ingestBridgePayload(zenPaused)
        XCTAssertEqual(provider.currentTrack?.title, "Zen Paused Track")

        let chromeTitleOnly = MediaTrack(
            title: "Shape of My Heart",
            artist: "",
            album: "",
            artworkData: nil,
            artworkURL: nil,
            duration: 0,
            position: 0,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: Date()
        )

        // Chrome is frontmost -> title-only Chrome track beats paused Zen bridge track.
        provider.applyProbedTrackForTesting(chromeTitleOnly, isFromFrontmostBrowser: true, browserName: "Google Chrome")
        XCTAssertEqual(provider.currentTrack?.title, "Shape of My Heart")
        XCTAssertEqual(provider.activeBrowserName, "Google Chrome")

        // User switches away from Chrome while Zen remains paused -> sticky frontmost retains Chrome track.
        provider.applyProbedTrackForTesting(chromeTitleOnly, isFromFrontmostBrowser: false, browserName: "Google Chrome")
        XCTAssertEqual(provider.currentTrack?.title, "Shape of My Heart")
        XCTAssertEqual(provider.activeBrowserName, "Google Chrome")

        // Zen starts playing -> immediately yields back to Zen and clears sticky Chrome key.
        let zenPlaying = YTMusicBridgePayload(
            title: "Zen Playing Track",
            artist: "Zen Artist",
            album: "Zen Album",
            artworkURL: nil,
            duration: 210,
            position: 46,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=zen1",
            timestamp: 1_700_000_001
        )
        _ = provider.ingestBridgePayload(zenPlaying)
        XCTAssertEqual(provider.currentTrack?.title, "Zen Playing Track")
        XCTAssertEqual(provider.currentTrack?.isPlaying, true)

        // Zen pauses again while Chrome is still NOT frontmost -> stays on Zen's rich paused track.
        _ = provider.ingestBridgePayload(zenPaused)
        XCTAssertEqual(provider.currentTrack?.title, "Zen Paused Track")
        XCTAssertEqual(provider.currentTrack?.isPlaying, false)

        // Chrome becomes frontmost again -> Chrome title-only wins again.
        provider.applyProbedTrackForTesting(chromeTitleOnly, isFromFrontmostBrowser: true, browserName: "Google Chrome")
        XCTAssertEqual(provider.currentTrack?.title, "Shape of My Heart")

        // Clearing probed track clears sticky key so a subsequent non-frontmost probe does not win.
        provider.applyProbedTrackForTesting(nil, isFromFrontmostBrowser: false, browserName: nil)
        XCTAssertEqual(provider.currentTrack?.title, "Zen Paused Track")
        provider.applyProbedTrackForTesting(chromeTitleOnly, isFromFrontmostBrowser: false, browserName: "Google Chrome")
        XCTAssertEqual(provider.currentTrack?.title, "Zen Paused Track")

        provider.stopObserving()
    }

    func testOfficialMediaSourceVectorAssetsLoadFromAppBundle() {
        for source in MediaSource.allCases {
            let image = NSImage(named: source.assetIconName)
            XCTAssertNotNil(image, "Expected asset '\(source.assetIconName)' to load for \(source.rawValue)")
            XCTAssertGreaterThan(image?.size.width ?? 0, 0, "Expected non-zero width for \(source.assetIconName)")
            XCTAssertGreaterThan(image?.size.height ?? 0, 0, "Expected non-zero height for \(source.assetIconName)")
        }
    }

    func testYouTubeMusicSelectWinningTrackMultiBrowserArbitration() async {
        await Self.verifyYouTubeMusicSelectWinningTrackMultiBrowserArbitration()
    }

    @MainActor
    private static func verifyYouTubeMusicSelectWinningTrackMultiBrowserArbitration() async {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        let pausedBridgeOld = MediaTrack(
            title: "Zen Paused Old",
            artist: "Artist A",
            album: "Album A",
            duration: 200,
            position: 30,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate
        )
        let pausedBridgeNew = MediaTrack(
            title: "Zen Paused New",
            artist: "Artist B",
            album: "Album B",
            duration: 220,
            position: 45,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(5)
        )
        let playingBridge = MediaTrack(
            title: "Zen Playing",
            artist: "Artist C",
            album: "Album C",
            duration: 240,
            position: 60,
            isPlaying: true,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(2)
        )
        let playingProbe = MediaTrack(
            title: "Shape of My Heart",
            artist: "Sting",
            album: "Ten Summoner's Tales",
            duration: 279,
            position: 10,
            isPlaying: true,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(10)
        )
        let titleOnlyDifferent = MediaTrack(
            title: "Shape of My Heart",
            artist: "",
            album: "",
            duration: 0,
            position: 0,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(10)
        )
        let titleOnlySame = MediaTrack(
            title: "zen paused new",
            artist: "",
            album: "",
            duration: 0,
            position: 0,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(10)
        )

        // 1. Playing bridge beats paused bridge AND playing probe.
        let r1 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew, playingBridge],
            probedTrack: playingProbe,
            probedIsFromFrontmostBrowser: true
        )
        XCTAssertEqual(r1.track?.title, "Zen Playing")
        XCTAssertTrue(r1.fromBridge)

        // 2. Playing browser probe (Chrome) beats paused bridge (Zen) with fromBridge == false.
        let r2 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew],
            probedTrack: playingProbe,
            probedIsFromFrontmostBrowser: false
        )
        XCTAssertEqual(r2.track?.title, "Shape of My Heart")
        XCTAssertFalse(r2.fromBridge)

        // 3. Frontmost browser title-only probe with a different song title beats paused bridge.
        let r3 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew],
            probedTrack: titleOnlyDifferent,
            probedIsFromFrontmostBrowser: true
        )
        XCTAssertEqual(r3.track?.title, "Shape of My Heart")
        XCTAssertFalse(r3.fromBridge)

        // 4. Frontmost title-only probe matching a paused bridge track keeps rich paused bridge metadata.
        let r4 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew],
            probedTrack: titleOnlySame,
            probedIsFromFrontmostBrowser: true
        )
        XCTAssertEqual(r4.track?.title, "Zen Paused New")
        XCTAssertTrue(r4.fromBridge)

        // 5. Non-frontmost title-only probe does NOT overwrite rich paused bridge track.
        let r5 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew],
            probedTrack: titleOnlyDifferent,
            probedIsFromFrontmostBrowser: false
        )
        XCTAssertEqual(r5.track?.title, "Zen Paused New")
        XCTAssertTrue(r5.fromBridge)

        // 6. normalizedBridgeKey strips ephemeral playlist/index params while preserving video ID.
        let keyA = YouTubeMusicProvider.normalizedBridgeKey(
            for: YTMusicBridgePayload(
                title: "Song A",
                tabURL: "https://music.youtube.com/watch?v=abc123&list=RDAMVMabc123&index=2"
            )
        )
        let keyB = YouTubeMusicProvider.normalizedBridgeKey(
            for: YTMusicBridgePayload(
                title: "Song A",
                tabURL: "https://music.youtube.com/watch?v=abc123&start_radio=1"
            )
        )
        let keyC = YouTubeMusicProvider.normalizedBridgeKey(
            for: YTMusicBridgePayload(
                title: "Song B",
                tabURL: "https://music.youtube.com/watch?v=xyz789"
            )
        )
        XCTAssertEqual(keyA, "https://music.youtube.com/watch?v=abc123")
        XCTAssertEqual(keyA, keyB)
        XCTAssertNotEqual(keyA, keyC)

        // 7. Ingesting a paused bridge payload while another tab's bridge payload is playing
        //    does NOT overwrite the playing track, and empty title only removes that tab's key.
        let provider = YouTubeMusicProvider()
        let playingPayload = YTMusicBridgePayload(
            title: "Active Song",
            artist: "Live Artist",
            duration: 210,
            position: 20,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=play1"
        )
        let pausedPayload = YTMusicBridgePayload(
            title: "Background Paused",
            artist: "Other Artist",
            duration: 190,
            position: 80,
            isPlaying: false,
            tabURL: "https://music.youtube.com/watch?v=pause2"
        )
        _ = provider.ingestBridgePayload(playingPayload)
        _ = provider.ingestBridgePayload(pausedPayload)
        XCTAssertEqual(provider.currentTrack?.title, "Active Song")
        XCTAssertEqual(provider.currentTrack?.isPlaying, true)

        let clearedPausedPayload = YTMusicBridgePayload(
            title: "",
            tabURL: "https://music.youtube.com/watch?v=pause2"
        )
        _ = provider.ingestBridgePayload(clearedPausedPayload)
        XCTAssertTrue(provider.isBridgeConnected)
        XCTAssertEqual(provider.currentTrack?.title, "Active Song")

        let clearedPlayingPayload = YTMusicBridgePayload(
            title: "",
            tabURL: "https://music.youtube.com/watch?v=play1"
        )
        _ = provider.ingestBridgePayload(clearedPlayingPayload)
        XCTAssertFalse(provider.isBridgeConnected)
        XCTAssertNil(provider.currentTrack)

        provider.stopObserving()
    }

    func testExtractYouTubeVideoIDAndParseOEmbedMetadata() {
        XCTAssertEqual(
            YouTubeMusicProvider.extractYouTubeVideoID(
                from: "https://music.youtube.com/watch?v=BLhIcQMaaTI&list=RDAMVMBLhIcQMaaTI"
            ),
            "BLhIcQMaaTI"
        )
        XCTAssertEqual(
            YouTubeMusicProvider.extractYouTubeVideoID(
                from: "https://www.youtube.com/watch?list=PL1&v=dQw4w9WgXcQ"
            ),
            "dQw4w9WgXcQ"
        )
        XCTAssertNil(YouTubeMusicProvider.extractYouTubeVideoID(from: "https://music.youtube.com/"))
        XCTAssertNil(YouTubeMusicProvider.extractYouTubeVideoID(from: "https://example.com/watch?v=abc12345"))
        XCTAssertNil(YouTubeMusicProvider.extractYouTubeVideoID(from: "https://music.youtube.com/watch?v=abc"))
        XCTAssertNil(YouTubeMusicProvider.extractYouTubeVideoID(from: "https://music.youtube.com/watch?v=abc$12345"))

        let topicJSON = Data("""
        {"title":"Shape of My Heart","author_name":"Backstreet Boys - Topic","thumbnail_url":"https://i.ytimg.com/vi/BLhIcQMaaTI/hqdefault.jpg"}
        """.utf8)
        let topicMeta = YouTubeMusicProvider.parseOEmbedResponse(topicJSON)
        XCTAssertEqual(topicMeta?.title, "Shape of My Heart")
        XCTAssertEqual(topicMeta?.artist, "Backstreet Boys")
        XCTAssertEqual(
            topicMeta?.artworkURL,
            URL(string: "https://i.ytimg.com/vi/BLhIcQMaaTI/hqdefault.jpg")
        )

        let enDashTopicJSON = Data("""
        {"title":"I Want It That Way","author_name":"Backstreet Boys – Topic","thumbnail_url":"https://i.ytimg.com/vi/4fndeDfaWCg/hqdefault.jpg"}
        """.utf8)
        XCTAssertEqual(YouTubeMusicProvider.parseOEmbedResponse(enDashTopicJSON)?.artist, "Backstreet Boys")

        let emDashTopicJSON = Data("""
        {"title":"Larger Than Life","author_name":"Backstreet Boys — topic","thumbnail_url":""}
        """.utf8)
        let emDashMeta = YouTubeMusicProvider.parseOEmbedResponse(emDashTopicJSON)
        XCTAssertEqual(emDashMeta?.artist, "Backstreet Boys")
        XCTAssertNil(emDashMeta?.artworkURL)

        let normalArtistJSON = Data("""
        {"title":"Every Summertime","author_name":"NIKI","thumbnail_url":"ftp://invalid.example.com/thumb.jpg"}
        """.utf8)
        let normalMeta = YouTubeMusicProvider.parseOEmbedResponse(normalArtistJSON)
        XCTAssertEqual(normalMeta?.title, "Every Summertime")
        XCTAssertEqual(normalMeta?.artist, "NIKI")
        XCTAssertNil(normalMeta?.artworkURL)

        let emptyTitleJSON = Data("""
        {"title":"   ","author_name":"NIKI"}
        """.utf8)
        XCTAssertNil(YouTubeMusicProvider.parseOEmbedResponse(emptyTitleJSON))
    }

    func testSelectWinningTrackAllowsFrontmostOEmbedTrackOverPausedBridge() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let pausedZenBridge = MediaTrack(
            title: "Geleng Geleng",
            artist: "Zen Artist",
            album: "Zen Album",
            duration: 193,
            position: 24,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate
        )
        let chromeOEmbed = MediaTrack(
            title: "Shape of My Heart",
            artist: "Backstreet Boys",
            album: "",
            artworkData: nil,
            artworkURL: URL(string: "https://i.ytimg.com/vi/BLhIcQMaaTI/hqdefault.jpg"),
            duration: 0,
            position: 0,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(5)
        )

        let frontmostResult = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedZenBridge],
            probedTrack: chromeOEmbed,
            probedIsFromFrontmostBrowser: true
        )
        XCTAssertEqual(frontmostResult.track?.title, "Shape of My Heart")
        XCTAssertEqual(frontmostResult.track?.artist, "Backstreet Boys")
        XCTAssertFalse(frontmostResult.fromBridge)

        let backgroundResult = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedZenBridge],
            probedTrack: chromeOEmbed,
            probedIsFromFrontmostBrowser: false
        )
        XCTAssertEqual(backgroundResult.track?.title, "Geleng Geleng")
        XCTAssertTrue(backgroundResult.fromBridge)
    }

    func testAppleScriptRunnerReturnsPromptlyWhenAlreadyCancelled() async {
        let startedAt = CFAbsoluteTimeGetCurrent()
        let task = Task<AppleScriptExecutionResult, Never> {
            while !Task.isCancelled {
                await Task.yield()
            }
            return await AppleScriptRunner.runDetailed("delay 5", timeoutSeconds: 5.0)
        }
        task.cancel()
        let result = await task.value
        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt

        XCTAssertEqual(result.exitStatus, -1)
        XCTAssertFalse(result.timedOut)
        XCTAssertNil(result.output)
        XCTAssertLessThan(elapsed, 0.5, "Expected cancelled AppleScriptRunner call to return immediately, took \(elapsed)s")
    }

    func testMediaSourceNormalizedPriorityDeduplicatesAndCompletes() {
        XCTAssertEqual(
            MediaSource.normalizedPriority([.spotify, .spotify]),
            [.spotify, .appleMusic, .youtubeMusic]
        )
        XCTAssertEqual(
            MediaSource.normalizedPriority([]),
            [.appleMusic, .spotify, .youtubeMusic]
        )
        XCTAssertEqual(
            MediaSource.normalizedPriority([.youtubeMusic, .spotify, .appleMusic, .spotify]),
            [.youtubeMusic, .spotify, .appleMusic]
        )
    }

    func testMediaControllerAudioPlayingAndClearsStaleUserSelection() async throws {
        try await Self.verifyMediaControllerAudioPlayingAndClearsStaleUserSelection()
    }

    @MainActor
    private static func verifyMediaControllerAudioPlayingAndClearsStaleUserSelection() async throws {
        let suiteName = "test.tibatibanotch.media.wave3.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState()
        let settingsStore = SettingsStore(userDefaults: defaults)
        settingsStore.settings.autoHideMediaWhenPaused = false
        settingsStore.settings.mediaPriority = [.appleMusic, .spotify, .youtubeMusic]

        let mockApple = MockMediaProvider(source: .appleMusic)
        let mockSpotify = MockMediaProvider(source: .spotify)
        let mockYT = MockMediaProvider(source: .youtubeMusic)

        mockApple.currentTrack = MediaTrack(title: "Paused AM", artist: "A", isPlaying: false, source: .appleMusic)
        mockSpotify.currentTrack = MediaTrack(title: "Paused SP", artist: "B", isPlaying: false, source: .spotify)

        let manager = MediaControllerManager(
            appState: appState,
            settingsStore: settingsStore,
            customProviders: [
                .appleMusic: mockApple,
                .spotify: mockSpotify,
                .youtubeMusic: mockYT
            ]
        )

        await manager.refreshAll()
        XCTAssertTrue(appState.isMediaPlaying)
        XCTAssertFalse(appState.isMediaAudioPlaying)

        // Selecting a source with no track does not latch userSelectedSource.
        manager.selectSource(.youtubeMusic)
        XCTAssertNil(manager.userSelectedSource)
        XCTAssertEqual(manager.activeSource, .appleMusic)

        // Selecting a source with a track latches userSelectedSource.
        manager.selectSource(.spotify)
        XCTAssertEqual(manager.userSelectedSource, .spotify)
        XCTAssertEqual(manager.activeSource, .spotify)

        // Playing updates isMediaAudioPlaying to true.
        mockSpotify.currentTrack = MediaTrack(title: "Playing SP", artist: "B", isPlaying: true, source: .spotify)
        await manager.refreshAll()
        XCTAssertTrue(appState.isMediaPlaying)
        XCTAssertTrue(appState.isMediaAudioPlaying)

        // Removing the selected source clears userSelectedSource automatically.
        mockSpotify.currentTrack = nil
        await manager.refreshAll()
        XCTAssertNil(manager.userSelectedSource)
        XCTAssertEqual(manager.activeSource, .appleMusic)
        XCTAssertTrue(appState.isMediaPlaying)
        XCTAssertFalse(appState.isMediaAudioPlaying)

        manager.stop()
    }

    func testYouTubeMusicConcurrentBridgeWaitersAndAppleScriptEscaping() async {
        await Self.verifyYouTubeMusicConcurrentBridgeWaitersAndAppleScriptEscaping()
    }

    @MainActor
    private static func verifyYouTubeMusicConcurrentBridgeWaitersAndAppleScriptEscaping() async {
        XCTAssertEqual(
            YouTubeMusicProvider.escapeForAppleScript("a\\b\"c\nd\re\0f"),
            "a\\\\b\\\"c\\nd\\ref"
        )

        let provider = YouTubeMusicProvider()
        let payload = YTMusicBridgePayload(
            title: "Multi Browser Track",
            artist: "Test Artist",
            duration: 180.0,
            position: 10.0,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=multi1"
        )
        _ = provider.ingestBridgePayload(payload)

        let waiter1Started = CFAbsoluteTimeGetCurrent()
        let waiter1 = Task {
            await provider.waitForBridgeCommands(timeoutSeconds: 2.0)
        }
        let waiter2 = Task {
            await provider.waitForBridgeCommands(timeoutSeconds: 2.0)
        }

        // Wait briefly so both waiters are registered concurrently without evicting each other.
        try? await Task.sleep(nanoseconds: 80_000_000)
        await provider.send(.next)
        let firstCommands = await waiter1.value
        XCTAssertEqual(firstCommands, ["next"])

        // Confirm waiter2 was NOT evicted early at 0 ms and still receives the next command.
        try? await Task.sleep(nanoseconds: 60_000_000)
        await provider.send(.pause)
        let secondCommands = await waiter2.value
        let elapsed = CFAbsoluteTimeGetCurrent() - waiter1Started

        XCTAssertEqual(secondCommands, ["pause"])
        XCTAssertLessThan(elapsed, 1.0, "Expected both waiters to resolve from commands, took \(elapsed)s")

        provider.stopObserving()
    }

    func testFirefoxCompanionExtensionAMOManifestInvariants() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let macosRoot = testFileURL
            .deletingLastPathComponent() // TibaTibaNotchTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
        let desktopRoot = macosRoot.deletingLastPathComponent() // desktop
        let workspaceRoot = desktopRoot.deletingLastPathComponent() // tibatibanotch workspace

        let candidateDirs = [
            workspaceRoot
                .appendingPathComponent("extensions", isDirectory: true)
                .appendingPathComponent("firefox", isDirectory: true),
            desktopRoot
                .appendingPathComponent("CompanionExtension", isDirectory: true)
                .appendingPathComponent("ytmusic-bridge-firefox", isDirectory: true)
        ]

        guard let extDir = candidateDirs.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw XCTSkip("Firefox companion extension repo not present alongside notch-desktop")
        }

        let manifestURL = extDir.appendingPathComponent("manifest.json")
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])

        XCTAssertEqual(manifest["manifest_version"] as? Int, 2)

        let browserSpecific = try XCTUnwrap(manifest["browser_specific_settings"] as? [String: Any])
        let gecko = try XCTUnwrap(browserSpecific["gecko"] as? [String: Any])
        XCTAssertEqual(gecko["id"] as? String, "ytmusic-bridge@tibatibangoding.dev")
        XCTAssertEqual(gecko["strict_min_version"] as? String, "140.0")

        let dataCollection = try XCTUnwrap(gecko["data_collection_permissions"] as? [String: Any])
        XCTAssertEqual(dataCollection["required"] as? [String], ["none"])

        let browserAction = try XCTUnwrap(manifest["browser_action"] as? [String: Any])
        XCTAssertEqual(browserAction["default_popup"] as? String, "popup.html")

        let permissions = Set(manifest["permissions"] as? [String] ?? [])
        XCTAssertTrue(permissions.contains("storage"))
        XCTAssertTrue(permissions.contains("https://music.youtube.com/*"))
        XCTAssertTrue(permissions.contains("http://127.0.0.1/*"))

        let icons = try XCTUnwrap(manifest["icons"] as? [String: String])
        for size in ["16", "32", "48", "96", "128"] {
            let iconRel = try XCTUnwrap(icons[size], "Missing icon size \(size)")
            let iconURL = extDir.appendingPathComponent(iconRel)
            XCTAssertTrue(FileManager.default.fileExists(atPath: iconURL.path), "Missing icon file \(iconRel)")
        }

        for asset in ["background.js", "content.js", "popup.js", "popup.html", "popup.css"] {
            let assetURL = extDir.appendingPathComponent(asset)
            XCTAssertTrue(FileManager.default.fileExists(atPath: assetURL.path), "Missing extension file \(asset)")
        }

        let forbiddenPatterns = ["innerHTML", "outerHTML", "insertAdjacentHTML", "eval("]
        for script in ["background.js", "content.js", "popup.js"] {
            let scriptText = try String(contentsOf: extDir.appendingPathComponent(script), encoding: .utf8)
            for pattern in forbiddenPatterns {
                XCTAssertFalse(
                    scriptText.contains(pattern),
                    "Forbidden pattern '\(pattern)' found in \(script)"
                )
            }
        }
    }
}

@MainActor
private final class MockMediaProvider: MediaProvider {
    let source: MediaSource
    var currentTrack: MediaTrack?
    var isAvailable: Bool = true
    var onUpdate: ((MediaTrack?) -> Void)?

    private(set) var startObservingCount = 0
    private(set) var stopObservingCount = 0
    private(set) var sentCommands: [MediaCommand] = []

    init(source: MediaSource) {
        self.source = source
    }

    func startObserving() {
        startObservingCount += 1
    }

    func stopObserving() {
        stopObservingCount += 1
    }

    func refresh() async {
        onUpdate?(currentTrack)
    }

    func send(_ command: MediaCommand) async {
        sentCommands.append(command)
    }
}
