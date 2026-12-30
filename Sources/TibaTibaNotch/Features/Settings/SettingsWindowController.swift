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
        if targetWindow.isMiniaturized {
            targetWindow.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        targetWindow.makeKeyAndOrderFront(nil)

        if switchedToRegular {
            DispatchQueue.main.async { [weak targetWindow] in
                guard let window = targetWindow, window.isVisible else { return }
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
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
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "Tiba Tiba Notch Settings"
        newWindow.titleVisibility = .hidden
        newWindow.titlebarAppearsTransparent = true
        newWindow.isMovableByWindowBackground = true
        newWindow.appearance = NSAppearance(named: .darkAqua)
        newWindow.backgroundColor = NSColor(srgbRed: 0.071, green: 0.078, blue: 0.098, alpha: 1.0)
        newWindow.contentViewController = hostingController
        newWindow.setContentSize(NSSize(width: 1080, height: 660))
        newWindow.contentMinSize = NSSize(width: 720, height: 520)
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self
        newWindow.center()

        self.window = newWindow
        return newWindow
    }
}
