import Combine
import Foundation
import SwiftUI

@MainActor
public final class DependencyContainer {
    public let settingsStore: SettingsStore
    public let appState: AppState
    public let globalHotkeyManager: GlobalHotkeyManager
    public let hookServer: LocalHookServer
    public let agentQueueManager: AgentQueueManager
    public let hookInstaller: HookInstallerService
    public let mediaManager: MediaControllerManager
    public let discordWebManager: DiscordWebViewManager
    public let discordManager: DiscordRPCManager
    public let converterManager: ConverterManager
    public let updateChecker: UpdateCheckerService
    public let notchWindowController: NotchWindowController
    public let settingsWindowController: SettingsWindowController

    private var cancellables: Set<AnyCancellable> = []
    private var hookRestartTask: Task<Void, Never>?
    private var isStarted: Bool = false

    private var lastHotkey: HotkeyShortcut
    private var lastHookPort: Int
    private var lastHookToken: String

    public init(
        settingsStore: SettingsStore? = nil,
        appState: AppState? = nil
    ) {
        let resolvedSettingsStore = settingsStore ?? SettingsStore()
        let resolvedAppState = appState ?? AppState()
        let hotkeyManager = GlobalHotkeyManager()
        let server = LocalHookServer()
        let queueManager = AgentQueueManager(
            appState: resolvedAppState,
            settingsStore: resolvedSettingsStore,
            hookServer: server
        )
        let installer = HookInstallerService()
        let media = MediaControllerManager(
            appState: resolvedAppState,
            settingsStore: resolvedSettingsStore
        )
        let discordWeb = DiscordWebViewManager(
            appState: resolvedAppState,
            settingsStore: resolvedSettingsStore
        )
        let discord = DiscordRPCManager(
            appState: resolvedAppState,
            settingsStore: resolvedSettingsStore
        )
        discordWeb.attachDesktopVoiceRPC(discord)
        let converter = ConverterManager(settingsStore: resolvedSettingsStore)
        let updates = UpdateCheckerService()

        var openDiscordSettings: (() -> Void)? = nil
        let notchRootView = NotchContainerView(
            appState: resolvedAppState,
            agents: {
                AgentsHubView(
                    queueManager: queueManager,
                    appState: resolvedAppState,
                    settingsStore: resolvedSettingsStore
                )
            },
            media: {
                MediaControllerView(manager: media, appState: resolvedAppState)
            },
            discord: {
                MiniDiscordView(
                    webManager: discordWeb,
                    manager: discord,
                    appState: resolvedAppState,
                    onOpenSettings: {
                        openDiscordSettings?()
                    }
                )
            },
            converter: {
                ConverterView(manager: converter)
            }
        )

        let notchController = NotchWindowController(
            appState: resolvedAppState,
            settingsStore: resolvedSettingsStore,
            rootView: AnyView(notchRootView)
        )

        let settingsController = SettingsWindowController(
            settingsStore: resolvedSettingsStore,
            queueManager: queueManager,
            hookInstaller: installer,
            mediaManager: media,
            discordWebManager: discordWeb,
            discordManager: discord,
            converterManager: converter,
            updateChecker: updates
        )

        self.settingsStore = resolvedSettingsStore
        self.appState = resolvedAppState
        self.globalHotkeyManager = hotkeyManager
        self.hookServer = server
        self.agentQueueManager = queueManager
        self.hookInstaller = installer
        self.mediaManager = media
        self.discordWebManager = discordWeb
        self.discordManager = discord
        self.converterManager = converter
        self.updateChecker = updates
        self.notchWindowController = notchController
        self.settingsWindowController = settingsController

        self.lastHotkey = resolvedSettingsStore.settings.globalHotkey
        self.lastHookPort = resolvedSettingsStore.settings.hookServerPort
        self.lastHookToken = resolvedSettingsStore.settings.hookBearerToken

        openDiscordSettings = { [weak self] in
            self?.openSettings(tab: .discord)
        }

        wireCallbacks()
        observeSettings()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        lastHotkey = settingsStore.settings.globalHotkey
        lastHookPort = settingsStore.settings.hookServerPort
        lastHookToken = settingsStore.settings.hookBearerToken

        globalHotkeyManager.register(shortcut: lastHotkey)
        bindHookServerHandlers()
        agentQueueManager.startServer()
        mediaManager.start()
        converterManager.refreshBinaryStatuses()
        notchWindowController.showNotch()
    }

    public func shutdown() {
        isStarted = false
        hookRestartTask?.cancel()
        hookRestartTask = nil
        cancellables.removeAll()

        globalHotkeyManager.unregister()
        mediaManager.stop()
        converterManager.shutdown()
        discordWebManager.teardown()
        discordManager.teardown()
        notchWindowController.teardown()
        settingsWindowController.close()
        agentQueueManager.stopServer()
        settingsStore.flush()
    }

    public func openSettings(tab: SettingsTab? = nil) {
        if let tab = tab {
            settingsWindowController.selectTab(tab)
        } else {
            settingsWindowController.showWindow()
        }
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        appState.onOpenSettings = { [weak self] in
            self?.settingsWindowController.showWindow()
        }

        appState.onDroppedFileURLs = { [weak self] urls in
            guard let self = self else { return }
            self.converterManager.stageFiles(urls)
            self.appState.expand(to: .converter)
        }

        globalHotkeyManager.onTrigger = { [weak self] in
            self?.appState.toggleExpanded()
        }
    }

    private func bindHookServerHandlers() {
        let ytMusic = mediaManager.youtubeMusic
        agentQueueManager.bindServerHandlers(
            onYTMusicUpdate: { [weak ytMusic] payload in
                guard let ytMusic = ytMusic else { return [] }
                return await ytMusic.handleBridgeUpdate(payload)
            },
            onYTMusicWaitCommand: { [weak ytMusic] in
                guard let ytMusic = ytMusic else { return [] }
                return await ytMusic.waitForBridgeCommands(timeoutSeconds: 20.0)
            }
        )
    }

    private func observeSettings() {
        settingsStore.$settings
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] updated in
                self?.handleSettingsChanged(updated)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: GlobalHotkeyManager.recordingStateDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self = self else { return }
                let isRecording = (notification.userInfo?["isRecording"] as? Bool) ?? false
                if isRecording {
                    self.globalHotkeyManager.pauseForRecording()
                } else {
                    self.globalHotkeyManager.resumeAfterRecording()
                }
            }
            .store(in: &cancellables)
    }

    private func handleSettingsChanged(_ settings: AppSettings) {
        guard isStarted else { return }

        if settings.globalHotkey != lastHotkey {
            lastHotkey = settings.globalHotkey
            globalHotkeyManager.register(shortcut: settings.globalHotkey)
        }

        if settings.hookServerPort != lastHookPort || settings.hookBearerToken != lastHookToken {
            lastHookPort = settings.hookServerPort
            lastHookToken = settings.hookBearerToken
            scheduleHookServerRestart()
        }
    }

    private func scheduleHookServerRestart() {
        hookRestartTask?.cancel()
        hookRestartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self = self, self.isStarted else { return }
            self.agentQueueManager.restartServer()
        }
    }
}
