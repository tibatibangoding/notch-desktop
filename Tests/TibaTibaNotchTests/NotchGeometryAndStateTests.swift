import AppKit
import CoreGraphics
import SwiftUI
import XCTest
@testable import TibaTibaNotch

final class NotchGeometryAndStateTests: XCTestCase {

    // MARK: - NotchGeometry Metrics & Panel Frames

    func testPhysicalNotchedScreenMetricsAndPanelFrame() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let metrics = NotchGeometry.metrics(
            screenFrame: screenFrame,
            safeAreaTop: 37,
            auxLeftWidth: 650,
            auxRightWidth: 650
        )

        XCTAssertTrue(metrics.hasPhysicalNotch)
        XCTAssertEqual(metrics.safeAreaTop, 37, accuracy: 0.001)
        XCTAssertEqual(metrics.auxLeftWidth, 650, accuracy: 0.001)
        XCTAssertEqual(metrics.auxRightWidth, 650, accuracy: 0.001)
        XCTAssertEqual(metrics.notchWidth, 212, accuracy: 0.001)
        XCTAssertEqual(metrics.notchHeight, 37, accuracy: 0.001)

        let idleFrame = NotchGeometry.panelFrame(for: .idle, metrics: metrics, hasIdleActivity: false)
        XCTAssertEqual(idleFrame.width, 320, accuracy: 0.001)
        XCTAssertEqual(idleFrame.height, 37, accuracy: 0.001)
        XCTAssertEqual(idleFrame.maxY, 982, accuracy: 0.001)
        XCTAssertEqual(idleFrame.midX, screenFrame.midX, accuracy: 0.5)

        let idleActiveFrame = NotchGeometry.panelFrame(for: .idle, metrics: metrics, hasIdleActivity: true)
        XCTAssertEqual(idleActiveFrame.width, 328, accuracy: 0.001)
        XCTAssertEqual(idleActiveFrame.height, 37, accuracy: 0.001)
        XCTAssertEqual(idleActiveFrame.maxY, 982, accuracy: 0.001)
        XCTAssertEqual(idleActiveFrame.midX, screenFrame.midX, accuracy: 0.5)

        let compactFrame = NotchGeometry.panelFrame(for: .compactPill, metrics: metrics)
        XCTAssertEqual(compactFrame.width, 452, accuracy: 0.001)
        XCTAssertEqual(compactFrame.height, 37, accuracy: 0.001)
        XCTAssertEqual(compactFrame.maxY, 982, accuracy: 0.001)
        XCTAssertEqual(compactFrame.midX, screenFrame.midX, accuracy: 0.5)

        let expandedStandardFrame = NotchGeometry.panelFrame(for: .expandedStandard, metrics: metrics)
        XCTAssertEqual(expandedStandardFrame.width, 540, accuracy: 0.001)
        XCTAssertEqual(expandedStandardFrame.height, 277, accuracy: 0.001)
        XCTAssertEqual(expandedStandardFrame.maxY, 982, accuracy: 0.001)
        XCTAssertEqual(expandedStandardFrame.midX, screenFrame.midX, accuracy: 0.5)

        let expandedDiscordFrame = NotchGeometry.panelFrame(for: .expandedDiscord, metrics: metrics)
        XCTAssertEqual(expandedDiscordFrame.width, 1140, accuracy: 0.001)
        XCTAssertEqual(expandedDiscordFrame.height, 637, accuracy: 0.001)
        XCTAssertEqual(expandedDiscordFrame.maxY, 982, accuracy: 0.001)
        XCTAssertEqual(expandedDiscordFrame.midX, screenFrame.midX, accuracy: 0.5)

        let dropZoneFrame = NotchGeometry.panelFrame(for: .dropZone, metrics: metrics)
        XCTAssertEqual(dropZoneFrame.width, 420, accuracy: 0.001)
        XCTAssertEqual(dropZoneFrame.height, 187, accuracy: 0.001)
        XCTAssertEqual(dropZoneFrame.maxY, 982, accuracy: 0.001)
        XCTAssertEqual(dropZoneFrame.midX, screenFrame.midX, accuracy: 0.5)
    }

    @MainActor
    func testNotchPanelDoesNotConstrainTopFlushFrame() {
        let screen = NSScreen.main
        let screenFrame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1512, height: 982)
        let topFlushRect = NSRect(
            x: round(screenFrame.midX - 106),
            y: screenFrame.maxY - 37,
            width: 212,
            height: 37
        )
        let panel = NotchPanel(contentRect: topFlushRect)
        defer { panel.close() }

        XCTAssertEqual(panel.constrainFrameRect(topFlushRect, to: screen), topFlushRect)
        XCTAssertGreaterThan(panel.level.rawValue, Int(CGWindowLevelForKey(.mainMenuWindow)))
    }

    func testPhysicalNotchWithZeroAuxWidthsFallsBackToVirtualWidth() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let metrics = NotchGeometry.metrics(
            screenFrame: screenFrame,
            safeAreaTop: 37,
            auxLeftWidth: 0,
            auxRightWidth: 0
        )

        XCTAssertTrue(metrics.hasPhysicalNotch)
        XCTAssertEqual(metrics.notchWidth, 200, accuracy: 0.001)
        XCTAssertEqual(metrics.notchHeight, 37, accuracy: 0.001)
    }

    func testNonNotchedScreenFallbackMetricsAndPanelFrame() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let metrics = NotchGeometry.metrics(
            screenFrame: screenFrame,
            safeAreaTop: 0,
            auxLeftWidth: 0,
            auxRightWidth: 0
        )

        XCTAssertFalse(metrics.hasPhysicalNotch)
        XCTAssertEqual(metrics.notchWidth, 200, accuracy: 0.001)
        XCTAssertEqual(metrics.notchHeight, 32, accuracy: 0.001)

        let idleFrame = NotchGeometry.panelFrame(for: .idle, metrics: metrics)
        XCTAssertEqual(idleFrame.size, CGSize(width: 200, height: 32))
        XCTAssertEqual(idleFrame.maxY, 900, accuracy: 0.001)
        XCTAssertEqual(idleFrame.midX, screenFrame.midX, accuracy: 0.5)
    }

    func testAllNotchStatesReferenceSizesAndFlushTopAlignment() {
        let expectedSizes: [(NotchState, CGSize, Bool)] = [
            (.idle, CGSize(width: 200, height: 32), false),
            (.compactPill, CGSize(width: 340, height: 36), false),
            (.expandedStandard, CGSize(width: 540, height: 240), true),
            (.expandedDiscord, CGSize(width: 1140, height: 600), true),
            (.dropZone, CGSize(width: 420, height: 150), false)
        ]

        XCTAssertEqual(NotchState.allCases.count, expectedSizes.count)

        let nonNotchedFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let nonNotchedMetrics = NotchGeometry.metrics(
            screenFrame: nonNotchedFrame,
            safeAreaTop: 0,
            auxLeftWidth: 0,
            auxRightWidth: 0
        )

        let secondaryFrame = NSRect(x: 1512, y: 100, width: 1920, height: 1080)
        let secondaryMetrics = NotchGeometry.metrics(
            screenFrame: secondaryFrame,
            safeAreaTop: 0,
            auxLeftWidth: 0,
            auxRightWidth: 0
        )

        for (state, expectedSize, expectedExpanded) in expectedSizes {
            XCTAssertEqual(state.referenceSize, expectedSize, "Unexpected referenceSize for \(state)")
            XCTAssertEqual(state.isExpanded, expectedExpanded, "Unexpected isExpanded for \(state)")

            let frame = NotchGeometry.panelFrame(for: state, metrics: nonNotchedMetrics)
            XCTAssertEqual(frame.size, expectedSize, "Unexpected panel size for \(state) on non-notched screen")
            XCTAssertEqual(frame.maxY, nonNotchedFrame.maxY, accuracy: 0.001, "Panel must sit flush to top for \(state)")
            XCTAssertEqual(frame.midX, nonNotchedFrame.midX, accuracy: 0.5, "Panel must be centered for \(state)")

            let offsetFrame = NotchGeometry.panelFrame(for: state, metrics: secondaryMetrics)
            XCTAssertEqual(offsetFrame.size, expectedSize)
            XCTAssertEqual(offsetFrame.maxY, secondaryFrame.maxY, accuracy: 0.001)
            XCTAssertEqual(offsetFrame.midX, secondaryFrame.midX, accuracy: 0.5)
        }
    }

    func testDropTriggerZoneGeometry() {
        let notchedFrame = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let notchedMetrics = NotchGeometry.metrics(
            screenFrame: notchedFrame,
            safeAreaTop: 37,
            auxLeftWidth: 650,
            auxRightWidth: 650
        )
        let notchedZone = NotchGeometry.dropTriggerZone(metrics: notchedMetrics)
        XCTAssertEqual(notchedZone.height, 90, accuracy: 0.001)
        XCTAssertEqual(notchedZone.width, 372, accuracy: 0.001)
        XCTAssertEqual(notchedZone.maxY, notchedFrame.maxY, accuracy: 0.001)
        XCTAssertEqual(notchedZone.midX, notchedFrame.midX, accuracy: 0.5)

        let nonNotchedFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let nonNotchedMetrics = NotchGeometry.metrics(
            screenFrame: nonNotchedFrame,
            safeAreaTop: 0,
            auxLeftWidth: 0,
            auxRightWidth: 0
        )
        let nonNotchedZone = NotchGeometry.dropTriggerZone(metrics: nonNotchedMetrics)
        XCTAssertEqual(nonNotchedZone.height, 90, accuracy: 0.001)
        XCTAssertEqual(nonNotchedZone.width, 360, accuracy: 0.001)
        XCTAssertEqual(nonNotchedZone.maxY, nonNotchedFrame.maxY, accuracy: 0.001)
        XCTAssertEqual(nonNotchedZone.midX, nonNotchedFrame.midX, accuracy: 0.5)
    }

    // MARK: - AppState State Machine

    @MainActor
    func testAppStateExpandSelectTabAndCollapse() {
        let state = AppState()
        XCTAssertEqual(state.notchState, .idle)
        XCTAssertEqual(state.selectedTab, .agents)
        XCTAssertFalse(state.isTextInputActive)

        for tab in [NotchTab.agents, .media, .converter] {
            state.collapse()
            state.selectTab(tab)
            XCTAssertEqual(state.notchState, .idle)
            XCTAssertEqual(state.selectedTab, tab)

            state.expand()
            XCTAssertEqual(state.notchState, .expandedStandard)
            XCTAssertEqual(state.selectedTab, tab)
        }

        // Switching to Discord while expanded promotes to expandedDiscord (1140x600)
        state.selectTab(.discord)
        XCTAssertEqual(state.notchState, .expandedDiscord)
        XCTAssertEqual(state.notchState.referenceSize, CGSize(width: 1140, height: 600))

        // Switching back to Agents shrinks to expandedStandard (540x240)
        state.selectTab(.agents)
        XCTAssertEqual(state.notchState, .expandedStandard)
        XCTAssertEqual(state.notchState.referenceSize, CGSize(width: 540, height: 240))

        // Expanding directly to Discord sets both tab and state
        state.collapse()
        state.expand(to: .discord)
        XCTAssertEqual(state.selectedTab, .discord)
        XCTAssertEqual(state.notchState, .expandedDiscord)

        // Collapse clears isTextInputActive and returns to idle when no alert is active
        state.isTextInputActive = true
        state.collapse()
        XCTAssertEqual(state.notchState, .idle)
        XCTAssertFalse(state.isTextInputActive)

        // Selecting Discord while collapsed does not auto-expand
        state.selectTab(.agents)
        state.selectTab(.discord)
        XCTAssertEqual(state.notchState, .idle)
        XCTAssertEqual(state.selectedTab, .discord)
    }

    @MainActor
    func testAppStateToggleExpanded() {
        let state = AppState()
        XCTAssertEqual(state.notchState, .idle)

        state.toggleExpanded()
        XCTAssertEqual(state.notchState, .expandedStandard)

        state.toggleExpanded()
        XCTAssertEqual(state.notchState, .idle)

        state.selectTab(.discord)
        state.toggleExpanded()
        XCTAssertEqual(state.notchState, .expandedDiscord)

        state.toggleExpanded()
        XCTAssertEqual(state.notchState, .idle)
    }

    @MainActor
    func testAppStateCompactAlertLifecycle() async throws {
        let state = AppState()
        let alert = CompactAlert(
            sourceIcon: "sparkles",
            accentHex: "#D97757",
            title: "Claude Code · Tool Permission",
            subtitle: "Bash",
            badgeCount: 1,
            targetTab: .agents
        )

        state.showCompactAlert(alert, autoDismissAfter: nil)
        XCTAssertEqual(state.notchState, .compactPill)
        XCTAssertEqual(state.compactAlert, alert)

        // Collapsing while an alert is active falls back to compactPill
        state.expand(to: .agents)
        XCTAssertEqual(state.notchState, .expandedStandard)
        state.collapse()
        XCTAssertEqual(state.notchState, .compactPill)

        state.dismissCompactAlert()
        XCTAssertNil(state.compactAlert)
        XCTAssertEqual(state.notchState, .idle)

        // Showing an alert while expanded keeps the panel expanded
        state.expand(to: .media)
        state.showCompactAlert(alert, autoDismissAfter: nil)
        XCTAssertEqual(state.notchState, .expandedStandard)
        XCTAssertEqual(state.compactAlert, alert)
        state.dismissCompactAlert()
        XCTAssertEqual(state.notchState, .expandedStandard)

        // Auto-dismiss returns idle after delay
        state.collapse()
        XCTAssertEqual(state.notchState, .idle)
        state.showCompactAlert(alert, autoDismissAfter: 0.08)
        XCTAssertEqual(state.notchState, .compactPill)

        let deadline = CFAbsoluteTimeGetCurrent() + 1.0
        while state.compactAlert != nil && CFAbsoluteTimeGetCurrent() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(state.compactAlert)
        XCTAssertEqual(state.notchState, .idle)
    }

    @MainActor
    func testAppStateDropZoneAndDroppedFiles() {
        let state = AppState()

        state.enterDropZone()
        XCTAssertEqual(state.notchState, .dropZone)
        state.exitDropZone()
        XCTAssertEqual(state.notchState, .idle)

        // Preserves expanded state across drop zone
        state.expand(to: .agents)
        state.enterDropZone()
        XCTAssertEqual(state.notchState, .dropZone)
        state.exitDropZone()
        XCTAssertEqual(state.notchState, .expandedStandard)

        // Falls back to idle if compact alert was dismissed while in drop zone
        state.collapse()
        let alert = CompactAlert(
            sourceIcon: "sparkles",
            accentHex: "#D97757",
            title: "Test",
            subtitle: "Sub",
            targetTab: .agents
        )
        state.showCompactAlert(alert, autoDismissAfter: nil)
        XCTAssertEqual(state.notchState, .compactPill)
        state.enterDropZone()
        XCTAssertEqual(state.notchState, .dropZone)
        state.dismissCompactAlert()
        state.exitDropZone()
        XCTAssertEqual(state.notchState, .idle)

        // Empty drop array is ignored
        var receivedURLs: [[URL]] = []
        state.onDroppedFileURLs = { urls in
            receivedURLs.append(urls)
        }

        state.handleDroppedFiles([])
        XCTAssertTrue(receivedURLs.isEmpty)

        let fileA = URL(fileURLWithPath: "/tmp/sample-a.png")
        let fileB = URL(fileURLWithPath: "/tmp/sample-b.mov")
        state.handleDroppedFiles([fileA, fileB])
        XCTAssertEqual(receivedURLs.count, 1)
        XCTAssertEqual(receivedURLs.first, [fileA, fileB])
    }

    @MainActor
    func testFileDropZoneActivationRejectsStalePasteboardAndInternalDrags() {
        XCTAssertFalse(
            NotchWindowController.shouldActivateFileDropZone(
                startedInsidePanel: false,
                currentDragChangeCount: 5,
                baselineDragChangeCount: 5,
                pasteboardHasFileURLs: true
            )
        )
        XCTAssertFalse(
            NotchWindowController.shouldActivateFileDropZone(
                startedInsidePanel: true,
                currentDragChangeCount: 6,
                baselineDragChangeCount: 5,
                pasteboardHasFileURLs: true
            )
        )
        XCTAssertFalse(
            NotchWindowController.shouldActivateFileDropZone(
                startedInsidePanel: false,
                currentDragChangeCount: 6,
                baselineDragChangeCount: 5,
                pasteboardHasFileURLs: false
            )
        )
        XCTAssertTrue(
            NotchWindowController.shouldActivateFileDropZone(
                startedInsidePanel: false,
                currentDragChangeCount: 6,
                baselineDragChangeCount: 5,
                pasteboardHasFileURLs: true
            )
        )
    }

    @MainActor
    func testHoverAutoExpandOnlyTriggersInIdleState() {
        XCTAssertTrue(NotchWindowController.shouldAutoExpandOnHover(for: .idle))
        XCTAssertFalse(NotchWindowController.shouldAutoExpandOnHover(for: .compactPill))
        XCTAssertFalse(NotchWindowController.shouldAutoExpandOnHover(for: .expandedStandard))
        XCTAssertFalse(NotchWindowController.shouldAutoExpandOnHover(for: .expandedDiscord))
        XCTAssertFalse(NotchWindowController.shouldAutoExpandOnHover(for: .dropZone))
    }

    @MainActor
    func testAppStateTimedCompactAlertReschedulesAfterExpandAndCollapse() async throws {
        let state = AppState()
        let alert = CompactAlert(
            sourceIcon: "sparkles",
            accentHex: "#D97757",
            title: "Timed Alert",
            subtitle: "Check reschedule",
            badgeCount: 1,
            targetTab: .agents
        )

        state.showCompactAlert(alert, autoDismissAfter: 0.12)
        XCTAssertEqual(state.notchState, .compactPill)
        XCTAssertEqual(state.compactAlert, alert)

        // Expand pauses the timer so the alert survives past the initial duration while open.
        state.expand(to: .agents)
        XCTAssertEqual(state.notchState, .expandedStandard)
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertEqual(state.compactAlert, alert)

        // Collapse returns to compactPill and reschedules auto-dismiss so it never gets stuck.
        state.collapse()
        XCTAssertEqual(state.notchState, .compactPill)
        XCTAssertEqual(state.compactAlert, alert)

        let deadline = CFAbsoluteTimeGetCurrent() + 1.0
        while state.compactAlert != nil && CFAbsoluteTimeGetCurrent() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(state.compactAlert)
        XCTAssertEqual(state.notchState, .idle)
    }

    // MARK: - UpdateCheckerService

    func testUpdateCheckerCompareVersionsPreReleaseAndGarbage() {
        XCTAssertEqual(UpdateCheckerService.compareVersions("1.0.0", "1.0.0-beta.1"), .orderedDescending)
        XCTAssertEqual(UpdateCheckerService.compareVersions("1.0.0-beta.1", "1.0.0"), .orderedAscending)
        XCTAssertEqual(UpdateCheckerService.compareVersions("1.1.0-beta.1", "1.0.0"), .orderedDescending)
        XCTAssertEqual(UpdateCheckerService.compareVersions("1.0.0-beta.2", "1.0.0-beta.1"), .orderedDescending)
        XCTAssertEqual(UpdateCheckerService.compareVersions("1.0.0-beta.10", "1.0.0-beta.2"), .orderedDescending)
        XCTAssertEqual(UpdateCheckerService.compareVersions("v1.2.3", "1.2.3"), .orderedSame)
        // Non-numeric garbage core segments are rejected instead of coerced to 0.
        XCTAssertEqual(UpdateCheckerService.compareVersions("1.2.abc", "1.2.0"), .orderedSame)
        XCTAssertEqual(UpdateCheckerService.compareVersions("not-a-version", "0.0.1"), .orderedSame)
    }

    func testUpdateCheckerParseLatestItemSelectsHighestCompatibleRelease() throws {
        let appcast = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <item>
              <title>Future macOS 13 Release</title>
              <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
              <enclosure url="https://example.com/app-2.0.0.zip" sparkle:shortVersionString="2.0.0" sparkle:version="200" />
            </item>
            <item>
              <title>Build Number Only</title>
              <enclosure url="https://example.com/app-999.zip" sparkle:version="999" />
            </item>
            <item>
              <title>Compatible Older Release</title>
              <sparkle:minimumSystemVersion>12.0</sparkle:minimumSystemVersion>
              <enclosure url="https://example.com/app-1.2.0.zip" sparkle:shortVersionString="1.2.0" sparkle:version="120" />
            </item>
            <item>
              <title>Compatible Highest Release</title>
              <sparkle:minimumSystemVersion>12.0</sparkle:minimumSystemVersion>
              <enclosure url="https://example.com/app-1.5.0.zip" sparkle:shortVersionString="1.5.0" sparkle:version="150" />
            </item>
          </channel>
        </rss>
        """
        let data = try XCTUnwrap(appcast.data(using: .utf8))

        let monteryHost = OperatingSystemVersion(majorVersion: 12, minorVersion: 0, patchVersion: 0)
        let monteryPick = try XCTUnwrap(UpdateCheckerService.parseLatestItem(from: data, hostOSVersion: monteryHost))
        XCTAssertEqual(monteryPick.version, "1.5.0")
        XCTAssertEqual(monteryPick.title, "Compatible Highest Release")

        let venturaHost = OperatingSystemVersion(majorVersion: 13, minorVersion: 0, patchVersion: 0)
        let venturaPick = try XCTUnwrap(UpdateCheckerService.parseLatestItem(from: data, hostOSVersion: venturaHost))
        XCTAssertEqual(venturaPick.version, "2.0.0")
        XCTAssertEqual(venturaPick.title, "Future macOS 13 Release")
    }

    func testUpdateCheckerValidatedWebURLRules() {
        XCTAssertNotNil(UpdateCheckerService.validatedWebURL(from: "https://example.com/release.zip"))
        XCTAssertNotNil(UpdateCheckerService.validatedWebURL(from: "http://127.0.0.1:8080/appcast.xml"))
        XCTAssertNotNil(UpdateCheckerService.validatedWebURL(from: "http://localhost:3000/appcast.xml"))
        XCTAssertNil(UpdateCheckerService.validatedWebURL(from: "http://example.com/release.zip"))
        XCTAssertNil(UpdateCheckerService.validatedWebURL(from: "file:///tmp/release.zip"))
        XCTAssertNil(UpdateCheckerService.validatedWebURL(from: "https://"))
    }

    // MARK: - NotchMascot

    func testNotchMascotMoodPriority() {
        // .agentPending beats .dancing and .calm
        XCTAssertEqual(
            NotchMascotMood.resolve(
                pendingAgentCount: 2,
                isMediaAudioPlaying: true
            ),
            .agentPending
        )

        // .dancing beats .calm
        XCTAssertEqual(
            NotchMascotMood.resolve(
                pendingAgentCount: 0,
                isMediaAudioPlaying: true
            ),
            .dancing
        )

        // Default is .calm
        XCTAssertEqual(
            NotchMascotMood.resolve(
                pendingAgentCount: 0,
                isMediaAudioPlaying: false
            ),
            .calm
        )
    }

    func testNotchMascotClockAndStepRate() {
        XCTAssertEqual(NotchMascotClock.engineFPS, 60, accuracy: 0.0001)
        XCTAssertEqual(NotchMascotClock.idleFPS, 30, accuracy: 0.0001)
        XCTAssertEqual(NotchMascotClock.idleInterval, 0.03, accuracy: 0.0001)
        XCTAssertEqual(NotchMascotClock.steps(forFPS: 30), 2)
        XCTAssertEqual(NotchMascotClock.steps(forFPS: 60), 1)
    }

    @MainActor
    func testNotchMascotEyeProjectionAndLookDirection() {
        let anchor = CGPoint(x: 500, y: 950)

        // Cursor below notch in Cocoa Y-up coordinates -> negative y -> negative pitch -> projected eye y shifts downward (> 0)
        let lookDown = NotchMascotEngine.computeLookTarget(
            mouseLocation: CGPoint(x: 500, y: 750),
            anchorPoint: anchor
        )
        XCTAssertLessThan(lookDown.y, 0)
        XCTAssertEqual(lookDown.x, 0, accuracy: 0.0001)

        let neutralEyes = NotchMascotEngine.projectEyes(radius: 10, yaw: 0, pitch: 0)
        let downEyes = NotchMascotEngine.projectEyes(radius: 10, yaw: 0, pitch: lookDown.y * 0.5)
        XCTAssertEqual(neutralEyes.count, 2)
        XCTAssertEqual(downEyes.count, 2)
        XCTAssertTrue(downEyes[0].visible && downEyes[1].visible)
        XCTAssertGreaterThan(downEyes[0].y, neutralEyes[0].y)
        XCTAssertGreaterThan(downEyes[1].y, neutralEyes[1].y)

        // Cursor right of notch -> positive x -> positive yaw -> projected eye x shifts right (> neutral)
        let lookRight = NotchMascotEngine.computeLookTarget(
            mouseLocation: CGPoint(x: 800, y: 950),
            anchorPoint: anchor
        )
        XCTAssertGreaterThan(lookRight.x, 0)
        let rightEyes = NotchMascotEngine.projectEyes(radius: 10, yaw: lookRight.x * 0.62, pitch: 0)
        XCTAssertGreaterThan(rightEyes[0].x, neutralEyes[0].x)
        XCTAssertGreaterThan(rightEyes[1].x, neutralEyes[1].x)

        // Advancing engine across moods produces finite, visible eye projections
        let engine = NotchMascotEngine()
        engine.setMood(.agentPending)
        engine.setLookTarget(x: lookRight.x, y: lookDown.y)
        engine.triggerHoverPerk()
        for step in 0..<60 {
            engine.update(dt: 1.0 / 60.0, now: 100.0 + Double(step) / 60.0)
        }
        engine.setMood(.dancing, accentHex: "#30D158")
        for step in 60..<120 {
            engine.update(dt: 1.0 / 60.0, now: 100.0 + Double(step) / 60.0)
        }

        XCTAssertTrue(engine.yaw.isFinite)
        XCTAssertTrue(engine.pitch.isFinite)
        XCTAssertTrue(engine.sx.isFinite && engine.sx > 0)
        XCTAssertTrue(engine.sy.isFinite && engine.sy > 0)
        XCTAssertTrue(engine.oy.isFinite)
        XCTAssertTrue(engine.open.isFinite && engine.open > 0 && engine.open <= 1)
        XCTAssertTrue(engine.dancingLevel.isFinite && engine.dancingLevel > 0.9)

        let liveEyes = NotchMascotEngine.projectEyes(radius: 8.4, yaw: engine.yaw, pitch: engine.pitch)
        XCTAssertEqual(liveEyes.count, 2)
        for eye in liveEyes {
            XCTAssertTrue(eye.visible)
            XCTAssertTrue(eye.x.isFinite)
            XCTAssertTrue(eye.y.isFinite)
            XCTAssertTrue(eye.scaleX.isFinite && eye.scaleX >= 0.18)
            XCTAssertTrue(eye.scaleY.isFinite && eye.scaleY >= 0.18)
        }
    }

    @MainActor
    func testShouldShowMediaThumbnailOverMascot() {
        typealias Container = NotchContainerView<EmptyView, EmptyView, EmptyView, EmptyView>

        XCTAssertTrue(
            Container.shouldShowMediaThumbnailOverMascot(
                isMediaPlaying: true,
                pendingAgentCount: 0,
                hasPhysicalNotch: true
            )
        )
        XCTAssertFalse(
            Container.shouldShowMediaThumbnailOverMascot(
                isMediaPlaying: false,
                pendingAgentCount: 0,
                hasPhysicalNotch: true
            )
        )
        XCTAssertFalse(
            Container.shouldShowMediaThumbnailOverMascot(
                isMediaPlaying: true,
                pendingAgentCount: 1,
                hasPhysicalNotch: true
            )
        )
        XCTAssertFalse(
            Container.shouldShowMediaThumbnailOverMascot(
                isMediaPlaying: true,
                pendingAgentCount: 0,
                hasPhysicalNotch: false
            )
        )
    }

    @MainActor
    func testExpandedMediaMascotHelpers() {
        XCTAssertEqual(NotchMascotClock.expandedFPS, 60, accuracy: 0.0001)
        XCTAssertEqual(NotchMascotClock.interval(forFPS: 60), 0.015, accuracy: 0.0001)
        XCTAssertEqual(NotchMascotClock.interval(forFPS: 30), 0.03, accuracy: 0.0001)

        XCTAssertEqual(MediaControllerView.mascotMood(isPlaying: true), .dancing)
        XCTAssertEqual(MediaControllerView.mascotMood(isPlaying: false), .calm)

        XCTAssertTrue(
            MediaControllerView.isExpandedMediaMascotActive(
                notchState: .expandedStandard,
                selectedTab: .media,
                isPanelVisible: true,
                isScreenAsleep: false
            )
        )
        for state in [NotchState.idle, .compactPill, .expandedDiscord, .dropZone] {
            XCTAssertFalse(
                MediaControllerView.isExpandedMediaMascotActive(
                    notchState: state,
                    selectedTab: .media,
                    isPanelVisible: true,
                    isScreenAsleep: false
                )
            )
        }
        for tab in [NotchTab.agents, .discord, .converter] {
            XCTAssertFalse(
                MediaControllerView.isExpandedMediaMascotActive(
                    notchState: .expandedStandard,
                    selectedTab: tab,
                    isPanelVisible: true,
                    isScreenAsleep: false
                )
            )
        }
        XCTAssertFalse(
            MediaControllerView.isExpandedMediaMascotActive(
                notchState: .expandedStandard,
                selectedTab: .media,
                isPanelVisible: false,
                isScreenAsleep: false
            )
        )
        XCTAssertFalse(
            MediaControllerView.isExpandedMediaMascotActive(
                notchState: .expandedStandard,
                selectedTab: .media,
                isPanelVisible: true,
                isScreenAsleep: true
            )
        )

        XCTAssertNil(
            MediaControllerView.mascotAnchorPoint(
                panelScreenFrame: .zero,
                isEmptyState: false
            )
        )
        let frame = NSRect(x: 400, y: 700, width: 540, height: 240)
        let playerAnchor = MediaControllerView.mascotAnchorPoint(
            panelScreenFrame: frame,
            isEmptyState: false
        )
        XCTAssertEqual(playerAnchor, CGPoint(x: 883, y: 748))
        let emptyAnchor = MediaControllerView.mascotAnchorPoint(
            panelScreenFrame: frame,
            isEmptyState: true
        )
        XCTAssertEqual(emptyAnchor, CGPoint(x: 670, y: 835))

        let logoPath = NotchMascotEngine.wingedNotchPath(width: 66, height: 28)
        let logoBounds = logoPath.boundingRect
        XCTAssertFalse(logoPath.isEmpty)
        XCTAssertEqual(logoBounds.midX, 0, accuracy: 0.01)
        XCTAssertLessThanOrEqual(logoBounds.width, 66.01)
        XCTAssertLessThanOrEqual(logoBounds.height, 28.01)

        let engine = NotchMascotEngine()
        engine.setMood(.dancing, accentHex: "#FA233B")
        let baseDate = Date(timeIntervalSinceReferenceDate: 1_000)
        for frameIndex in 0..<60 {
            let date = baseDate.addingTimeInterval(Double(frameIndex) / NotchMascotClock.expandedFPS)
            engine.advance(
                to: date,
                anchorScreenPoint: playerAnchor,
                mouseLocation: CGPoint(x: 700, y: 500),
                fps: NotchMascotClock.expandedFPS
            )
        }
        XCTAssertTrue(engine.yaw.isFinite)
        XCTAssertTrue(engine.pitch.isFinite)
        XCTAssertTrue(engine.sx.isFinite && engine.sx > 0)
        XCTAssertTrue(engine.sy.isFinite && engine.sy > 0)
        XCTAssertTrue(engine.oy.isFinite)
        XCTAssertTrue(engine.open.isFinite && engine.open > 0 && engine.open <= 1)
        XCTAssertTrue(engine.dancingLevel.isFinite && engine.dancingLevel > 0.9)
    }

    @MainActor
    func testNotchMascotImmediateDanceAndSlapDizzyLifecycle() {
        // Calm idle mascot never blinks or winks automatically.
        let idleEngine = NotchMascotEngine()
        idleEngine.syncMood(.calm)
        var idleNow = 50.0
        while idleNow < 55.0 {
            idleNow += 1.0 / 60.0
            idleEngine.update(dt: 1.0 / 60.0, now: idleNow)
            XCTAssertFalse(idleEngine.isWinking)
            XCTAssertEqual(idleEngine.open, 1.0, accuracy: 0.0001)
        }

        let engine = NotchMascotEngine()
        var glowEvents: [String?] = []
        engine.onInteractionGlowHexChanged = { hex in
            glowEvents.append(hex)
        }

        // First sync while playing starts dancing immediately (no fade-in delay).
        engine.syncMood(.dancing, accentHex: "#FA233B")
        XCTAssertEqual(engine.mood, .dancing)
        XCTAssertEqual(engine.dancingLevel, 1.0, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(engine.blush, 0.5)

        // Clicks 1 and 2 enter winking state with orange-gold spark glow.
        engine.slap(at: 100.0)
        XCTAssertTrue(engine.isWinking)
        XCTAssertFalse(engine.isDizzy)
        XCTAssertEqual(glowEvents.last ?? nil, "#FFB81C")

        engine.slap(at: 100.3)
        XCTAssertTrue(engine.isWinking)
        XCTAssertFalse(engine.isDizzy)

        // Click 3 within 1.7s triggers dizzy state with pink glow and 3D roll.
        engine.slap(at: 100.6)
        XCTAssertTrue(engine.isDizzy)
        XCTAssertFalse(engine.isWinking)
        XCTAssertEqual(glowEvents.last ?? nil, "#F472B6")

        // Mid-dizzy roll spins eyes cleanly with finite projections.
        var now = 100.6
        while now < 101.25 {
            now += 1.0 / 60.0
            engine.update(dt: 1.0 / 60.0, now: now)
        }
        XCTAssertTrue(engine.isDizzy)
        XCTAssertGreaterThan(engine.roll, 0)
        let rolledEyes = NotchMascotEngine.projectEyes(
            radius: 14,
            yaw: engine.yaw,
            pitch: engine.pitch,
            roll: engine.roll
        )
        XCTAssertEqual(rolledEyes.count, 2)
        for eye in rolledEyes {
            XCTAssertTrue(eye.x.isFinite && eye.y.isFinite)
            XCTAssertTrue(eye.scaleX.isFinite && eye.scaleY.isFinite)
        }

        // Advance past dizzy recovery (100.6 + 3.3 = 103.9s).
        while now < 103.95 {
            now += 1.0 / 60.0
            engine.update(dt: 1.0 / 60.0, now: now)
        }
        XCTAssertFalse(engine.isDizzy)
        XCTAssertEqual(engine.roll, 0, accuracy: 0.0001)
        XCTAssertNil(glowEvents.last!)

        // Resumes dancing smoothly after recovery.
        while now < 104.25 {
            now += 1.0 / 60.0
            engine.update(dt: 1.0 / 60.0, now: now)
        }
        XCTAssertGreaterThan(engine.dancingLevel, 0.9)

        // Slow clicks (> 1.7s apart) stay winking and never trigger dizzy.
        let slowEngine = NotchMascotEngine()
        slowEngine.slap(at: 200.0)
        slowEngine.slap(at: 202.0)
        slowEngine.slap(at: 204.0)
        XCTAssertFalse(slowEngine.isDizzy)
        XCTAssertTrue(slowEngine.isWinking)
    }

    @MainActor
    func testNotchMascotCustomAppearanceGlowAndTriggers() {
        XCTAssertEqual(AppState().mascotAppearance, .default)

        let engine = NotchMascotEngine()
        var glowEvents: [String?] = []
        engine.onInteractionGlowHexChanged = { hex in
            glowEvents.append(hex)
        }

        let cyber = MascotColorPreset.cyberNeon.appearance
        engine.setAppearance(cyber)
        XCTAssertEqual(engine.appearance, cyber)

        engine.triggerWink(at: 100.0)
        XCTAssertTrue(engine.isWinking)
        XCTAssertFalse(engine.isDizzy)
        XCTAssertEqual(glowEvents.last ?? nil, cyber.sparkHex)

        engine.triggerDizzy(at: 101.0)
        XCTAssertTrue(engine.isDizzy)
        XCTAssertFalse(engine.isWinking)
        XCTAssertEqual(glowEvents.last ?? nil, cyber.dizzyAccentHex)

        engine.update(dt: 1.0 / 60.0, now: 101.1)
        XCTAssertGreaterThan(engine.roll, 0)
    }

    @MainActor
    func testNotchMascotDancingColorsContrastAndNoHarshRed() {
        let black = NotchMascotRGB(r: 0, g: 0, b: 0)

        // Apple Music & YouTube Music reds must remap cleanly away from harsh red.
        for redHex in ["#FA233B", "#FF0000"] {
            let refined = NotchMascotEngine.refinedDancingMediaAccent(from: redHex)
            XCTAssertNotNil(refined)
            if let refined = refined {
                let (h, _, _) = NotchMascotEngine.rgbToHSB(refined)
                XCTAssertFalse(
                    NotchMascotEngine.isHarshRedHue(h),
                    "Expected \(redHex) to remap away from harsh red hue, got h=\(h)"
                )
            }
        }

        // Light body (Arctic Frost) stays unstained while dancing and keeps crisp eye contrast.
        let frostDancing = NotchMascotEngine.resolveDancingColors(
            appearance: MascotColorPreset.arcticFrost.appearance,
            mediaAccentHex: "#FA233B"
        )
        XCTAssertEqual(frostDancing.bodyTintStrength, 0, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(
            NotchMascotEngine.contrastRatio(frostDancing.leftEye, frostDancing.effectiveBody),
            4.5
        )

        var testAppearances = MascotColorPreset.allCases.map(\.appearance)
        testAppearances.append(contentsOf: [
            MascotAppearance(bodyTopHex: "#FFFFFF", bodyBottomHex: "#FFFFFF", rimHex: "#FFFFFF", glowHex: "#FFFFFF", leftEyeHex: "#FFFFFF", rightEyeHex: "#FFFFFF", mouthHex: "#FFFFFF"),
            MascotAppearance(bodyTopHex: "#000000", bodyBottomHex: "#000000", rimHex: "#000000", glowHex: "#000000", leftEyeHex: "#000000", rightEyeHex: "#000000", mouthHex: "#000000"),
            MascotAppearance(bodyTopHex: "#FF0000", bodyBottomHex: "#CC0000", rimHex: "#FF0000", glowHex: "#FF0000", leftEyeHex: "#FF0000", rightEyeHex: "#FF0000", mouthHex: "#FF0000"),
            MascotAppearance(bodyTopHex: "#00FF66", bodyBottomHex: "#00CC55", rimHex: "#00FF66", glowHex: "#00FF66", leftEyeHex: "#00FF66", rightEyeHex: "#00FF66", mouthHex: "#00FF66"),
            MascotAppearance(bodyTopHex: "#FFEE00", bodyBottomHex: "#FFD500", rimHex: "#FFEE00", glowHex: "#FFEE00", leftEyeHex: "#FFEE00", rightEyeHex: "#FFEE00", mouthHex: "#FFEE00")
        ])

        let mediaHexOptions: [String?] = [nil, "#FA233B", "#1DB954", "#FF0000"]
        for baseAppearance in testAppearances {
            for syncMedia in [true, false] {
                var appearance = baseAppearance
                appearance.useMediaAccentWhenPlaying = syncMedia
                for mediaHex in mediaHexOptions {
                    let colors = NotchMascotEngine.resolveDancingColors(
                        appearance: appearance,
                        mediaAccentHex: mediaHex
                    )
                    XCTAssertGreaterThanOrEqual(
                        NotchMascotEngine.contrastRatio(colors.leftEye, colors.effectiveBody),
                        4.45
                    )
                    XCTAssertGreaterThanOrEqual(
                        NotchMascotEngine.contrastRatio(colors.rightEye, colors.effectiveBody),
                        4.45
                    )
                    XCTAssertGreaterThanOrEqual(
                        NotchMascotEngine.contrastRatio(colors.mouth, colors.effectiveBody),
                        4.45
                    )
                    XCTAssertGreaterThanOrEqual(
                        NotchMascotEngine.contrastRatio(colors.rimBottom, black),
                        4.45
                    )
                }
            }
        }
    }
}
