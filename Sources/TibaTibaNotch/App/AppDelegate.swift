import AppKit
import Combine
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public private(set) var container: DependencyContainer?

    private var statusItem: NSStatusItem?
    private var toggleMenuItem: NSMenuItem?
    private var cancellables: Set<AnyCancellable> = []

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Guard TEST_HOST launches so unit tests never open windows, bind ports, or install monitors.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }

        NSApp.setActivationPolicy(.accessory)

        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: icnsURL) {
            NSApp.applicationIconImage = iconImage
        } else if let namedIcon = NSImage(named: "AppIcon") {
            NSApp.applicationIconImage = namedIcon
        }

        let container = DependencyContainer()
        self.container = container

        installMainMenu()
        installStatusItem(for: container)
        observeShortcutChanges(for: container)

        container.start()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        container?.openSettings()
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        guard let container = container else { return }
        cancellables.removeAll()
        container.shutdown()
        if let statusItem = statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        self.container = nil
    }

    // MARK: - Status Bar

    private func installStatusItem(for container: DependencyContainer) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = item.button {
            if let symbol = NSImage(
                systemSymbolName: "menubar.rectangle",
                accessibilityDescription: "Tiba Tiba Notch"
            ) ?? NSImage(
                systemSymbolName: "rectangle.topthird.inset.filled",
                accessibilityDescription: "Tiba Tiba Notch"
            ) {
                symbol.isTemplate = true
                button.image = symbol
            } else {
                button.title = "notch"
            }
            button.toolTip = "Tiba Tiba Notch"
        }

        let menu = NSMenu(title: "Tiba Tiba Notch")

        let toggleItem = NSMenuItem(
            title: toggleTitle(for: container.settingsStore.settings.globalHotkey),
            action: #selector(handleToggleNotch),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)
        self.toggleMenuItem = toggleItem

        menu.addItem(.separator())

        let tabItems: [(title: String, action: Selector)] = [
            ("AI Agents", #selector(handleOpenAgents)),
            ("Media", #selector(handleOpenMedia)),
            ("Discord", #selector(handleOpenDiscord)),
            ("File Converter", #selector(handleOpenConverter))
        ]
        for entry in tabItems {
            let tabItem = NSMenuItem(title: entry.title, action: entry.action, keyEquivalent: "")
            tabItem.target = self
            menu.addItem(tabItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        menu.addItem(settingsItem)

        let restartItem = NSMenuItem(
            title: "Restart Local Hook Server",
            action: #selector(handleRestartHookServer),
            keyEquivalent: ""
        )
        restartItem.target = self
        menu.addItem(restartItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Tiba Tiba Notch",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    private func observeShortcutChanges(for container: DependencyContainer) {
        container.settingsStore.$settings
            .map(\.globalHotkey)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] shortcut in
                guard let self = self else { return }
                self.toggleMenuItem?.title = self.toggleTitle(for: shortcut)
            }
            .store(in: &cancellables)
    }

    private func toggleTitle(for shortcut: HotkeyShortcut) -> String {
        let hint = shortcut.displayString.trimmingCharacters(in: .whitespacesAndNewlines)
        return hint.isEmpty ? "Toggle Notch" : "Toggle Notch  (\(hint))"
    }

    // MARK: - Minimal Main Menu (⌘, / ⌘Q / Edit Shortcuts)

    private func installMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Tiba Tiba Notch")

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        appMenu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Tiba Tiba Notch",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        appMenu.addItem(quitItem)

        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu so TextFields inside Settings and the notch support ⌘Z/⌘X/⌘C/⌘V/⌘A natively.
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu so ⌘W closes Settings cleanly (returning to .accessory) and ⌘M minimizes.
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Menu Actions

    @objc private func handleToggleNotch() {
        container?.appState.toggleExpanded()
    }

    @objc private func handleOpenAgents() {
        container?.appState.expand(to: .agents)
    }

    @objc private func handleOpenMedia() {
        container?.appState.expand(to: .media)
    }

    @objc private func handleOpenDiscord() {
        container?.appState.expand(to: .discord)
    }

    @objc private func handleOpenConverter() {
        container?.appState.expand(to: .converter)
    }

    @objc private func handleOpenSettings() {
        container?.openSettings()
    }

    @objc private func handleRestartHookServer() {
        container?.agentQueueManager.restartServer()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
