import AppKit
import CoreGraphics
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
        XCTAssertEqual(idleFrame.width, 276, accuracy: 0.001)
        XCTAssertEqual(idleFrame.height, 37, accuracy: 0.001)
        XCTAssertEqual(idleFrame.maxY, 982, accuracy: 0.001)
        XCTAssertEqual(idleFrame.midX, screenFrame.midX, accuracy: 0.5)

        let idleActiveFrame = NotchGeometry.panelFrame(for: .idle, metrics: metrics, hasIdleActivity: true)
        XCTAssertEqual(idleActiveFrame.width, 308, accuracy: 0.001)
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
}
