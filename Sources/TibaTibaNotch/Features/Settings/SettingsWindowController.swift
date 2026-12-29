import AppKit
import SwiftUI

@MainActor
public final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let settingsStore: SettingsStore
    private let queueManager: AgentQueueManager
    private let hookInstaller: HookInstallerService
    private let mediaManager: MediaControllerManager
    private let discordWebManager: DiscordWebViewManager
    private let discordManager: DiscordRPCManager
    private let converterManager: ConverterManager
    private let updateChecker: UpdateCheckerService
    private let navigation = SettingsNavigationModel()

    private var hasPositionedOnce = false

    public init(
        settingsStore: SettingsStore,
        queueManager: AgentQueueManager,
        hookInstaller: HookInstallerService,
        mediaManager: MediaControllerManager,
        discordWebManager: DiscordWebViewManager,
        discordManager: DiscordRPCManager,
        converterManager: ConverterManager,
        updateChecker: UpdateCheckerService
    ) {
        self.settingsStore = settingsStore
        self.queueManager = queueManager
        self.hookInstaller = hookInstaller
        self.mediaManager = mediaManager
        self.discordWebManager = discordWebManager
        self.discordManager = discordManager
        self.converterManager = converterManager
        self.updateChecker = updateChecker
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showWindow() {
        let switchedToRegular =
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && NSApp.activationPolicy() != .regular
        setActivationPolicyIfAllowed(.regular)

        let targetWindow = ensureWindow()
        if !hasPositionedOnce {
            targetWindow.center()
            hasPositionedOnce = true
        }
        if targetWindow.isMiniaturized {
            targetWindow.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        targetWindow.makeKeyAndOrderFront(nil)

        if switchedToRegular {
            DispatchQueue.main.async { [weak targetWindow] in
                NSApp.activate(ignoringOtherApps: true)
                targetWindow?.makeKeyAndOrderFront(nil)
            }
        }
    }

    public func selectTab(_ tab: SettingsTab) {
        navigation.selectedTab = tab
        showWindow()
    }

    public func windowWillClose(_ notification: Notification) {
        setActivationPolicyIfAllowed(.accessory)
    }

    private func setActivationPolicyIfAllowed(_ policy: NSApplication.ActivationPolicy) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let rootView = SettingsRootView(
            navigation: navigation,
            settingsStore: settingsStore,
            queueManager: queueManager,
            hookInstaller: hookInstaller,
            mediaManager: mediaManager,
            discordWebManager: discordWebManager,
            discordManager: discordManager,
            converterManager: converterManager,
            updateChecker: updateChecker
        )

        let hostingController = NSHostingController(rootView: rootView)
        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "Tiba Tiba Notch Settings"
        newWindow.contentViewController = hostingController
        newWindow.setContentSize(NSSize(width: 680, height: 480))
        newWindow.contentMinSize = NSSize(width: 620, height: 440)
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self
        newWindow.center()
        hasPositionedOnce = true

        self.window = newWindow
        return newWindow
    }
}
