import AppKit
import Combine
import SwiftUI

@MainActor
public final class NotchWindowController: NSWindowController {
    public let panel: NotchPanel

    private let appState: AppState
    private let settingsStore: SettingsStore
    private let hostingView: NSHostingView<AnyView>

    private var cancellables: Set<AnyCancellable> = []
    private var globalMonitors: [Any] = []
    private var localMonitors: [Any] = []

    private var hoverEnterTask: Task<Void, Never>?
    private var hoverExitTask: Task<Void, Never>?
    private var dropExitTask: Task<Void, Never>?
    private var fullscreenRefreshTask: Task<Void, Never>?

    private var lastScreenIdentifier: String?
    private var cachedScreenFrame: NSRect = .zero
    private var cachedSafeAreaTop: CGFloat = 0
    private var cachedPrimaryScreenHeight: CGFloat = 0
    private var cachedDropTriggerZone: NSRect = .zero
    private var cachedIsFullscreen: Bool = false
    private var cachedDisplayPreference: DisplayPreference
    private var cachedFullscreenBehavior: FullscreenBehavior
    private var lastMouseMoveTime: CFAbsoluteTime = 0
    private var lastDragCheckTime: CFAbsoluteTime = 0

    private let monitorState = EventMonitorState()

    private var isManuallyHidden: Bool = false
    private var isDraggingFiles: Bool = false
    private var baselineDragChangeCount: Int
    private var mouseDownStartedInsidePanel: Bool = false
    private var cachedDragChangeCount: Int = -1
    private var cachedDragHasFileURLs: Bool = false
    private var isTornDown: Bool = false

    public static func shouldActivateFileDropZone(
        startedInsidePanel: Bool,
        currentDragChangeCount: Int,
        baselineDragChangeCount: Int,
        pasteboardHasFileURLs: Bool
    ) -> Bool {
        !startedInsidePanel && currentDragChangeCount != baselineDragChangeCount && pasteboardHasFileURLs
    }

    public static func shouldAutoExpandOnHover(for state: NotchState) -> Bool {
        state == .idle
    }

    private static let hoverExitGraceMs: UInt64 = 220
    private static let dropFinishGraceMs: UInt64 = 180
    private static let fullscreenRefreshDebounceNs: UInt64 = 120_000_000
    private static let mouseMoveThrottleInterval: CFAbsoluteTime = 0.035
    private static let dragCheckThrottleInterval: CFAbsoluteTime = 0.05
    private static let mouseTopBandMargin: CGFloat = 64
    private static let dragTopBandMargin: CGFloat = 40
    private static let legacyFilenamesPasteboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    public init(
        appState: AppState,
        settingsStore: SettingsStore,
        rootView: AnyView
    ) {
        self.appState = appState
        self.settingsStore = settingsStore
        self.cachedDisplayPreference = settingsStore.settings.displayPreference
        self.cachedFullscreenBehavior = settingsStore.settings.fullscreenBehavior
        self.baselineDragChangeCount = NSPasteboard(name: .drag).changeCount

        let initialScreen = NotchGeometry.resolveScreen(
            preference: settingsStore.settings.displayPreference,
            screens: NSScreen.screens,
            mouseLocation: NSEvent.mouseLocation
        )
        let initialFrame: NSRect
        if let screen = initialScreen {
            Self.syncPhysicalNotchMetrics(from: screen, into: appState)
            initialFrame = NotchGeometry.panelFrame(
                for: appState.notchState,
                on: screen,
                hasIdleActivity: appState.hasIdleActivity
            )
            self.lastScreenIdentifier = NotchGeometry.screenIdentifier(for: screen)
        } else {
            let size = appState.notchState.referenceSize
            initialFrame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
            self.lastScreenIdentifier = nil
        }

        let createdPanel = NotchPanel(contentRect: initialFrame)
        let containerView = NSView(frame: NSRect(origin: .zero, size: initialFrame.size))
        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor.clear.cgColor
        containerView.autoresizesSubviews = true

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = containerView.bounds
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        containerView.addSubview(hosting)

        createdPanel.contentView = containerView
        self.panel = createdPanel
        self.hostingView = hosting

        super.init(window: createdPanel)

        if let screen = initialScreen {
            updateCachedScreenMetrics(from: screen)
        } else {
            syncMonitorState()
        }

        bindSubscriptions()
        installEventMonitors()
        updateVisibilityAndPosition(animated: false)
        scheduleFullscreenRefresh(immediate: true)
    }

    public convenience init<Content: View>(
        appState: AppState,
        settingsStore: SettingsStore,
        @ViewBuilder rootView: () -> Content
    ) {
        self.init(
            appState: appState,
            settingsStore: settingsStore,
            rootView: AnyView(rootView())
        )
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showNotch() {
        guard !isTornDown else { return }
        isManuallyHidden = false
        syncMonitorState()
        updateVisibilityAndPosition(animated: false)
    }

    public func hideNotch() {
        guard !isTornDown else { return }
        isManuallyHidden = true
        syncMonitorState()
        cancelHoverTasks()
        panel.orderOut(nil)
    }

    public func reposition(animated: Bool = true) {
        guard !isTornDown else { return }
        guard let screen = currentTargetScreen() else { return }
        reposition(on: screen, animated: animated)
    }

    private func reposition(on screen: NSScreen, animated: Bool) {
        let targetIdentifier = NotchGeometry.screenIdentifier(for: screen)
        let screenChanged = (lastScreenIdentifier != nil && lastScreenIdentifier != targetIdentifier)
        lastScreenIdentifier = targetIdentifier

        updateCachedScreenMetrics(from: screen)
        Self.syncPhysicalNotchMetrics(from: screen, into: appState)
        let targetFrame = NotchGeometry.panelFrame(
            for: appState.notchState,
            on: screen,
            hasIdleActivity: appState.hasIdleActivity
        )
        applyPanelFrame(targetFrame, animated: animated && !screenChanged)
    }

    public func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        syncMonitorState()

        cancelHoverTasks()
        dropExitTask?.cancel()
        dropExitTask = nil
        fullscreenRefreshTask?.cancel()
        fullscreenRefreshTask = nil

        cancellables.removeAll()

        for monitor in globalMonitors {
            NSEvent.removeMonitor(monitor)
        }
        globalMonitors.removeAll()

        for monitor in localMonitors {
            NSEvent.removeMonitor(monitor)
        }
        localMonitors.removeAll()

        panel.allowsKeyInput = false
        panel.orderOut(nil)
        panel.close()
    }

    // MARK: - Combine Subscriptions

    private func bindSubscriptions() {
        appState.$notchState
            .receive(on: RunLoop.main)
            .sink { [weak self] newState in
                guard let self = self else { return }
                if !Self.shouldAutoExpandOnHover(for: newState) {
                    self.hoverEnterTask?.cancel()
                    self.hoverEnterTask = nil
                }
                self.panel.allowsKeyInput = newState.isExpanded || self.appState.isTextInputActive
                if !newState.isExpanded && !self.appState.isTextInputActive && self.panel.isKeyWindow {
                    self.panel.resignKey()
                }
                self.syncMonitorState()
                self.updateVisibilityAndPosition(animated: true)
            }
            .store(in: &cancellables)

        appState.$isTextInputActive
            .receive(on: RunLoop.main)
            .sink { [weak self] isActive in
                self?.handleTextInputActiveChanged(isActive)
            }
            .store(in: &cancellables)

        Publishers.CombineLatest3(
            appState.$pendingAgentCount,
            appState.$isMediaPlaying,
            appState.$discordUnreadCount
        )
        .map { $0 > 0 || $1 || $2 > 0 }
        .removeDuplicates()
        .dropFirst()
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            guard let self = self, self.appState.notchState == .idle else { return }
            self.updateVisibilityAndPosition(animated: true)
        }
        .store(in: &cancellables)

        let layoutSettingsPublisher = settingsStore.$settings
            .map { (settings: AppSettings) -> (DisplayPreference, FullscreenBehavior) in
                (settings.displayPreference, settings.fullscreenBehavior)
            }
        let deduplicatedLayoutPublisher = layoutSettingsPublisher
            .removeDuplicates { (lhs: (DisplayPreference, FullscreenBehavior), rhs: (DisplayPreference, FullscreenBehavior)) -> Bool in
                lhs.0 == rhs.0 && lhs.1 == rhs.1
            }
        deduplicatedLayoutPublisher
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] pair in
                self?.handleDisplayOrFullscreenSettingChanged(
                    displayPreference: pair.0,
                    fullscreenBehavior: pair.1
                )
            }
            .store(in: &cancellables)

        NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.updateVisibilityAndPosition(animated: false)
                self.scheduleFullscreenRefresh(immediate: false)
            }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.scheduleFullscreenRefresh(immediate: false)
            }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.scheduleFullscreenRefresh(immediate: false)
            }
            .store(in: &cancellables)
    }

    private func handleDisplayOrFullscreenSettingChanged(
        displayPreference: DisplayPreference,
        fullscreenBehavior: FullscreenBehavior
    ) {
        guard !isTornDown else { return }
        let displayChanged = cachedDisplayPreference != displayPreference
        cachedDisplayPreference = displayPreference
        cachedFullscreenBehavior = fullscreenBehavior
        syncMonitorState()
        updateVisibilityAndPosition(animated: true)
        if displayChanged {
            scheduleFullscreenRefresh(immediate: true)
        }
    }

    private func handleTextInputActiveChanged(_ isActive: Bool) {
        guard !isTornDown else { return }
        if isActive {
            hoverExitTask?.cancel()
            hoverExitTask = nil
            panel.allowsKeyInput = true
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.allowsKeyInput = appState.notchState.isExpanded
            if panel.isKeyWindow {
                panel.resignKey()
            }
        }
    }

    // MARK: - Fullscreen & Frame Management

    private static func syncPhysicalNotchMetrics(from screen: NSScreen, into appState: AppState) {
        let metrics = NotchGeometry.metrics(for: screen)
        let targetWidth = metrics.hasPhysicalNotch ? metrics.notchWidth : 0
        let targetHeight = metrics.hasPhysicalNotch ? metrics.notchHeight : 0

        if appState.hasPhysicalNotch != metrics.hasPhysicalNotch {
            appState.hasPhysicalNotch = metrics.hasPhysicalNotch
        }
        if appState.physicalNotchWidth != targetWidth {
            appState.physicalNotchWidth = targetWidth
        }
        if appState.physicalNotchHeight != targetHeight {
            appState.physicalNotchHeight = targetHeight
        }
    }

    private func currentTargetScreen() -> NSScreen? {
        NotchGeometry.resolveScreen(
            preference: cachedDisplayPreference,
            screens: NSScreen.screens,
            mouseLocation: NSEvent.mouseLocation
        )
    }

    private func updateCachedScreenMetrics(from screen: NSScreen) {
        let metrics = NotchGeometry.metrics(for: screen)
        cachedScreenFrame = metrics.screenFrame
        cachedSafeAreaTop = metrics.safeAreaTop
        cachedPrimaryScreenHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? metrics.screenFrame.height
        cachedDropTriggerZone = NotchGeometry.dropTriggerZone(metrics: metrics)
        syncMonitorState()
    }

    private func syncMonitorState() {
        monitorState.update(
            isExpanded: appState.notchState.isExpanded,
            isDropZone: appState.notchState == .dropZone,
            isDraggingFiles: isDraggingFiles,
            tracksMouseScreen: cachedDisplayPreference == .mouseScreen,
            isManuallyHidden: isManuallyHidden,
            isTornDown: isTornDown,
            screenMaxY: cachedScreenFrame.maxY,
            dropMinY: cachedDropTriggerZone.minY
        )
    }

    private func scheduleFullscreenRefresh(immediate: Bool = false) {
        guard !isTornDown else { return }
        fullscreenRefreshTask?.cancel()
        fullscreenRefreshTask = Task { @MainActor [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: Self.fullscreenRefreshDebounceNs)
            }
            guard !Task.isCancelled, let self = self, !self.isTornDown else { return }

            if self.cachedScreenFrame == .zero, let screen = self.currentTargetScreen() {
                self.updateCachedScreenMetrics(from: screen)
            }
            guard self.cachedScreenFrame != .zero else { return }

            let screenFrame = self.cachedScreenFrame
            let safeAreaTop = self.cachedSafeAreaTop
            let primaryScreenHeight = self.cachedPrimaryScreenHeight
            let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            let selfPID = ProcessInfo.processInfo.processIdentifier

            let isFullscreen = await Task.detached(priority: .utility) {
                NotchGeometry.isFullscreenActive(
                    screenFrame: screenFrame,
                    safeAreaTop: safeAreaTop,
                    primaryScreenHeight: primaryScreenHeight,
                    frontmostPID: frontmostPID,
                    selfPID: selfPID
                )
            }.value

            guard !Task.isCancelled, !self.isTornDown else { return }
            self.fullscreenRefreshTask = nil

            if self.cachedIsFullscreen != isFullscreen {
                self.cachedIsFullscreen = isFullscreen
                self.updateVisibilityAndPosition(animated: false)
            }
        }
    }

    private func isFullscreenSuppressed() -> Bool {
        guard cachedIsFullscreen else { return false }

        switch cachedFullscreenBehavior {
        case .show:
            return false
        case .compactOnly:
            return appState.notchState != .compactPill && appState.notchState != .dropZone
        case .hide:
            return true
        }
    }

    private func updateVisibilityAndPosition(animated: Bool) {
        guard !isTornDown else { return }
        guard !isManuallyHidden else {
            panel.orderOut(nil)
            return
        }
        guard let screen = currentTargetScreen() else {
            panel.orderOut(nil)
            return
        }

        updateCachedScreenMetrics(from: screen)
        let isFullscreen = cachedIsFullscreen
        let behavior = cachedFullscreenBehavior

        if isFullscreen && behavior == .hide {
            cancelHoverTasks()
            if appState.notchState.isExpanded {
                appState.collapse()
            }
            syncMonitorState()
            panel.orderOut(nil)
            return
        }

        if isFullscreen && behavior == .compactOnly {
            if appState.notchState.isExpanded && !appState.isTextInputActive {
                appState.collapse()
            }
            if appState.notchState == .idle {
                syncMonitorState()
                panel.orderOut(nil)
                return
            }
        }

        reposition(on: screen, animated: animated)

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func applyPanelFrame(_ targetFrame: NSRect, animated: Bool) {
        let currentFrame = panel.frame
        if abs(currentFrame.origin.x - targetFrame.origin.x) < 0.5 &&
            abs(currentFrame.origin.y - targetFrame.origin.y) < 0.5 &&
            abs(currentFrame.size.width - targetFrame.size.width) < 0.5 &&
            abs(currentFrame.size.height - targetFrame.size.height) < 0.5 {
            return
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.allowsImplicitAnimation = true
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true, animate: false)
        }
    }

    // MARK: - Event Monitoring

    private func installEventMonitors() {
        let monitorState = self.monitorState
        let moveThrottle = Self.mouseMoveThrottleInterval
        let dragThrottle = Self.dragCheckThrottleInterval
        let moveMargin = Self.mouseTopBandMargin
        let dragMargin = Self.dragTopBandMargin

        if let moveGlobal = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] _ in
            let now = CFAbsoluteTimeGetCurrent()
            guard monitorState.shouldDispatchMouseMove(
                now: now,
                throttleInterval: moveThrottle,
                topBandMargin: moveMargin,
                mouseY: { NSEvent.mouseLocation.y }
            ) else {
                return
            }
            Task { @MainActor [weak self] in
                self?.handleMouseMoved(at: now)
            }
        }) {
            globalMonitors.append(moveGlobal)
        }

        if let moveLocal = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] event in
            let now = CFAbsoluteTimeGetCurrent()
            if monitorState.shouldDispatchMouseMove(
                now: now,
                throttleInterval: moveThrottle,
                topBandMargin: moveMargin,
                mouseY: { NSEvent.mouseLocation.y }
            ) {
                self?.handleMouseMoved(at: now)
            }
            return event
        }) {
            localMonitors.append(moveLocal)
        }

        let clickMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let clickGlobal = NSEvent.addGlobalMonitorForEvents(matching: clickMask, handler: { [weak self] event in
            let isLeftMouseDown = event.type == .leftMouseDown
            Task { @MainActor [weak self] in
                self?.handleMouseDown(isLeftMouseDown: isLeftMouseDown)
            }
        }) {
            globalMonitors.append(clickGlobal)
        }

        if let clickLocal = NSEvent.addLocalMonitorForEvents(matching: clickMask, handler: { [weak self] event in
            self?.handleMouseDown(isLeftMouseDown: event.type == .leftMouseDown)
            return event
        }) {
            localMonitors.append(clickLocal)
        }

        if let dragGlobal = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged], handler: { [weak self] _ in
            let now = CFAbsoluteTimeGetCurrent()
            guard monitorState.shouldDispatchMouseDrag(
                now: now,
                throttleInterval: dragThrottle,
                topBandMargin: dragMargin,
                mouseY: { NSEvent.mouseLocation.y }
            ) else {
                return
            }
            Task { @MainActor [weak self] in
                self?.handleLeftMouseDragged(at: now)
            }
        }) {
            globalMonitors.append(dragGlobal)
        }

        if let upGlobal = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleLeftMouseUp()
            }
        }) {
            globalMonitors.append(upGlobal)
        }

        if let upLocal = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] event in
            self?.handleLeftMouseUp()
            return event
        }) {
            localMonitors.append(upLocal)
        }
    }

    private func handleMouseMoved(at timestamp: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        guard !isTornDown, !isManuallyHidden else { return }
        lastMouseMoveTime = timestamp
        let mouseLocation = NSEvent.mouseLocation

        if cachedDisplayPreference == .mouseScreen && !appState.notchState.isExpanded {
            if cachedScreenFrame == .zero || !Self.containsPointInclusively(cachedScreenFrame, mouseLocation) {
                if let targetScreen = currentTargetScreen() {
                    let targetID = NotchGeometry.screenIdentifier(for: targetScreen)
                    if targetID != lastScreenIdentifier {
                        updateVisibilityAndPosition(animated: false)
                        scheduleFullscreenRefresh(immediate: true)
                    } else {
                        updateCachedScreenMetrics(from: targetScreen)
                    }
                }
            }
        }

        guard !isDraggingFiles, appState.notchState != .dropZone else { return }
        guard cachedScreenFrame != .zero else { return }

        if isFullscreenSuppressed() {
            cancelHoverTasks()
            return
        }

        let isInside = isMouseInsideActiveHitRect(mouseLocation)

        if isInside {
            hoverExitTask?.cancel()
            hoverExitTask = nil

            if appState.notchState == .compactPill {
                hoverEnterTask?.cancel()
                hoverEnterTask = nil
            }

            if Self.shouldAutoExpandOnHover(for: appState.notchState) && hoverEnterTask == nil {
                let delayMs = max(0, settingsStore.settings.hoverDelayMs)
                hoverEnterTask = Task { @MainActor [weak self] in
                    if delayMs > 0 {
                        let nanos = UInt64(delayMs) * 1_000_000
                        try? await Task.sleep(nanoseconds: nanos)
                    }
                    guard !Task.isCancelled, let self = self else { return }
                    self.hoverEnterTask = nil
                    guard !self.isTornDown,
                          !self.isManuallyHidden,
                          !self.isDraggingFiles,
                          Self.shouldAutoExpandOnHover(for: self.appState.notchState),
                          !self.isFullscreenSuppressed(),
                          self.isMouseInsideActiveHitRect(NSEvent.mouseLocation) else {
                        return
                    }

                    self.appState.expand()
                }
            }
        } else {
            hoverEnterTask?.cancel()
            hoverEnterTask = nil

            if appState.notchState.isExpanded && !appState.isTextInputActive && hoverExitTask == nil {
                hoverExitTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: Self.hoverExitGraceMs * 1_000_000)
                    guard !Task.isCancelled, let self = self else { return }
                    self.hoverExitTask = nil
                    guard !self.isTornDown,
                          self.appState.notchState.isExpanded,
                          !self.appState.isTextInputActive,
                          !self.isDraggingFiles,
                          !self.isMouseInsideActiveHitRect(NSEvent.mouseLocation) else {
                        return
                    }
                    self.appState.collapse()
                }
            }
        }
    }

    private func handleMouseDown(isLeftMouseDown: Bool) {
        guard !isTornDown else { return }
        let mouseLocation = NSEvent.mouseLocation
        let startedInsidePanel = panel.frame.contains(mouseLocation)

        if isLeftMouseDown {
            baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
            mouseDownStartedInsidePanel = startedInsidePanel
            if isDraggingFiles {
                isDraggingFiles = false
                syncMonitorState()
            }
        }

        if !startedInsidePanel {
            hoverEnterTask?.cancel()
            hoverEnterTask = nil

            if appState.isTextInputActive {
                appState.isTextInputActive = false
                panel.allowsKeyInput = false
                if panel.isKeyWindow {
                    panel.resignKey()
                }
            }

            if appState.notchState.isExpanded {
                appState.collapse()
            }
        }
    }

    private func handleLeftMouseDragged(at timestamp: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        guard !isTornDown, !isManuallyHidden else { return }
        lastDragCheckTime = timestamp

        let mouseLocation = NSEvent.mouseLocation
        if !isDraggingFiles && appState.notchState != .dropZone &&
            cachedDropTriggerZone != .zero &&
            mouseLocation.y < cachedDropTriggerZone.minY - Self.dragTopBandMargin {
            return
        }

        if !isDraggingFiles && appState.notchState != .dropZone {
            let pasteboard = NSPasteboard(name: .drag)
            let currentChangeCount = pasteboard.changeCount
            let shouldCheckContents = !mouseDownStartedInsidePanel && currentChangeCount != baselineDragChangeCount
            let hasFileURLs = shouldCheckContents
                ? dragPasteboardHasFileURLs(pasteboard: pasteboard, changeCount: currentChangeCount)
                : false
            guard Self.shouldActivateFileDropZone(
                startedInsidePanel: mouseDownStartedInsidePanel,
                currentDragChangeCount: currentChangeCount,
                baselineDragChangeCount: baselineDragChangeCount,
                pasteboardHasFileURLs: hasFileURLs
            ) else {
                return
            }
        }
        guard cachedScreenFrame != .zero else { return }

        if cachedIsFullscreen && cachedFullscreenBehavior == .hide {
            return
        }

        if !isDraggingFiles {
            isDraggingFiles = true
            syncMonitorState()
        }
        dropExitTask?.cancel()
        dropExitTask = nil

        let triggerZone = cachedDropTriggerZone
        let insideDropArea = triggerZone.contains(mouseLocation) ||
            (appState.notchState == .dropZone && panel.frame.insetBy(dx: -24, dy: -24).contains(mouseLocation))

        if insideDropArea {
            cancelHoverTasks()
            if appState.notchState != .dropZone {
                appState.enterDropZone()
            }
        } else if appState.notchState == .dropZone {
            appState.exitDropZone()
        }
    }

    private func handleLeftMouseUp() {
        guard !isTornDown else { return }
        let wasDragging = isDraggingFiles
        isDraggingFiles = false
        baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
        mouseDownStartedInsidePanel = false
        syncMonitorState()

        guard wasDragging || appState.notchState == .dropZone else { return }
        dropExitTask?.cancel()
        dropExitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.dropFinishGraceMs * 1_000_000)
            guard !Task.isCancelled, let self = self else { return }
            self.dropExitTask = nil
            if self.appState.notchState == .dropZone {
                self.appState.exitDropZone()
            }
        }
    }

    private func dragPasteboardHasFileURLs(pasteboard: NSPasteboard, changeCount: Int) -> Bool {
        if changeCount == cachedDragChangeCount {
            return cachedDragHasFileURLs
        }

        cachedDragChangeCount = changeCount
        let types = pasteboard.types ?? []
        let hasFileType = types.contains(.fileURL) || types.contains(Self.legacyFilenamesPasteboardType)
        let canReadFileURL = pasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )
        cachedDragHasFileURLs = hasFileType || canReadFileURL
        return cachedDragHasFileURLs
    }

    private func isMouseInsideActiveHitRect(_ point: NSPoint) -> Bool {
        let frame = panel.frame
        guard frame.width > 0 && frame.height > 0 else { return false }

        if appState.notchState.isExpanded {
            return frame.contains(point)
        } else {
            let hitRect = NSRect(
                x: frame.minX - 4,
                y: frame.minY - 2,
                width: frame.width + 8,
                height: frame.height + 2
            )
            return hitRect.contains(point)
        }
    }

    private func cancelHoverTasks() {
        hoverEnterTask?.cancel()
        hoverEnterTask = nil
        hoverExitTask?.cancel()
        hoverExitTask = nil
    }

    private static func containsPointInclusively(_ rect: NSRect, _ point: NSPoint) -> Bool {
        point.x >= rect.minX &&
        point.x <= rect.maxX &&
        point.y >= rect.minY &&
        point.y <= rect.maxY
    }
}

private final class EventMonitorState: @unchecked Sendable {
    private let lock = NSLock()
    private var lastMoveTime: CFAbsoluteTime = 0
    private var lastDragTime: CFAbsoluteTime = 0
    private var isExpanded: Bool = false
    private var isDropZone: Bool = false
    private var isDraggingFiles: Bool = false
    private var tracksMouseScreen: Bool = false
    private var isManuallyHidden: Bool = false
    private var isTornDown: Bool = false
    private var screenMaxY: CGFloat = 0
    private var dropMinY: CGFloat = 0

    func update(
        isExpanded: Bool,
        isDropZone: Bool,
        isDraggingFiles: Bool,
        tracksMouseScreen: Bool,
        isManuallyHidden: Bool,
        isTornDown: Bool,
        screenMaxY: CGFloat,
        dropMinY: CGFloat
    ) {
        lock.lock()
        self.isExpanded = isExpanded
        self.isDropZone = isDropZone
        self.isDraggingFiles = isDraggingFiles
        self.tracksMouseScreen = tracksMouseScreen
        self.isManuallyHidden = isManuallyHidden
        self.isTornDown = isTornDown
        self.screenMaxY = screenMaxY
        self.dropMinY = dropMinY
        lock.unlock()
    }

    func shouldDispatchMouseMove(
        now: CFAbsoluteTime,
        throttleInterval: CFAbsoluteTime,
        topBandMargin: CGFloat,
        mouseY: () -> CGFloat
    ) -> Bool {
        lock.lock()
        guard !isTornDown, !isManuallyHidden, now - lastMoveTime >= throttleInterval else {
            lock.unlock()
            return false
        }
        let shouldCheckTopBand = !isExpanded && !tracksMouseScreen && screenMaxY > 0
        let thresholdY = screenMaxY - topBandMargin
        lastMoveTime = now
        lock.unlock()

        if shouldCheckTopBand && mouseY() < thresholdY {
            return false
        }
        return true
    }

    func shouldDispatchMouseDrag(
        now: CFAbsoluteTime,
        throttleInterval: CFAbsoluteTime,
        topBandMargin: CGFloat,
        mouseY: () -> CGFloat
    ) -> Bool {
        lock.lock()
        guard !isTornDown, !isManuallyHidden, now - lastDragTime >= throttleInterval else {
            lock.unlock()
            return false
        }
        let shouldCheckDragBand = !isDraggingFiles && !isDropZone && dropMinY > 0
        let thresholdY = dropMinY - topBandMargin
        lastDragTime = now
        lock.unlock()

        if shouldCheckDragBand && mouseY() < thresholdY {
            return false
        }
        return true
    }
}
